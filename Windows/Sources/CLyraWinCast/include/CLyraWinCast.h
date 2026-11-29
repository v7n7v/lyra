#ifndef CLYRAWINCAST_H
#define CLYRAWINCAST_H

// Native layer under LyraWinCast: mDNS discovery (windns), plain TCP sockets (WinSock), a Schannel TLS
// client that accepts any certificate (the Mac's Cast control connection accepts every device certificate),
// the LAN IPv4 lookup, and a self-signed Schannel echo server used only by the tests.

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: Discovery (_googlecast._tcp.local through DnsServiceBrowse / DnsServiceResolve)

typedef struct LyraCastBrowser LyraCastBrowser;

enum {
    LYRA_CAST_EVENT_ADDED = 0,
    LYRA_CAST_EVENT_REMOVED = 1,
    LYRA_CAST_EVENT_ERROR = 2
};

/// `instance` is the mDNS service instance name (the key a REMOVED event repeats). For ADDED, `id`, `friendlyName`
/// and `model` are the TXT records `id`, `fn` and `md` (empty when missing) and `host` the IPv4 address (or the host
/// name when only that is known). For ERROR, `friendlyName` is a message. Called on a system thread; never after
/// `lyra_cast_browse_stop` returns.
typedef void (*LyraCastDiscoveryCallback)(void *context, int event, const char *instance, const char *id,
                                          const char *friendlyName, const char *model, const char *host, uint16_t port);

/// Starts browsing. Returns NULL and sets *status to a Win32 error code when the OS refuses.
LyraCastBrowser *lyra_cast_browse_start(LyraCastDiscoveryCallback callback, void *context, int *status);
void lyra_cast_browse_stop(LyraCastBrowser *browser);

// MARK: Network

/// The IPv4 address of the active LAN interface (Ethernet / Wi-Fi with a gateway first, else any up non-loopback,
/// non-link-local one). 0 on success, -1 when there is none.
int lyra_cast_local_lan_ipv4(char *out, size_t capacity);

/// Raises (1) / restores (0) the system timer resolution to 1 ms (timeBeginPeriod); calls must be balanced.
/// The stream pump paces itself against the clock, and a default 15.6 ms Sleep would make it bursty.
void lyra_cast_timer_resolution(int enable);

// MARK: TCP (blocking sockets; one thread per connection on the Swift side)

typedef struct LyraListener LyraListener;
typedef struct LyraConn LyraConn;

/// Listens on `bindAddress` (NULL or empty = every interface) and `port` (0 = any). 0 on success; the chosen port
/// goes to *outPort. On failure returns the WinSock error and writes a message to `error`.
int lyra_tcp_listen(const char *bindAddress, uint16_t port, LyraListener **outListener, uint16_t *outPort,
                    char *error, size_t errorCapacity);
/// 1 = *outConn accepted, 0 = timeout, -1 = listener closed / failed.
int lyra_tcp_accept(LyraListener *listener, int timeoutMs, LyraConn **outConn);
/// Unblocks a pending accept and makes later accepts return -1. Safe from any thread.
void lyra_tcp_listener_shutdown(LyraListener *listener);
void lyra_tcp_listener_free(LyraListener *listener);

/// n > 0 bytes read, 0 = timeout (timeoutMs < 0 waits forever), -1 = closed / error.
int lyra_conn_recv(LyraConn *conn, void *buffer, int capacity, int timeoutMs);
/// 0 = everything sent, -1 = failed / closed.
int lyra_conn_send_all(LyraConn *conn, const void *data, int length);
/// Unblocks pending recv/send and closes the connection for writing and reading. Safe from any thread.
void lyra_conn_shutdown(LyraConn *conn);
/// Closes the socket. Call once, after no thread is using `conn`.
void lyra_conn_free(LyraConn *conn);

// MARK: TLS client (Schannel, certificate validation off)

typedef struct LyraTLS LyraTLS;

/// Connects to host:port and completes the handshake. NULL on failure with a message in `error`.
LyraTLS *lyra_tls_connect(const char *host, uint16_t port, int timeoutMs, char *error, size_t errorCapacity);
/// Decrypted bytes: n > 0, 0 = the peer closed the session cleanly, -1 = error.
int lyra_tls_recv(LyraTLS *tls, void *buffer, int capacity);
/// 0 = sent, -1 = failed. Safe to call from several threads.
int lyra_tls_send(LyraTLS *tls, const void *data, int length);
void lyra_tls_shutdown(LyraTLS *tls);
void lyra_tls_free(LyraTLS *tls);

// MARK: Test support

typedef struct LyraTLSTestServer LyraTLSTestServer;
/// A local TLS server with a freshly generated self-signed certificate. Accepts connections one after another and
/// echoes every decrypted byte back. NULL on failure (message in `error`).
LyraTLSTestServer *lyra_tls_test_server_start(uint16_t *outPort, char *error, size_t errorCapacity);
/// Number of completed TLS handshakes so far.
int lyra_tls_test_server_handshakes(LyraTLSTestServer *server);
void lyra_tls_test_server_stop(LyraTLSTestServer *server);

#ifdef __cplusplus
}
#endif

#endif
