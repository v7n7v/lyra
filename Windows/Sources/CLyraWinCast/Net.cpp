#include "Net.hpp"
#include "CLyraWinCast.h"
#include <iphlpapi.h>
#include <mmsystem.h>
#include <mutex>
#include <vector>

namespace lyra {

void EnsureWinsock() {
    static std::once_flag once;
    std::call_once(once, [] {
        WSADATA data;
        WSAStartup(MAKEWORD(2, 2), &data);
    });
}

void CopyMessage(char *out, size_t capacity, const std::string &message) {
    if (!out || capacity == 0) return;
    size_t n = message.size() < capacity - 1 ? message.size() : capacity - 1;
    memcpy(out, message.data(), n);
    out[n] = 0;
}

std::string WinsockMessage(const char *what, int code) {
    char text[32];
    snprintf(text, sizeof(text), " (error %d)", code);
    return std::string(what) + text;
}

int WaitReadable(SOCKET s, int timeoutMs) {
    fd_set set;
    FD_ZERO(&set);
    FD_SET(s, &set);
    timeval tv;
    timeval *tvp = nullptr;
    if (timeoutMs >= 0) {
        tv.tv_sec = timeoutMs / 1000;
        tv.tv_usec = (timeoutMs % 1000) * 1000;
        tvp = &tv;
    }
    int r = select(0, &set, nullptr, nullptr, tvp);
    if (r == SOCKET_ERROR) return -1;
    return r > 0 ? 1 : 0;
}

SOCKET ConnectTCP(const char *host, uint16_t port, int timeoutMs, std::string &error) {
    EnsureWinsock();
    addrinfo hints = {};
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;
    char portText[8];
    snprintf(portText, sizeof(portText), "%u", (unsigned)port);
    addrinfo *result = nullptr;
    int gai = getaddrinfo(host, portText, &hints, &result);
    if (gai != 0 || !result) {
        error = WinsockMessage("Cannot resolve the device address", gai);
        return INVALID_SOCKET;
    }
    SOCKET s = INVALID_SOCKET;
    for (addrinfo *ai = result; ai; ai = ai->ai_next) {
        SOCKET candidate = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (candidate == INVALID_SOCKET) continue;
        u_long nonBlocking = 1;
        ioctlsocket(candidate, FIONBIO, &nonBlocking);
        int rc = connect(candidate, ai->ai_addr, (int)ai->ai_addrlen);
        bool ok = (rc == 0);
        if (!ok && WSAGetLastError() == WSAEWOULDBLOCK) {
            fd_set writable, failed;
            FD_ZERO(&writable);
            FD_ZERO(&failed);
            FD_SET(candidate, &writable);
            FD_SET(candidate, &failed);
            timeval tv;
            tv.tv_sec = timeoutMs / 1000;
            tv.tv_usec = (timeoutMs % 1000) * 1000;
            int sel = select(0, nullptr, &writable, &failed, &tv);
            ok = sel > 0 && FD_ISSET(candidate, &writable);
            if (!ok) error = sel == 0 ? "Connection timed out" : WinsockMessage("Connection failed", WSAGetLastError());
        } else if (!ok) {
            error = WinsockMessage("Connection failed", WSAGetLastError());
        }
        if (ok) {
            nonBlocking = 0;
            ioctlsocket(candidate, FIONBIO, &nonBlocking);
            BOOL noDelay = TRUE;
            setsockopt(candidate, IPPROTO_TCP, TCP_NODELAY, (const char *)&noDelay, sizeof(noDelay));
            s = candidate;
            break;
        }
        closesocket(candidate);
    }
    freeaddrinfo(result);
    return s;
}

} // namespace lyra

using namespace lyra;

extern "C" {

int lyra_cast_local_lan_ipv4(char *out, size_t capacity) {
    ULONG size = 32 * 1024;
    std::vector<unsigned char> buffer;
    ULONG flags = GAA_FLAG_INCLUDE_GATEWAYS | GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
    ULONG rc = ERROR_BUFFER_OVERFLOW;
    for (int attempt = 0; attempt < 3 && rc == ERROR_BUFFER_OVERFLOW; ++attempt) {
        buffer.resize(size);
        rc = GetAdaptersAddresses(AF_INET, flags, nullptr, (PIP_ADAPTER_ADDRESSES)buffer.data(), &size);
    }
    if (rc != NO_ERROR) return -1;

    std::string preferred, fallback;
    for (auto *a = (PIP_ADAPTER_ADDRESSES)buffer.data(); a; a = a->Next) {
        if (a->OperStatus != IfOperStatusUp || a->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
        for (auto *u = a->FirstUnicastAddress; u; u = u->Next) {
            if (!u->Address.lpSockaddr || u->Address.lpSockaddr->sa_family != AF_INET) continue;
            auto *sin = (sockaddr_in *)u->Address.lpSockaddr;
            char ip[INET_ADDRSTRLEN] = {};
            inet_ntop(AF_INET, &sin->sin_addr, ip, sizeof(ip));
            std::string text = ip;
            if (text.rfind("169.254.", 0) == 0 || text == "0.0.0.0") continue;
            // The Mac prefers en0/en1 (the primary Wi-Fi / Ethernet): here a real interface with a gateway.
            bool real = a->IfType == IF_TYPE_ETHERNET_CSMACD || a->IfType == IF_TYPE_IEEE80211;
            if (real && a->FirstGatewayAddress && preferred.empty()) preferred = text;
            if (fallback.empty()) fallback = text;
        }
    }
    const std::string &pick = preferred.empty() ? fallback : preferred;
    if (pick.empty()) return -1;
    CopyMessage(out, capacity, pick);
    return 0;
}

void lyra_cast_timer_resolution(int enable) {
    if (enable) timeBeginPeriod(1);
    else timeEndPeriod(1);
}

int lyra_tcp_listen(const char *bindAddress, uint16_t port, LyraListener **outListener, uint16_t *outPort,
                    char *error, size_t errorCapacity) {
    EnsureWinsock();
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) {
        int code = WSAGetLastError();
        CopyMessage(error, errorCapacity, WinsockMessage("Cannot create a socket", code));
        return code;
    }
    sockaddr_in addr = {};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (bindAddress && bindAddress[0]) {
        if (inet_pton(AF_INET, bindAddress, &addr.sin_addr) != 1) {
            closesocket(s);
            CopyMessage(error, errorCapacity, "Invalid bind address");
            return WSAEINVAL;
        }
    } else {
        addr.sin_addr.s_addr = htonl(INADDR_ANY);
    }
    if (bind(s, (sockaddr *)&addr, sizeof(addr)) == SOCKET_ERROR || listen(s, 8) == SOCKET_ERROR) {
        int code = WSAGetLastError();
        closesocket(s);
        CopyMessage(error, errorCapacity, WinsockMessage("Cannot listen", code));
        return code;
    }
    sockaddr_in bound = {};
    int len = sizeof(bound);
    getsockname(s, (sockaddr *)&bound, &len);
    auto *listener = new LyraListener();
    listener->s = s;
    *outListener = listener;
    *outPort = ntohs(bound.sin_port);
    return 0;
}

int lyra_tcp_accept(LyraListener *listener, int timeoutMs, LyraConn **outConn) {
    if (!listener || listener->closed) return -1;
    int ready = WaitReadable(listener->s, timeoutMs);
    if (ready < 0 || listener->closed) return -1;
    if (ready == 0) return 0;
    SOCKET client = accept(listener->s, nullptr, nullptr);
    if (client == INVALID_SOCKET) return listener->closed ? -1 : 0;
    BOOL noDelay = TRUE;
    setsockopt(client, IPPROTO_TCP, TCP_NODELAY, (const char *)&noDelay, sizeof(noDelay));
    auto *conn = new LyraConn();
    conn->s = client;
    *outConn = conn;
    return 1;
}

void lyra_tcp_listener_shutdown(LyraListener *listener) {
    if (!listener) return;
    if (InterlockedExchange(&listener->closed, 1) == 0) {
        // Closing the socket makes a select() in another thread return (with an error).
        closesocket(listener->s);
    }
}

void lyra_tcp_listener_free(LyraListener *listener) {
    if (!listener) return;
    lyra_tcp_listener_shutdown(listener);
    delete listener;
}

int lyra_conn_recv(LyraConn *conn, void *buffer, int capacity, int timeoutMs) {
    if (!conn || conn->s == INVALID_SOCKET) return -1;
    int ready = WaitReadable(conn->s, timeoutMs);
    if (ready < 0) return -1;
    if (ready == 0) return 0;
    int n = recv(conn->s, (char *)buffer, capacity, 0);
    return n > 0 ? n : -1;
}

int lyra_conn_send_all(LyraConn *conn, const void *data, int length) {
    if (!conn || conn->s == INVALID_SOCKET) return -1;
    const char *p = (const char *)data;
    while (length > 0) {
        int n = send(conn->s, p, length, 0);
        if (n == SOCKET_ERROR || n == 0) return -1;
        p += n;
        length -= n;
    }
    return 0;
}

void lyra_conn_shutdown(LyraConn *conn) {
    if (conn && conn->s != INVALID_SOCKET) shutdown(conn->s, SD_BOTH);
}

void lyra_conn_free(LyraConn *conn) {
    if (!conn) return;
    if (conn->s != INVALID_SOCKET) closesocket(conn->s);
    delete conn;
}

} // extern "C"
