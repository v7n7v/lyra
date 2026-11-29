// Schannel TLS: the client the Cast control connection uses (any certificate is accepted, as on the Mac, where
// the verify block returns true: Cast devices present self-signed certificates), and a self-signed echo server
// for the tests.
#include "Net.hpp"
#include "CLyraWinCast.h"
#define SECURITY_WIN32
#include <sspi.h>
#include <schannel.h>
#include <wincrypt.h>
#include <atomic>
#include <mutex>
#include <thread>
#include <vector>

using namespace lyra;

namespace {

std::string SecurityMessage(const char *what, SECURITY_STATUS status) {
    char text[48];
    snprintf(text, sizeof(text), " (0x%08lX)", (unsigned long)status);
    return std::string(what) + text;
}

} // namespace

struct LyraTLS {
    SOCKET s = INVALID_SOCKET;
    CredHandle cred = {};
    CtxtHandle ctx = {};
    bool haveCred = false;
    bool haveCtx = false;
    SecPkgContext_StreamSizes sizes = {};
    std::vector<unsigned char> encrypted; // received, not yet decrypted
    std::vector<unsigned char> plain;     // decrypted, not yet returned
    size_t plainPos = 0;
    std::mutex sendMutex;

    ~LyraTLS() {
        if (haveCtx) DeleteSecurityContext(&ctx);
        if (haveCred) FreeCredentialsHandle(&cred);
        if (s != INVALID_SOCKET) closesocket(s);
    }

    // Reads more ciphertext. false = closed / error.
    bool fill() {
        unsigned char chunk[16384];
        int n = recv(s, (char *)chunk, sizeof(chunk), 0);
        if (n <= 0) return false;
        encrypted.insert(encrypted.end(), chunk, chunk + n);
        return true;
    }

    bool sendRaw(const void *data, size_t length) {
        const char *p = (const char *)data;
        while (length > 0) {
            int n = send(s, p, (int)(length > 1 << 20 ? 1 << 20 : length), 0);
            if (n == SOCKET_ERROR || n == 0) return false;
            p += n;
            length -= (size_t)n;
        }
        return true;
    }

    // Drops the bytes the handshake consumed, keeping what Schannel reports as extra.
    void keepExtra(const SecBuffer &extra) {
        if (extra.BufferType == SECBUFFER_EXTRA && extra.cbBuffer > 0 && extra.cbBuffer <= encrypted.size()) {
            encrypted.erase(encrypted.begin(), encrypted.end() - extra.cbBuffer);
        } else {
            encrypted.clear();
        }
    }

    bool handshake(bool server, std::string &error, PCCERT_CONTEXT serverCert, const wchar_t *targetName) {
        SCHANNEL_CRED credentials = {};
        credentials.dwVersion = SCHANNEL_CRED_VERSION;
        TimeStamp expiry;
        SECURITY_STATUS status;
        if (server) {
            credentials.cCreds = 1;
            credentials.paCred = &serverCert;
            credentials.grbitEnabledProtocols = SP_PROT_TLS1_2_SERVER;
            status = AcquireCredentialsHandleW(nullptr, (LPWSTR)UNISP_NAME_W, SECPKG_CRED_INBOUND, nullptr, &credentials,
                                               nullptr, nullptr, &cred, &expiry);
        } else {
            credentials.dwFlags = SCH_CRED_MANUAL_CRED_VALIDATION | SCH_CRED_NO_DEFAULT_CREDS | SCH_USE_STRONG_CRYPTO;
            status = AcquireCredentialsHandleW(nullptr, (LPWSTR)UNISP_NAME_W, SECPKG_CRED_OUTBOUND, nullptr, &credentials,
                                               nullptr, nullptr, &cred, &expiry);
        }
        if (status != SEC_E_OK) {
            error = SecurityMessage("TLS credentials failed", status);
            return false;
        }
        haveCred = true;

        const ULONG clientFlags = ISC_REQ_SEQUENCE_DETECT | ISC_REQ_REPLAY_DETECT | ISC_REQ_CONFIDENTIALITY |
                                  ISC_RET_EXTENDED_ERROR | ISC_REQ_ALLOCATE_MEMORY | ISC_REQ_STREAM |
                                  ISC_REQ_MANUAL_CRED_VALIDATION;
        const ULONG serverFlags = ASC_REQ_SEQUENCE_DETECT | ASC_REQ_REPLAY_DETECT | ASC_REQ_CONFIDENTIALITY |
                                  ASC_REQ_EXTENDED_ERROR | ASC_REQ_ALLOCATE_MEMORY | ASC_REQ_STREAM;
        ULONG outFlags = 0;

        if (!server) {
            SecBuffer outBuffer = {0, SECBUFFER_TOKEN, nullptr};
            SecBufferDesc outDesc = {SECBUFFER_VERSION, 1, &outBuffer};
            status = InitializeSecurityContextW(&cred, nullptr, (SEC_WCHAR *)targetName, clientFlags, 0, 0, nullptr, 0,
                                                &ctx, &outDesc, &outFlags, &expiry);
            if (status != SEC_I_CONTINUE_NEEDED) {
                error = SecurityMessage("TLS handshake failed", status);
                return false;
            }
            haveCtx = true;
            bool sent = outBuffer.cbBuffer == 0 || sendRaw(outBuffer.pvBuffer, outBuffer.cbBuffer);
            if (outBuffer.pvBuffer) FreeContextBuffer(outBuffer.pvBuffer);
            if (!sent) {
                error = "TLS handshake failed (connection closed)";
                return false;
            }
        }

        bool needData = true;
        for (;;) {
            if (needData || encrypted.empty()) {
                if (!fill()) {
                    error = "TLS handshake failed (connection closed by the peer)";
                    return false;
                }
            }
            SecBuffer inBuffers[2];
            inBuffers[0] = {(ULONG)encrypted.size(), SECBUFFER_TOKEN, encrypted.data()};
            inBuffers[1] = {0, SECBUFFER_EMPTY, nullptr};
            SecBufferDesc inDesc = {SECBUFFER_VERSION, 2, inBuffers};
            SecBuffer outBuffer = {0, SECBUFFER_TOKEN, nullptr};
            SecBufferDesc outDesc = {SECBUFFER_VERSION, 1, &outBuffer};

            if (server) {
                status = AcceptSecurityContext(&cred, haveCtx ? &ctx : nullptr, &inDesc, serverFlags, 0, &ctx, &outDesc,
                                               &outFlags, &expiry);
                haveCtx = haveCtx || status == SEC_E_OK || status == SEC_I_CONTINUE_NEEDED ||
                          status == SEC_I_COMPLETE_NEEDED || status == SEC_I_COMPLETE_AND_CONTINUE;
            } else {
                status = InitializeSecurityContextW(&cred, &ctx, (SEC_WCHAR *)targetName, clientFlags, 0, 0, &inDesc, 0,
                                                    nullptr, &outDesc, &outFlags, &expiry);
            }

            if (outBuffer.cbBuffer > 0 && outBuffer.pvBuffer) {
                bool sent = sendRaw(outBuffer.pvBuffer, outBuffer.cbBuffer);
                FreeContextBuffer(outBuffer.pvBuffer);
                if (!sent) {
                    error = "TLS handshake failed (connection closed)";
                    return false;
                }
            }

            if (status == SEC_E_INCOMPLETE_MESSAGE) {
                needData = true;
                continue;
            }
            if (status == SEC_E_OK) {
                keepExtra(inBuffers[1]);
                break;
            }
            if (status == SEC_I_CONTINUE_NEEDED) {
                keepExtra(inBuffers[1]);
                needData = encrypted.empty();
                continue;
            }
            error = SecurityMessage("TLS handshake failed", status);
            return false;
        }

        status = QueryContextAttributes(&ctx, SECPKG_ATTR_STREAM_SIZES, &sizes);
        if (status != SEC_E_OK) {
            error = SecurityMessage("TLS stream sizes failed", status);
            return false;
        }
        return true;
    }

    int recvPlain(void *buffer, int capacity) {
        for (;;) {
            if (plainPos < plain.size()) {
                size_t available = plain.size() - plainPos;
                size_t n = available < (size_t)capacity ? available : (size_t)capacity;
                memcpy(buffer, plain.data() + plainPos, n);
                plainPos += n;
                if (plainPos == plain.size()) {
                    plain.clear();
                    plainPos = 0;
                }
                return (int)n;
            }
            if (!encrypted.empty()) {
                SecBuffer buffers[4];
                buffers[0] = {(ULONG)encrypted.size(), SECBUFFER_DATA, encrypted.data()};
                buffers[1] = {0, SECBUFFER_EMPTY, nullptr};
                buffers[2] = {0, SECBUFFER_EMPTY, nullptr};
                buffers[3] = {0, SECBUFFER_EMPTY, nullptr};
                SecBufferDesc desc = {SECBUFFER_VERSION, 4, buffers};
                SECURITY_STATUS status = DecryptMessage(&ctx, &desc, 0, nullptr);
                if (status == SEC_E_OK) {
                    unsigned char *dataPtr = nullptr;
                    ULONG dataLen = 0;
                    ULONG extraLen = 0;
                    for (int i = 1; i < 4; ++i) {
                        if (buffers[i].BufferType == SECBUFFER_DATA && !dataPtr) {
                            dataPtr = (unsigned char *)buffers[i].pvBuffer;
                            dataLen = buffers[i].cbBuffer;
                        } else if (buffers[i].BufferType == SECBUFFER_EXTRA) {
                            extraLen = buffers[i].cbBuffer;
                        }
                    }
                    if (dataPtr && dataLen) plain.assign(dataPtr, dataPtr + dataLen);
                    if (extraLen > 0) encrypted.erase(encrypted.begin(), encrypted.end() - extraLen);
                    else encrypted.clear();
                    continue;
                }
                if (status == SEC_I_CONTEXT_EXPIRED) return 0;
                if (status != SEC_E_INCOMPLETE_MESSAGE) return -1;
            }
            if (!fill()) return encrypted.empty() ? 0 : -1;
        }
    }

    int sendPlain(const void *data, int length) {
        std::lock_guard<std::mutex> lock(sendMutex);
        const unsigned char *p = (const unsigned char *)data;
        std::vector<unsigned char> record;
        while (length > 0) {
            ULONG chunk = (ULONG)length < sizes.cbMaximumMessage ? (ULONG)length : sizes.cbMaximumMessage;
            record.resize(sizes.cbHeader + chunk + sizes.cbTrailer);
            memcpy(record.data() + sizes.cbHeader, p, chunk);
            SecBuffer buffers[4];
            buffers[0] = {sizes.cbHeader, SECBUFFER_STREAM_HEADER, record.data()};
            buffers[1] = {chunk, SECBUFFER_DATA, record.data() + sizes.cbHeader};
            buffers[2] = {sizes.cbTrailer, SECBUFFER_STREAM_TRAILER, record.data() + sizes.cbHeader + chunk};
            buffers[3] = {0, SECBUFFER_EMPTY, nullptr};
            SecBufferDesc desc = {SECBUFFER_VERSION, 4, buffers};
            if (EncryptMessage(&ctx, 0, &desc, 0) != SEC_E_OK) return -1;
            size_t total = (size_t)buffers[0].cbBuffer + buffers[1].cbBuffer + buffers[2].cbBuffer;
            if (!sendRaw(record.data(), total)) return -1;
            p += chunk;
            length -= (int)chunk;
        }
        return 0;
    }
};

extern "C" {

LyraTLS *lyra_tls_connect(const char *host, uint16_t port, int timeoutMs, char *error, size_t errorCapacity) {
    std::string message;
    SOCKET s = ConnectTCP(host, port, timeoutMs, message);
    if (s == INVALID_SOCKET) {
        CopyMessage(error, errorCapacity, message);
        return nullptr;
    }
    auto *tls = new LyraTLS();
    tls->s = s;
    int wideLen = MultiByteToWideChar(CP_UTF8, 0, host, -1, nullptr, 0);
    std::wstring target((size_t)(wideLen > 0 ? wideLen : 1), L'\0');
    if (wideLen > 0) MultiByteToWideChar(CP_UTF8, 0, host, -1, &target[0], wideLen);
    if (!tls->handshake(false, message, nullptr, target.c_str())) {
        CopyMessage(error, errorCapacity, message);
        delete tls;
        return nullptr;
    }
    return tls;
}

int lyra_tls_recv(LyraTLS *tls, void *buffer, int capacity) { return tls ? tls->recvPlain(buffer, capacity) : -1; }

int lyra_tls_send(LyraTLS *tls, const void *data, int length) { return tls ? tls->sendPlain(data, length) : -1; }

void lyra_tls_shutdown(LyraTLS *tls) {
    if (tls && tls->s != INVALID_SOCKET) shutdown(tls->s, SD_BOTH);
}

void lyra_tls_free(LyraTLS *tls) { delete tls; }

} // extern "C"

// MARK: - Test server

struct LyraTLSTestServer {
    LyraListener *listener = nullptr;
    std::thread thread;
    std::atomic<int> handshakes{0};
    std::atomic<bool> stopping{false};
    HCRYPTPROV provider = 0;
    PCCERT_CONTEXT cert = nullptr;
    wchar_t container[64] = {};
};

namespace {

bool MakeSelfSignedCert(LyraTLSTestServer *server, std::string &error) {
    swprintf(server->container, 64, L"LyraCastTest-%lu-%llu", (unsigned long)GetCurrentProcessId(),
             (unsigned long long)GetTickCount64());
    if (!CryptAcquireContextW(&server->provider, server->container, MS_ENH_RSA_AES_PROV_W, PROV_RSA_AES, CRYPT_NEWKEYSET)) {
        error = SecurityMessage("Cannot create a key container", GetLastError());
        return false;
    }
    HCRYPTKEY key = 0;
    if (!CryptGenKey(server->provider, AT_KEYEXCHANGE, (2048u << 16) | CRYPT_EXPORTABLE, &key)) {
        error = SecurityMessage("Cannot generate a key", GetLastError());
        return false;
    }
    CryptDestroyKey(key);

    CERT_NAME_BLOB name = {};
    DWORD nameSize = 0;
    CertStrToNameW(X509_ASN_ENCODING, L"CN=lyra-cast-test", CERT_X500_NAME_STR, nullptr, nullptr, &nameSize, nullptr);
    std::vector<BYTE> nameBytes(nameSize);
    CertStrToNameW(X509_ASN_ENCODING, L"CN=lyra-cast-test", CERT_X500_NAME_STR, nullptr, nameBytes.data(), &nameSize, nullptr);
    name.cbData = nameSize;
    name.pbData = nameBytes.data();

    CRYPT_KEY_PROV_INFO keyInfo = {};
    keyInfo.pwszContainerName = server->container;
    keyInfo.pwszProvName = (LPWSTR)MS_ENH_RSA_AES_PROV_W;
    keyInfo.dwProvType = PROV_RSA_AES;
    keyInfo.dwKeySpec = AT_KEYEXCHANGE;

    CRYPT_ALGORITHM_IDENTIFIER algorithm = {};
    algorithm.pszObjId = (LPSTR)szOID_RSA_SHA256RSA;

    SYSTEMTIME start;
    GetSystemTime(&start);
    SYSTEMTIME end = start;
    end.wYear += 1;
    server->cert = CertCreateSelfSignCertificate(server->provider, &name, 0, &keyInfo, &algorithm, &start, &end, nullptr);
    if (!server->cert) {
        error = SecurityMessage("Cannot create the certificate", GetLastError());
        return false;
    }
    return true;
}

void ServeOne(LyraTLSTestServer *server, LyraConn *conn) {
    LyraTLS tls;
    tls.s = conn->s;
    conn->s = INVALID_SOCKET; // LyraTLS owns the socket now
    lyra_conn_free(conn);
    std::string error;
    if (!tls.handshake(true, error, server->cert, nullptr)) return;
    server->handshakes.fetch_add(1);
    char buffer[4096];
    for (;;) {
        int n = tls.recvPlain(buffer, sizeof(buffer));
        if (n <= 0) break;
        if (tls.sendPlain(buffer, n) != 0) break;
    }
}

} // namespace

extern "C" {

LyraTLSTestServer *lyra_tls_test_server_start(uint16_t *outPort, char *error, size_t errorCapacity) {
    auto *server = new LyraTLSTestServer();
    std::string message;
    if (!MakeSelfSignedCert(server, message)) {
        CopyMessage(error, errorCapacity, message);
        lyra_tls_test_server_stop(server);
        return nullptr;
    }
    char listenError[128] = {};
    if (lyra_tcp_listen("127.0.0.1", 0, &server->listener, outPort, listenError, sizeof(listenError)) != 0) {
        CopyMessage(error, errorCapacity, listenError);
        lyra_tls_test_server_stop(server);
        return nullptr;
    }
    server->thread = std::thread([server] {
        while (!server->stopping) {
            LyraConn *conn = nullptr;
            int r = lyra_tcp_accept(server->listener, 200, &conn);
            if (r < 0) break;
            if (r == 1) std::thread(ServeOne, server, conn).detach();
        }
    });
    return server;
}

int lyra_tls_test_server_handshakes(LyraTLSTestServer *server) { return server ? server->handshakes.load() : 0; }

void lyra_tls_test_server_stop(LyraTLSTestServer *server) {
    if (!server) return;
    server->stopping = true;
    if (server->listener) lyra_tcp_listener_shutdown(server->listener);
    if (server->thread.joinable()) server->thread.join();
    if (server->listener) lyra_tcp_listener_free(server->listener);
    if (server->cert) CertFreeCertificateContext(server->cert);
    if (server->provider) {
        CryptReleaseContext(server->provider, 0);
        HCRYPTPROV doomed = 0;
        CryptAcquireContextW(&doomed, server->container, MS_ENH_RSA_AES_PROV_W, PROV_RSA_AES, CRYPT_DELETEKEYSET);
    }
    // Detached connection threads may still be running ServeOne with `server->cert`: the tests close their client
    // sockets first, and the server object is left allocated rather than risking a use after free.
}

} // extern "C"
