// Lyra for Windows: the thin C layer over WebView2 (and the Win32 message loop) for the hidden streaming
// helper. Swift's WinSDK module does not expose WebView2, so the COM calls live in lyra_webview.cpp behind
// this plain C API. Everything here runs on the ONE thread that called lyra_ui_init (a single-threaded
// COM apartment with a Win32 message loop), except where a function says "any thread". Callbacks are
// invoked on that same thread. Windows only; the Mac never builds it.
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - Main thread: message loop, posted work, timers

typedef void (*lyra_ui_fn)(void *context);

// Initialises COM (STA), per-monitor DPI awareness and the hidden message window. Call once, first, on the
// thread that will run lyra_ui_run. Returns 0 or a negative HRESULT.
int32_t lyra_ui_init(void);
// Pumps Win32 messages until lyra_ui_quit. Returns the quit code.
int32_t lyra_ui_run(void);
// Any thread: makes lyra_ui_run return.
void lyra_ui_quit(int32_t code);
// Any thread: runs fn(context) on the UI thread, after the work already queued.
void lyra_ui_post(lyra_ui_fn fn, void *context);
// UI thread: runs fn(context) after interval_ms (once, or every interval when repeating). Returns an id
// for lyra_ui_cancel_timer (never 0). A one-shot timer's id is dead once it fired.
uint64_t lyra_ui_timer(uint32_t interval_ms, int32_t repeating, lyra_ui_fn fn, void *context);
void lyra_ui_cancel_timer(uint64_t id);

// MARK: - Process power

// Keeps the system awake and the process out of EcoQoS / timer throttling while the helper runs
// (PowerCreateRequest + SetProcessInformation(ProcessPowerThrottling) + SetThreadExecutionState).
void lyra_power_begin(const char *reason_utf8);
void lyra_power_end(void);

// MARK: - WebView host (one hidden top-level window + one WebView2 per deck, plus sign-in pop-ups)

typedef struct LyraWVHost LyraWVHost;

typedef struct {
    void *context;
    // The WebView2 environment and the first controller exist (hresult 0), or creation failed.
    void (*on_ready)(void *context, int32_t hresult);
    // A navigation is about to start in the main frame (is_popup = 0) or in a pop-up (1). Return 1 to allow,
    // 0 to cancel. Redirects are reported too. Called for every navigation, before on_navigation_started.
    int32_t (*on_navigation_policy)(void *context, const char *url_utf8, int32_t is_popup);
    // A pop-up was requested to `url`. Return 1 when the service's allow-list (sign-in mode) accepts it; the
    // host still refuses unless the main window is visible and fewer than 2 pop-ups are open.
    int32_t (*on_new_window_policy)(void *context, const char *url_utf8);
    // Main frame only, after the policy allowed it. `request_token` is the token of the lyra_wv_navigate call
    // this navigation answers (0 when the page navigated by itself). Same-document navigations do not start one.
    void (*on_navigation_started)(void *context, uint64_t navigation_id, uint64_t request_token, int32_t redirected);
    // Main frame only: a navigation finished. `web_error_status` is the COREWEBVIEW2_WEB_ERROR_STATUS
    // (0 on success). Fires for same-document navigations too (no matching on_navigation_started then).
    void (*on_navigation_completed)(void *context, uint64_t navigation_id, int32_t success,
                                    int32_t web_error_status, const char *url_utf8);
    // The browser process or a renderer died. `kind`: 0 = browser exited, 1 = renderer exited / unresponsive.
    void (*on_process_failed)(void *context, int32_t kind);
} LyraWVCallbacks;

// Creates the hidden window and starts creating the environment (user data folder created if missing).
// `browser_arguments_utf8` is passed to Chromium. Operations issued before on_ready are queued in order.
LyraWVHost *lyra_wv_create(const char *user_data_folder_utf8, const char *browser_arguments_utf8,
                           const LyraWVCallbacks *callbacks);
// Closes every controller and window. The handle must not be used afterwards.
void lyra_wv_destroy(LyraWVHost *host);

void lyra_wv_navigate(LyraWVHost *host, const char *url_utf8, uint64_t request_token);
// Copies the main frame's current URL (empty when none) as UTF-8 into buffer, returns the length.
int32_t lyra_wv_get_source(LyraWVHost *host, char *buffer, int32_t capacity);

// Receives the script's JSON-serialised result (a JSON text: a string result is a quoted JSON string, an
// undefined / null result is "null"), or NULL when the script failed. The callback may be NULL.
typedef void (*lyra_wv_script_done_fn)(void *context, int32_t hresult, const char *json_utf8);
void lyra_wv_execute_script(LyraWVHost *host, const char *script_utf8, lyra_wv_script_done_fn done, void *context);

// Replaces the scripts that run in every frame of every new document (main world) before the page's own.
// Navigations requested afterwards wait until the new set is installed.
void lyra_wv_set_document_scripts(LyraWVHost *host, const char *const *scripts_utf8, int32_t count);

typedef struct {
    const char *name;
    const char *value;
    const char *domain;
    const char *path;
    int32_t secure;
    int32_t http_only;
    // Seconds since 1970-01-01 UTC; negative = session cookie.
    double expires_unix;
} LyraWVCookie;
void lyra_wv_add_cookies(LyraWVHost *host, const LyraWVCookie *cookies, int32_t count);
// Lists every cookie in the host's profile (all sites). The callback runs once on the main thread; the cookie
// strings are valid only during the call. `count` is 0 when the profile has none or the cookie manager is not
// available. Values are secrets: the caller must scope them and never log them.
typedef void (*lyra_wv_cookies_done_fn)(void *context, const LyraWVCookie *cookies, int32_t count);
void lyra_wv_get_cookies(LyraWVHost *host, lyra_wv_cookies_done_fn done, void *context);

// In-page audio capture (see lyra_deckaudio.h): creates the WebView2 shared buffer the page writes the deck's
// audio into, hands it to `audio`'s drain thread, and posts it to every new main-frame document. Needs the
// runtime to support ICoreWebView2Environment12 / ICoreWebView2_17 (lyra_wv_deck_audio_tap_supported, valid
// once the host is ready); otherwise nothing happens and the app falls back to process loopback.
typedef struct LyraDeckAudio LyraDeckAudio;
void lyra_wv_enable_deck_audio_tap(LyraWVHost *host, LyraDeckAudio *audio);
int32_t lyra_wv_deck_audio_tap_supported(LyraWVHost *host);
// Maps https://<host_name>/ to a local folder (tests serve a generated page this way).
void lyra_wv_set_virtual_host(LyraWVHost *host, const char *host_name_utf8, const char *folder_utf8);

void lyra_wv_set_title(LyraWVHost *host, const char *title_utf8);
void lyra_wv_set_popup_title(LyraWVHost *host, const char *title_utf8);

// Shows the main window centred at width x height (device-independent pixels), optionally always on top,
// and brings it to the foreground.
void lyra_wv_show(LyraWVHost *host, int32_t width, int32_t height, int32_t topmost);
// Hides the main window: it stays "shown" to the system but parked off-screen with no activation, so
// Chromium keeps playing media at full rate.
void lyra_wv_hide(LyraWVHost *host);
// 1 while the main window was shown by lyra_wv_show (and not hidden / closed by the user since).
int32_t lyra_wv_is_visible(LyraWVHost *host);
int32_t lyra_wv_popup_count(LyraWVHost *host);
void lyra_wv_close_popups(LyraWVHost *host);

// MARK: - Runtime and console

// Any thread. 1 when a WebView2 runtime (Evergreen or fixed version) is installed and `version_utf8` (may be NULL)
// received its version string; 0 when none is. The deck helpers cannot start without it.
int32_t lyra_webview2_runtime_version(char *version_utf8, int32_t capacity);

// The helpers are windowed-subsystem programs: when started from a shell with standard streams not redirected,
// attach to the parent console and reopen stdout/stderr so their logging still shows there. Call first in main.
void lyra_attach_parent_console(void);

#ifdef __cplusplus
}
#endif
