#pragma once
// Shared WinSock helpers for the CLyraWinCast sources.
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <string>
#include <cstdio>
#include <cstring>

namespace lyra {

void EnsureWinsock();
void CopyMessage(char *out, size_t capacity, const std::string &message);
std::string WinsockMessage(const char *what, int code);
/// Connects (IPv4) with a timeout; INVALID_SOCKET on failure, with the message in `error`.
SOCKET ConnectTCP(const char *host, uint16_t port, int timeoutMs, std::string &error);
/// select() for readability; 1 ready, 0 timeout, -1 error. timeoutMs < 0 waits forever.
int WaitReadable(SOCKET s, int timeoutMs);

} // namespace lyra

struct LyraConn {
    SOCKET s = INVALID_SOCKET;
};

struct LyraListener {
    SOCKET s = INVALID_SOCKET;
    volatile LONG closed = 0;
};
