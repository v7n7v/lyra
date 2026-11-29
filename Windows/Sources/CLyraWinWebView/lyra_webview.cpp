// Lyra for Windows: WebView2 host for the hidden streaming helper (see include/lyra_webview.h).
//
// One LyraWVHost = one hidden top-level window + one WebView2 (the deck's player), plus up to two sign-in
// pop-up windows. Plain Win32 + the raw WebView2 COM interfaces: the handler objects are the tiny
// `Handler<>` template below, there is no WRL / WIL. Everything runs on the single UI thread.

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <objbase.h>
#include <shlobj.h>
#include <WebView2.h>

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <io.h>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "lyra_webview.h"
#include "lyra_deckaudio.h"
#include "lyra_deckaudio_shm.h"

#ifndef PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION
#define PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION 0x4
#endif

namespace {

// MARK: - Small helpers

std::wstring widen(const char *utf8) {
    if (!utf8 || !*utf8) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
    if (n <= 1) return std::wstring();
    std::wstring out(static_cast<size_t>(n - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8, -1, &out[0], n);
    return out;
}

std::string narrow(const wchar_t *wide) {
    if (!wide || !*wide) return std::string();
    int n = WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr, nullptr);
    if (n <= 1) return std::string();
    std::string out(static_cast<size_t>(n - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, wide, -1, &out[0], n, nullptr, nullptr);
    return out;
}

// A minimal intrusive COM smart pointer.
template <class T>
class Com {
public:
    Com() = default;
    explicit Com(T *p) : p_(p) { if (p_) p_->AddRef(); }
    Com(const Com &o) : p_(o.p_) { if (p_) p_->AddRef(); }
    Com(Com &&o) noexcept : p_(o.p_) { o.p_ = nullptr; }
    Com &operator=(const Com &o) { if (this != &o) { Com tmp(o); swap(tmp); } return *this; }
    Com &operator=(Com &&o) noexcept { if (this != &o) { reset(); p_ = o.p_; o.p_ = nullptr; } return *this; }
    ~Com() { reset(); }
    void reset() { if (p_) { p_->Release(); p_ = nullptr; } }
    void swap(Com &o) { std::swap(p_, o.p_); }
    T *get() const { return p_; }
    T *operator->() const { return p_; }
    explicit operator bool() const { return p_ != nullptr; }
    // Receives an interface pointer (releases the current one first).
    T **put() { reset(); return &p_; }
    template <class U>
    Com<U> as() const {
        Com<U> out;
        if (p_) p_->QueryInterface(__uuidof(U), reinterpret_cast<void **>(out.put()));
        return out;
    }
private:
    T *p_ = nullptr;
};

// A COM callback object around a std::function, for any WebView2 `...Handler` interface whose only method is Invoke.
template <class Iface, class... Args>
class Handler final : public Iface {
public:
    explicit Handler(std::function<HRESULT(Args...)> fn) : fn_(std::move(fn)) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == __uuidof(Iface) || riid == IID_IUnknown) {
            *ppv = static_cast<Iface *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG n = --refs_;
        if (n == 0) delete this;
        return n;
    }
    HRESULT STDMETHODCALLTYPE Invoke(Args... args) override { return fn_(args...); }
private:
    ~Handler() = default;
    std::atomic<ULONG> refs_{1};
    std::function<HRESULT(Args...)> fn_;
};

// Creates a handler and hands one reference to `out` (the caller releases it after passing it to WebView2).
template <class Iface, class... Args, class Fn>
Com<Iface> makeHandler(Fn &&fn) {
    Com<Iface> out;
    *out.put() = new Handler<Iface, Args...>(std::function<HRESULT(Args...)>(std::forward<Fn>(fn)));
    return out;
}

// MARK: - Environment options (browser arguments)

class EnvironmentOptions final : public ICoreWebView2EnvironmentOptions {
public:
    explicit EnvironmentOptions(std::wstring args) : args_(std::move(args)) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == __uuidof(ICoreWebView2EnvironmentOptions) || riid == IID_IUnknown) {
            *ppv = static_cast<ICoreWebView2EnvironmentOptions *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG n = --refs_;
        if (n == 0) delete this;
        return n;
    }
    HRESULT STDMETHODCALLTYPE get_AdditionalBrowserArguments(LPWSTR *value) override { return copy(args_, value); }
    HRESULT STDMETHODCALLTYPE put_AdditionalBrowserArguments(LPCWSTR value) override { args_ = value ? value : L""; return S_OK; }
    HRESULT STDMETHODCALLTYPE get_Language(LPWSTR *value) override { return copy(language_, value); }
    HRESULT STDMETHODCALLTYPE put_Language(LPCWSTR value) override { language_ = value ? value : L""; return S_OK; }
    HRESULT STDMETHODCALLTYPE get_TargetCompatibleBrowserVersion(LPWSTR *value) override { return copy(version_, value); }
    HRESULT STDMETHODCALLTYPE put_TargetCompatibleBrowserVersion(LPCWSTR value) override { version_ = value ? value : L""; return S_OK; }
    HRESULT STDMETHODCALLTYPE get_AllowSingleSignOnUsingOSPrimaryAccount(BOOL *allow) override { *allow = sso_; return S_OK; }
    HRESULT STDMETHODCALLTYPE put_AllowSingleSignOnUsingOSPrimaryAccount(BOOL allow) override { sso_ = allow; return S_OK; }
private:
    ~EnvironmentOptions() = default;
    static HRESULT copy(const std::wstring &s, LPWSTR *out) {
        if (!out) return E_POINTER;
        size_t bytes = (s.size() + 1) * sizeof(wchar_t);
        *out = static_cast<LPWSTR>(CoTaskMemAlloc(bytes));
        if (!*out) return E_OUTOFMEMORY;
        memcpy(*out, s.c_str(), bytes);
        return S_OK;
    }
    std::atomic<ULONG> refs_{1};
    std::wstring args_;
    std::wstring language_;
    // The oldest runtime the helper is written against; the SDK's own default.
    std::wstring version_ = L"95.0.1020.30";
    BOOL sso_ = FALSE;
};

// MARK: - Main thread: posted work and timers

constexpr UINT WM_LYRA_POST = WM_APP + 1;
constexpr UINT WM_LYRA_CLOSE_VIEW = WM_APP + 2;

struct PostItem {
    lyra_ui_fn fn;
    void *context;
};

struct TimerEntry {
    lyra_ui_fn fn;
    void *context;
    bool repeating;
};

HWND g_messageWindow = nullptr;
DWORD g_uiThread = 0;
std::map<UINT_PTR, TimerEntry> g_timers;
UINT_PTR g_nextTimerID = 1;

LRESULT CALLBACK messageWindowProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    switch (msg) {
    case WM_LYRA_POST: {
        std::unique_ptr<PostItem> item(reinterpret_cast<PostItem *>(lParam));
        if (item && item->fn) item->fn(item->context);
        return 0;
    }
    case WM_TIMER: {
        auto it = g_timers.find(static_cast<UINT_PTR>(wParam));
        if (it == g_timers.end()) {
            KillTimer(hwnd, wParam);
            return 0;
        }
        TimerEntry entry = it->second;
        if (!entry.repeating) {
            KillTimer(hwnd, wParam);
            g_timers.erase(it);
        }
        if (entry.fn) entry.fn(entry.context);
        return 0;
    }
    default:
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

// MARK: - Views and the host

using Host = LyraWVHost;

struct View {
    Host *host = nullptr;
    bool popup = false;
    bool closed = false;
    HWND hwnd = nullptr;
    Com<ICoreWebView2Controller> controller;
    Com<ICoreWebView2> webview;
    std::vector<std::wstring> scriptIDs;
    uint64_t scriptGeneration = 0;
    // Pop-ups: run once the controller exists (completes the NewWindowRequested deferral).
    std::function<void()> onCreated;
};

}  // namespace

struct LyraWVHost {
    LyraWVCallbacks cb{};
    std::wstring userDataFolder;
    std::wstring browserArguments;
    Com<ICoreWebView2Environment> environment;
    View *main = nullptr;
    std::vector<View *> popups;
    bool ready = false;
    bool dead = false;
    std::vector<std::function<void()>> pending;
    std::vector<std::wstring> documentScripts;
    int scriptsPending = 0;
    std::vector<std::function<void()>> afterScripts;
    bool visible = false;
    std::wstring popupTitle = L"Sign in";
    uint64_t pendingToken = 0;
    // In-page audio capture: the shared buffer the page writes the deck's audio into (see lyra_deckaudio.h).
    LyraDeckAudio *deckAudio = nullptr;
    Com<ICoreWebView2SharedBuffer> tapBuffer;
    bool documentLoaded = false;
};

namespace {

const wchar_t *kWindowClass = L"LyraWinWebViewHost";
constexpr int kOffscreenX = -32000;
constexpr int kOffscreenY = -32000;

void registerWindowClass();
void createController(View *view);

void closeView(View *view);

// MARK: Window procedure

LRESULT CALLBACK viewWindowProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    if (msg == WM_NCCREATE) {
        auto *create = reinterpret_cast<CREATESTRUCTW *>(lParam);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }
    View *view = reinterpret_cast<View *>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (view) {
        switch (msg) {
        case WM_SIZE:
            if (wParam != SIZE_MINIMIZED && view->controller) {
                RECT bounds;
                GetClientRect(hwnd, &bounds);
                view->controller->put_Bounds(bounds);
            }
            return 0;
        case WM_MOVE:
        case WM_MOVING:
            if (view->controller) view->controller->NotifyParentWindowPositionChanged();
            break;
        case WM_DPICHANGED: {
            const RECT *suggested = reinterpret_cast<const RECT *>(lParam);
            SetWindowPos(hwnd, nullptr, suggested->left, suggested->top, suggested->right - suggested->left,
                         suggested->bottom - suggested->top, SWP_NOZORDER | SWP_NOACTIVATE);
            return 0;
        }
        case WM_CLOSE:
            if (view->popup) {
                closeView(view);
            } else if (view->host) {
                // The user closed the helper's window: it goes back to hiding (the helper keeps playing).
                view->host->visible = false;
                ShowWindow(hwnd, SW_HIDE);
                SetWindowPos(hwnd, HWND_NOTOPMOST, kOffscreenX, kOffscreenY, 0, 0,
                             SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
            }
            return 0;
        case WM_LYRA_CLOSE_VIEW:
            closeView(view);
            return 0;
        case WM_ERASEBKGND:
            return 1;
        default:
            break;
        }
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

void registerWindowClass() {
    static bool registered = false;
    if (registered) return;
    registered = true;
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = viewWindowProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));
    wc.hbrBackground = static_cast<HBRUSH>(GetStockObject(WHITE_BRUSH));
    wc.lpszClassName = kWindowClass;
    RegisterClassExW(&wc);
}

UINT dpiForSystem() {
    UINT dpi = GetDpiForSystem();
    return dpi ? dpi : 96;
}

// Outer window size for a client size given in device-independent pixels.
void outerSize(HWND hwnd, DWORD style, DWORD exStyle, int clientW, int clientH, int *outW, int *outH) {
    UINT dpi = hwnd ? GetDpiForWindow(hwnd) : dpiForSystem();
    if (!dpi) dpi = 96;
    RECT rect{0, 0, MulDiv(clientW, static_cast<int>(dpi), 96), MulDiv(clientH, static_cast<int>(dpi), 96)};
    AdjustWindowRectExForDpi(&rect, style, FALSE, exStyle, dpi);
    *outW = rect.right - rect.left;
    *outH = rect.bottom - rect.top;
}

void centeredOrigin(int w, int h, int *x, int *y) {
    POINT cursor{0, 0};
    GetCursorPos(&cursor);
    HMONITOR monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    GetMonitorInfoW(monitor, &info);
    *x = info.rcWork.left + ((info.rcWork.right - info.rcWork.left) - w) / 2;
    *y = info.rcWork.top + ((info.rcWork.bottom - info.rcWork.top) - h) / 2;
}

void bringToForeground(HWND hwnd) {
    HWND foreground = GetForegroundWindow();
    DWORD foregroundThread = foreground ? GetWindowThreadProcessId(foreground, nullptr) : 0;
    DWORD me = GetCurrentThreadId();
    bool attached = false;
    if (foregroundThread && foregroundThread != me) attached = AttachThreadInput(me, foregroundThread, TRUE) != FALSE;
    BringWindowToTop(hwnd);
    SetForegroundWindow(hwnd);
    if (attached) AttachThreadInput(me, foregroundThread, FALSE);
}

constexpr DWORD kViewStyle = WS_OVERLAPPEDWINDOW;

HWND createViewWindow(View *view, const std::wstring &title, bool popup) {
    registerWindowClass();
    DWORD exStyle = WS_EX_TOOLWINDOW;   // no taskbar button, not in Alt-Tab
    int clientW = popup ? 520 : 640;
    int clientH = popup ? 680 : 480;
    int w = 0, h = 0, x = kOffscreenX, y = kOffscreenY;
    outerSize(nullptr, kViewStyle, exStyle, clientW, clientH, &w, &h);
    if (popup) {
        exStyle |= WS_EX_TOPMOST;
        centeredOrigin(w, h, &x, &y);
    } else {
        exStyle |= WS_EX_NOACTIVATE;
    }
    HWND hwnd = CreateWindowExW(exStyle, kWindowClass, title.c_str(), kViewStyle, x, y, w, h, nullptr, nullptr,
                                GetModuleHandleW(nullptr), view);
    if (!hwnd) return nullptr;
    if (popup) {
        ShowWindow(hwnd, SW_SHOW);
        bringToForeground(hwnd);
    } else {
        // "Hidden" = shown to the system (so Chromium never treats the page as hidden or occluded and
        // keeps timers and media at full rate) but parked off-screen without taking focus.
        ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    }
    return hwnd;
}

// MARK: Pending work

void runWhenReady(Host *host, std::function<void()> work) {
    if (host->dead) return;
    if (host->ready) {
        work();
    } else {
        host->pending.push_back(std::move(work));
    }
}

void runAfterScripts(Host *host, std::function<void()> work) {
    if (host->scriptsPending == 0) {
        work();
    } else {
        host->afterScripts.push_back(std::move(work));
    }
}

void flushAfterScripts(Host *host) {
    auto work = std::move(host->afterScripts);
    host->afterScripts.clear();
    for (auto &item : work) item();
}

// MARK: Document-created scripts

void installScripts(View *view, bool tracked) {
    Host *host = view->host;
    if (!view->webview) return;
    for (auto &id : view->scriptIDs) view->webview->RemoveScriptToExecuteOnDocumentCreated(id.c_str());
    view->scriptIDs.clear();
    uint64_t generation = ++view->scriptGeneration;
    for (size_t i = 0; i < host->documentScripts.size(); i++) {
        if (tracked) host->scriptsPending++;
        auto handler = makeHandler<ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler, HRESULT, LPCWSTR>(
            [view, host, generation, tracked](HRESULT hr, LPCWSTR id) -> HRESULT {
                if (!view->closed && !host->dead && SUCCEEDED(hr) && id) {
                    if (generation == view->scriptGeneration) {
                        view->scriptIDs.push_back(id);
                    } else {
                        // A newer set replaced this one while it was being added.
                        view->webview->RemoveScriptToExecuteOnDocumentCreated(id);
                    }
                }
                if (tracked && --host->scriptsPending == 0 && !host->dead) flushAfterScripts(host);
                return S_OK;
            });
        HRESULT hr = view->webview->AddScriptToExecuteOnDocumentCreated(host->documentScripts[i].c_str(), handler.get());
        if (FAILED(hr) && tracked) host->scriptsPending--;
    }
    if (tracked && host->scriptsPending == 0) flushAfterScripts(host);
}

// MARK: In-page audio tap (shared buffer)

constexpr const wchar_t *kTapAdditionalData = L"{\"kind\":\"lyra-deckaudio\",\"v\":1}";

// Posts the shared buffer to the main frame's script (read-write). The page script takes it from the
// `sharedbufferreceived` event; until it has, the header's `attach` word stays 0.
void postTapBuffer(Host *host) {
    if (host->dead || !host->tapBuffer || !host->main || !host->main->webview || host->main->closed) return;
    Com<ICoreWebView2_17> wv17 = host->main->webview.as<ICoreWebView2_17>();
    if (!wv17) return;
    wv17->PostSharedBufferToScript(host->tapBuffer.get(), COREWEBVIEW2_SHARED_BUFFER_ACCESS_READ_WRITE, kTapAdditionalData);
}

bool tapAttached(Host *host) {
    if (!host->tapBuffer) return true;
    BYTE *raw = nullptr;
    if (FAILED(host->tapBuffer->get_Buffer(&raw)) || !raw) return true;
    return lyra_deckaudio_load(&reinterpret_cast<lyra_deckaudio_header *>(raw)->attach) != 0;
}

struct TapRetry {
    Host *host;
    int remaining;
};

void tapRetryFire(void *context) {
    std::unique_ptr<TapRetry> retry(static_cast<TapRetry *>(context));
    Host *host = retry->host;
    if (host->dead || !host->tapBuffer || tapAttached(host)) return;
    postTapBuffer(host);
    if (retry->remaining > 1) {
        auto *next = new TapRetry{host, retry->remaining - 1};
        if (!lyra_ui_timer(700, 0, tapRetryFire, next)) delete next;
    }
}

// The document is ready (or finished loading): hand the page the buffer, and again shortly after if it
// has not taken it (the document-created script may not have registered its listener yet).
void deliverTapBuffer(Host *host) {
    if (!host->tapBuffer) return;
    postTapBuffer(host);
    auto *retry = new TapRetry{host, 4};
    if (!lyra_ui_timer(350, 0, tapRetryFire, retry)) delete retry;
}

// MARK: View lifecycle

void closeView(View *view) {
    if (view->closed) return;
    view->closed = true;
    Host *host = view->host;
    if (view->popup && host) {
        for (size_t i = 0; i < host->popups.size(); i++) {
            if (host->popups[i] == view) {
                host->popups.erase(host->popups.begin() + static_cast<long>(i));
                break;
            }
        }
    }
    if (view->webview) view->webview->Stop();
    if (view->controller) view->controller->Close();
    view->webview.reset();
    view->controller.reset();
    if (view->hwnd) {
        SetWindowLongPtrW(view->hwnd, GWLP_USERDATA, 0);
        DestroyWindow(view->hwnd);
        view->hwnd = nullptr;
    }
    // The View itself is intentionally leaked (a few dozen bytes): late WebView2 callbacks may still hold it.
}

void postCloseView(View *view) {
    if (view->hwnd) PostMessageW(view->hwnd, WM_LYRA_CLOSE_VIEW, 0, 0);
}

View *openPopupView(Host *host) {
    auto *view = new View();
    view->host = host;
    view->popup = true;
    view->hwnd = createViewWindow(view, host->popupTitle, true);
    if (!view->hwnd) {
        view->closed = true;
        return nullptr;
    }
    host->popups.push_back(view);
    createController(view);
    return view;
}

void handleNewWindowRequested(View *source, ICoreWebView2NewWindowRequestedEventArgs *args) {
    Host *host = source->host;
    LPWSTR uri = nullptr;
    args->get_Uri(&uri);
    std::string url = narrow(uri);
    if (uri) CoTaskMemFree(uri);

    // Pop-ups exist only for sign-in: the window is hidden during normal playback, so a background page can
    // never open one, and the new window is held to the service's allow-list plus the SSO providers.
    bool allowed = host->visible && host->popups.size() < 2;
    if (allowed && host->cb.on_new_window_policy) {
        allowed = host->cb.on_new_window_policy(host->cb.context, url.c_str()) != 0;
    }
    if (!allowed) {
        args->put_Handled(TRUE);
        return;
    }
    View *popup = openPopupView(host);
    if (!popup) {
        args->put_Handled(TRUE);
        return;
    }
    Com<ICoreWebView2NewWindowRequestedEventArgs> keepArgs(args);
    Com<ICoreWebView2Deferral> deferral;
    args->GetDeferral(deferral.put());
    popup->onCreated = [keepArgs, deferral, popup]() {
        if (popup->closed || !popup->webview) {
            keepArgs->put_Handled(TRUE);
        } else {
            keepArgs->put_NewWindow(popup->webview.get());
            keepArgs->put_Handled(TRUE);
        }
        if (deferral) deferral->Complete();
    };
}

void attachHandlers(View *view) {
    Host *host = view->host;
    ICoreWebView2 *wv = view->webview.get();
    EventRegistrationToken token{};

    wv->add_NavigationStarting(
        makeHandler<ICoreWebView2NavigationStartingEventHandler, ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *>(
            [view, host](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *args) -> HRESULT {
                if (view->closed || host->dead) return S_OK;
                LPWSTR uri = nullptr;
                args->get_Uri(&uri);
                std::string url = narrow(uri);
                if (uri) CoTaskMemFree(uri);
                BOOL redirected = FALSE;
                UINT64 navigationID = 0;
                args->get_IsRedirected(&redirected);
                args->get_NavigationId(&navigationID);
                int allow = 1;
                if (host->cb.on_navigation_policy) {
                    allow = host->cb.on_navigation_policy(host->cb.context, url.c_str(), view->popup ? 1 : 0);
                }
                if (!allow) {
                    args->put_Cancel(TRUE);
                    return S_OK;
                }
                if (!view->popup && host->deckAudio) {
                    // A new document: whatever the old one said about the tap is stale.
                    host->documentLoaded = false;
                    lyra_deckaudio_page_reset(host->deckAudio);
                }
                if (!view->popup && host->cb.on_navigation_started) {
                    uint64_t requestToken = 0;
                    if (!redirected) {
                        requestToken = host->pendingToken;
                        host->pendingToken = 0;
                    }
                    host->cb.on_navigation_started(host->cb.context, navigationID, requestToken, redirected ? 1 : 0);
                }
                return S_OK;
            }).get(),
        &token);

    wv->add_NavigationCompleted(
        makeHandler<ICoreWebView2NavigationCompletedEventHandler, ICoreWebView2 *, ICoreWebView2NavigationCompletedEventArgs *>(
            [view, host](ICoreWebView2 *sender, ICoreWebView2NavigationCompletedEventArgs *args) -> HRESULT {
                if (view->closed || host->dead || view->popup) return S_OK;
                if (host->deckAudio) deliverTapBuffer(host);
                if (!host->cb.on_navigation_completed) return S_OK;
                BOOL success = FALSE;
                COREWEBVIEW2_WEB_ERROR_STATUS status = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
                UINT64 navigationID = 0;
                args->get_IsSuccess(&success);
                args->get_WebErrorStatus(&status);
                args->get_NavigationId(&navigationID);
                LPWSTR source = nullptr;
                if (sender) sender->get_Source(&source);
                std::string url = narrow(source);
                if (source) CoTaskMemFree(source);
                host->cb.on_navigation_completed(host->cb.context, navigationID, success ? 1 : 0,
                                                 success ? 0 : static_cast<int32_t>(status), url.c_str());
                return S_OK;
            }).get(),
        &token);

    wv->add_NewWindowRequested(
        makeHandler<ICoreWebView2NewWindowRequestedEventHandler, ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *>(
            [view, host](ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *args) -> HRESULT {
                if (view->closed || host->dead) {
                    args->put_Handled(TRUE);
                    return S_OK;
                }
                handleNewWindowRequested(view, args);
                return S_OK;
            }).get(),
        &token);

    // The page ring: the document-created script is in place by DOMContentLoaded, so this is the earliest
    // moment the buffer can be taken (NavigationCompleted and the retries cover the rest).
    if (!view->popup) {
        Com<ICoreWebView2_2> wv2 = view->webview.as<ICoreWebView2_2>();
        if (wv2) {
            wv2->add_DOMContentLoaded(
                makeHandler<ICoreWebView2DOMContentLoadedEventHandler, ICoreWebView2 *, ICoreWebView2DOMContentLoadedEventArgs *>(
                    [view, host](ICoreWebView2 *, ICoreWebView2DOMContentLoadedEventArgs *) -> HRESULT {
                        if (view->closed || host->dead || !host->deckAudio) return S_OK;
                        host->documentLoaded = true;
                        postTapBuffer(host);
                        return S_OK;
                    }).get(),
                &token);
        }
    }

    wv->add_WindowCloseRequested(
        makeHandler<ICoreWebView2WindowCloseRequestedEventHandler, ICoreWebView2 *, IUnknown *>(
            [view](ICoreWebView2 *, IUnknown *) -> HRESULT {
                // window.close() from a pop-up (the main page is never closed).
                if (view->popup) postCloseView(view);
                return S_OK;
            }).get(),
        &token);

    // No permission prompt can be answered in a hidden window: every request is denied.
    wv->add_PermissionRequested(
        makeHandler<ICoreWebView2PermissionRequestedEventHandler, ICoreWebView2 *, ICoreWebView2PermissionRequestedEventArgs *>(
            [](ICoreWebView2 *, ICoreWebView2PermissionRequestedEventArgs *args) -> HRESULT {
                args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
                return S_OK;
            }).get(),
        &token);

    // Audio is never written anywhere: no downloads.
    Com<ICoreWebView2_4> wv4 = view->webview.as<ICoreWebView2_4>();
    if (wv4) {
        wv4->add_DownloadStarting(
            makeHandler<ICoreWebView2DownloadStartingEventHandler, ICoreWebView2 *, ICoreWebView2DownloadStartingEventArgs *>(
                [](ICoreWebView2 *, ICoreWebView2DownloadStartingEventArgs *args) -> HRESULT {
                    args->put_Cancel(TRUE);
                    args->put_Handled(TRUE);
                    return S_OK;
                }).get(),
            &token);
    }

    if (!view->popup) {
        wv->add_ProcessFailed(
            makeHandler<ICoreWebView2ProcessFailedEventHandler, ICoreWebView2 *, ICoreWebView2ProcessFailedEventArgs *>(
                [view, host](ICoreWebView2 *, ICoreWebView2ProcessFailedEventArgs *args) -> HRESULT {
                    if (view->closed || host->dead || !host->cb.on_process_failed) return S_OK;
                    COREWEBVIEW2_PROCESS_FAILED_KIND kind = COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED;
                    args->get_ProcessFailedKind(&kind);
                    if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED) {
                        host->cb.on_process_failed(host->cb.context, 0);
                    } else if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED ||
                               kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_UNRESPONSIVE) {
                        host->cb.on_process_failed(host->cb.context, 1);
                    }
                    return S_OK;
                }).get(),
            &token);
    }
}

void configureView(View *view) {
    Com<ICoreWebView2Settings> settings;
    if (SUCCEEDED(view->webview->get_Settings(settings.put())) && settings) {
        settings->put_AreDefaultScriptDialogsEnabled(FALSE);   // alert() etc. must never block a hidden page
        settings->put_IsStatusBarEnabled(FALSE);
        settings->put_AreHostObjectsAllowed(FALSE);
        settings->put_IsWebMessageEnabled(FALSE);
    }
}

void createController(View *view) {
    Host *host = view->host;
    auto handler = makeHandler<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler, HRESULT, ICoreWebView2Controller *>(
        [view, host](HRESULT hr, ICoreWebView2Controller *controller) -> HRESULT {
            if (host->dead || view->closed) return S_OK;
            if (FAILED(hr) || !controller) {
                if (!view->popup) {
                    if (host->cb.on_ready) host->cb.on_ready(host->cb.context, FAILED(hr) ? static_cast<int32_t>(hr) : -1);
                } else if (view->onCreated) {
                    view->onCreated();
                    view->onCreated = nullptr;
                    postCloseView(view);
                }
                return S_OK;
            }
            view->controller = Com<ICoreWebView2Controller>(controller);
            if (FAILED(controller->get_CoreWebView2(view->webview.put())) || !view->webview) {
                if (!view->popup && host->cb.on_ready) host->cb.on_ready(host->cb.context, -2);
                return S_OK;
            }
            RECT bounds;
            GetClientRect(view->hwnd, &bounds);
            controller->put_Bounds(bounds);
            // Always "visible" to Chromium, even while the window is parked off-screen.
            controller->put_IsVisible(TRUE);
            configureView(view);
            attachHandlers(view);
            if (view->popup) {
                // Pop-ups run the same document scripts as the helper's page (shared user content controller on the Mac).
                installScripts(view, false);
                if (view->onCreated) {
                    view->onCreated();
                    view->onCreated = nullptr;
                }
                return S_OK;
            }
            host->ready = true;
            installScripts(view, true);
            auto work = std::move(host->pending);
            host->pending.clear();
            if (host->cb.on_ready) host->cb.on_ready(host->cb.context, 0);
            for (auto &item : work) item();
            return S_OK;
        });
    view->host->environment->CreateCoreWebView2Controller(view->hwnd, handler.get());
}

void createEnvironment(Host *host) {
    SHCreateDirectoryExW(nullptr, host->userDataFolder.c_str(), nullptr);
    Com<ICoreWebView2EnvironmentOptions> options;
    *options.put() = new EnvironmentOptions(host->browserArguments);
    auto handler = makeHandler<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler, HRESULT, ICoreWebView2Environment *>(
        [host](HRESULT hr, ICoreWebView2Environment *environment) -> HRESULT {
            if (host->dead) return S_OK;
            if (FAILED(hr) || !environment) {
                if (host->cb.on_ready) host->cb.on_ready(host->cb.context, FAILED(hr) ? static_cast<int32_t>(hr) : -1);
                return S_OK;
            }
            host->environment = Com<ICoreWebView2Environment>(environment);
            createController(host->main);
            return S_OK;
        });
    HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(nullptr, host->userDataFolder.c_str(), options.get(), handler.get());
    if (FAILED(hr) && host->cb.on_ready) host->cb.on_ready(host->cb.context, static_cast<int32_t>(hr));
}

HANDLE g_powerRequest = nullptr;

}  // namespace

// MARK: - C API: main thread

extern "C" {

int32_t lyra_ui_init(void) {
    if (g_messageWindow) return 0;
    g_uiThread = GetCurrentThreadId();
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) return static_cast<int32_t>(hr);
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = messageWindowProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"LyraWinUIMessageWindow";
    RegisterClassExW(&wc);
    g_messageWindow = CreateWindowExW(0, wc.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, wc.hInstance, nullptr);
    return g_messageWindow ? 0 : -1;
}

int32_t lyra_ui_run(void) {
    MSG msg;
    while (true) {
        BOOL got = GetMessageW(&msg, nullptr, 0, 0);
        if (got == 0) return static_cast<int32_t>(msg.wParam);
        if (got < 0) return -1;
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}

void lyra_ui_quit(int32_t code) {
    if (g_uiThread) PostThreadMessageW(g_uiThread, WM_QUIT, static_cast<WPARAM>(code), 0);
}

void lyra_ui_post(lyra_ui_fn fn, void *context) {
    if (!g_messageWindow || !fn) return;
    auto *item = new PostItem{fn, context};
    if (!PostMessageW(g_messageWindow, WM_LYRA_POST, 0, reinterpret_cast<LPARAM>(item))) delete item;
}

uint64_t lyra_ui_timer(uint32_t interval_ms, int32_t repeating, lyra_ui_fn fn, void *context) {
    if (!g_messageWindow || !fn) return 0;
    UINT_PTR id = g_nextTimerID++;
    if (!SetTimer(g_messageWindow, id, interval_ms < USER_TIMER_MINIMUM ? USER_TIMER_MINIMUM : interval_ms, nullptr)) return 0;
    g_timers[id] = TimerEntry{fn, context, repeating != 0};
    return static_cast<uint64_t>(id);
}

void lyra_ui_cancel_timer(uint64_t id) {
    auto it = g_timers.find(static_cast<UINT_PTR>(id));
    if (it == g_timers.end()) return;
    if (g_messageWindow) KillTimer(g_messageWindow, it->first);
    g_timers.erase(it);
}

// MARK: - C API: runtime and console

int32_t lyra_webview2_runtime_version(char *version_utf8, int32_t capacity) {
    LPWSTR version = nullptr;
    HRESULT hr = GetAvailableCoreWebView2BrowserVersionString(nullptr, &version);
    if (FAILED(hr) || !version || !*version) {
        if (version) CoTaskMemFree(version);
        return 0;
    }
    if (version_utf8 && capacity > 0) {
        int n = WideCharToMultiByte(CP_UTF8, 0, version, -1, version_utf8, capacity, nullptr, nullptr);
        if (n <= 0) version_utf8[0] = 0;
    }
    CoTaskMemFree(version);
    return 1;
}

void lyra_attach_parent_console(void) {
    static bool done = false;
    if (done) return;
    done = true;
    auto missing = [](HANDLE h) { return h == nullptr || h == INVALID_HANDLE_VALUE; };
    bool needOut = missing(GetStdHandle(STD_OUTPUT_HANDLE)), needErr = missing(GetStdHandle(STD_ERROR_HANDLE));
    if (!needOut && !needErr) return;
    if (!AttachConsole(ATTACH_PARENT_PROCESS)) return;
    FILE *f = nullptr;
    if (needOut && freopen_s(&f, "CONOUT$", "w", stdout) == 0) {
        setvbuf(stdout, nullptr, _IONBF, 0);
        SetStdHandle(STD_OUTPUT_HANDLE, (HANDLE)_get_osfhandle(_fileno(stdout)));   // children inherit it too
    }
    if (needErr && freopen_s(&f, "CONOUT$", "w", stderr) == 0) {
        setvbuf(stderr, nullptr, _IONBF, 0);
        SetStdHandle(STD_ERROR_HANDLE, (HANDLE)_get_osfhandle(_fileno(stderr)));
    }
}

// MARK: - C API: power

void lyra_power_begin(const char *reason_utf8) {
    // Efficiency mode (EcoQoS) and timer-resolution throttling off: this is a live audio path.
    PROCESS_POWER_THROTTLING_STATE state{};
    state.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
    state.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED | PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION;
    state.StateMask = 0;
    SetProcessInformation(GetCurrentProcess(), ProcessPowerThrottling, &state, sizeof(state));

    if (!g_powerRequest) {
        static std::wstring reason;
        reason = widen(reason_utf8);
        if (reason.empty()) reason = L"Lyra live audio deck";
        REASON_CONTEXT context{};
        context.Version = POWER_REQUEST_CONTEXT_VERSION;
        context.Flags = POWER_REQUEST_CONTEXT_SIMPLE_STRING;
        context.Reason.SimpleReasonString = const_cast<LPWSTR>(reason.c_str());
        HANDLE request = PowerCreateRequest(&context);
        if (request && request != INVALID_HANDLE_VALUE) {
            PowerSetRequest(request, PowerRequestSystemRequired);
            PowerSetRequest(request, PowerRequestExecutionRequired);
            g_powerRequest = request;
        }
    }
    SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED);
}

void lyra_power_end(void) {
    SetThreadExecutionState(ES_CONTINUOUS);
    if (g_powerRequest) {
        PowerClearRequest(g_powerRequest, PowerRequestSystemRequired);
        PowerClearRequest(g_powerRequest, PowerRequestExecutionRequired);
        CloseHandle(g_powerRequest);
        g_powerRequest = nullptr;
    }
}

// MARK: - C API: WebView host

LyraWVHost *lyra_wv_create(const char *user_data_folder_utf8, const char *browser_arguments_utf8,
                           const LyraWVCallbacks *callbacks) {
    auto *host = new Host();
    if (callbacks) host->cb = *callbacks;
    host->userDataFolder = widen(user_data_folder_utf8);
    host->browserArguments = widen(browser_arguments_utf8);
    auto *view = new View();
    view->host = host;
    view->popup = false;
    host->main = view;
    view->hwnd = createViewWindow(view, L"Lyra Deck", false);
    if (!view->hwnd) {
        if (host->cb.on_ready) host->cb.on_ready(host->cb.context, -3);
        return host;
    }
    createEnvironment(host);
    return host;
}

void lyra_wv_destroy(LyraWVHost *host) {
    if (!host || host->dead) return;
    host->dead = true;
    if (host->deckAudio) {
        lyra_deckaudio_attach_page(host->deckAudio, nullptr, 0);   // the drain thread lets go of the memory first
        host->deckAudio = nullptr;
    }
    if (host->tapBuffer) {
        host->tapBuffer->Close();
        host->tapBuffer.reset();
    }
    host->pending.clear();
    host->afterScripts.clear();
    auto popups = host->popups;
    for (View *popup : popups) closeView(popup);
    if (host->main) closeView(host->main);
    // The host struct is leaked on purpose: late callbacks check `dead`.
}

void lyra_wv_navigate(LyraWVHost *host, const char *url_utf8, uint64_t request_token) {
    if (!host) return;
    std::wstring url = widen(url_utf8);
    runWhenReady(host, [host, url, request_token]() {
        runAfterScripts(host, [host, url, request_token]() {
            if (host->dead || !host->main || !host->main->webview) return;
            host->pendingToken = request_token;
            if (FAILED(host->main->webview->Navigate(url.c_str()))) host->pendingToken = 0;
        });
    });
}

int32_t lyra_wv_get_source(LyraWVHost *host, char *buffer, int32_t capacity) {
    if (buffer && capacity > 0) buffer[0] = 0;
    if (!host || host->dead || !host->main || !host->main->webview) return 0;
    LPWSTR source = nullptr;
    if (FAILED(host->main->webview->get_Source(&source)) || !source) return 0;
    std::string text = narrow(source);
    CoTaskMemFree(source);
    if (buffer && capacity > 0) {
        size_t n = std::min(text.size(), static_cast<size_t>(capacity - 1));
        memcpy(buffer, text.data(), n);
        buffer[n] = 0;
    }
    return static_cast<int32_t>(text.size());
}

void lyra_wv_execute_script(LyraWVHost *host, const char *script_utf8, lyra_wv_script_done_fn done, void *context) {
    if (!host) return;
    std::wstring script = widen(script_utf8);
    runWhenReady(host, [host, script, done, context]() {
        if (host->dead || !host->main || !host->main->webview) {
            if (done) done(context, E_FAIL, nullptr);
            return;
        }
        auto handler = makeHandler<ICoreWebView2ExecuteScriptCompletedHandler, HRESULT, LPCWSTR>(
            [host, done, context](HRESULT hr, LPCWSTR result) -> HRESULT {
                if (host->dead) return S_OK;
                if (!done) return S_OK;
                if (FAILED(hr) || !result) {
                    done(context, static_cast<int32_t>(hr), nullptr);
                } else {
                    std::string json = narrow(result);
                    done(context, 0, json.c_str());
                }
                return S_OK;
            });
        HRESULT hr = host->main->webview->ExecuteScript(script.c_str(), handler.get());
        if (FAILED(hr) && done) done(context, static_cast<int32_t>(hr), nullptr);
    });
}

void lyra_wv_set_document_scripts(LyraWVHost *host, const char *const *scripts_utf8, int32_t count) {
    if (!host) return;
    std::vector<std::wstring> scripts;
    for (int32_t i = 0; i < count; i++) scripts.push_back(widen(scripts_utf8[i]));
    runWhenReady(host, [host, scripts]() mutable {
        if (host->dead || !host->main) return;
        host->documentScripts = std::move(scripts);
        installScripts(host->main, true);
    });
}

void lyra_wv_add_cookies(LyraWVHost *host, const LyraWVCookie *cookies, int32_t count) {
    if (!host || count <= 0) return;
    struct Item {
        std::wstring name, value, domain, path;
        bool secure, httpOnly;
        double expires;
    };
    std::vector<Item> items;
    for (int32_t i = 0; i < count; i++) {
        const LyraWVCookie &c = cookies[i];
        std::wstring path = widen(c.path);
        items.push_back(Item{widen(c.name), widen(c.value), widen(c.domain), path.empty() ? L"/" : path,
                             c.secure != 0, c.http_only != 0, c.expires_unix});
    }
    runWhenReady(host, [host, items]() {
        if (host->dead || !host->main || !host->main->webview) return;
        Com<ICoreWebView2_2> wv2 = host->main->webview.as<ICoreWebView2_2>();
        if (!wv2) return;
        Com<ICoreWebView2CookieManager> manager;
        if (FAILED(wv2->get_CookieManager(manager.put())) || !manager) return;
        for (const Item &item : items) {
            Com<ICoreWebView2Cookie> cookie;
            if (FAILED(manager->CreateCookie(item.name.c_str(), item.value.c_str(), item.domain.c_str(),
                                             item.path.c_str(), cookie.put())) || !cookie) {
                continue;
            }
            if (item.expires >= 0) cookie->put_Expires(item.expires);
            cookie->put_IsSecure(item.secure ? TRUE : FALSE);
            cookie->put_IsHttpOnly(item.httpOnly ? TRUE : FALSE);
            manager->AddOrUpdateCookie(cookie.get());
        }
    });
}

void lyra_wv_get_cookies(LyraWVHost *host, lyra_wv_cookies_done_fn done, void *context) {
    if (!host || !done) return;
    runWhenReady(host, [host, done, context]() {
        auto fail = [&]() { done(context, nullptr, 0); };
        if (host->dead || !host->main || !host->main->webview) return fail();
        Com<ICoreWebView2_2> wv2 = host->main->webview.as<ICoreWebView2_2>();
        Com<ICoreWebView2CookieManager> manager;
        if (!wv2 || FAILED(wv2->get_CookieManager(manager.put())) || !manager) return fail();
        auto handler = makeHandler<ICoreWebView2GetCookiesCompletedHandler, HRESULT, ICoreWebView2CookieList *>(
            [host, done, context](HRESULT hr, ICoreWebView2CookieList *list) -> HRESULT {
                if (host->dead) return S_OK;
                UINT count = 0;
                if (FAILED(hr) || !list || FAILED(list->get_Count(&count)) || count == 0) {
                    done(context, nullptr, 0);
                    return S_OK;
                }
                struct Row {
                    std::string name, value, domain, path;
                };
                std::vector<Row> rows;
                std::vector<LyraWVCookie> native;
                rows.reserve(count);
                for (UINT i = 0; i < count; i++) {
                    Com<ICoreWebView2Cookie> cookie;
                    if (FAILED(list->GetValueAtIndex(i, cookie.put())) || !cookie) continue;
                    LPWSTR name = nullptr, value = nullptr, domain = nullptr, path = nullptr;
                    cookie->get_Name(&name);
                    cookie->get_Value(&value);
                    cookie->get_Domain(&domain);
                    cookie->get_Path(&path);
                    BOOL secure = FALSE, httpOnly = FALSE, session = FALSE;
                    double expires = 0;
                    cookie->get_IsSecure(&secure);
                    cookie->get_IsHttpOnly(&httpOnly);
                    cookie->get_IsSession(&session);
                    cookie->get_Expires(&expires);
                    rows.push_back(Row{name ? narrow(name) : "", value ? narrow(value) : "", domain ? narrow(domain) : "",
                                       path ? narrow(path) : "/"});
                    if (name) CoTaskMemFree(name);
                    if (value) CoTaskMemFree(value);
                    if (domain) CoTaskMemFree(domain);
                    if (path) CoTaskMemFree(path);
                    LyraWVCookie c{};
                    c.secure = secure ? 1 : 0;
                    c.http_only = httpOnly ? 1 : 0;
                    c.expires_unix = session ? -1.0 : expires;
                    native.push_back(c);
                }
                for (size_t i = 0; i < rows.size(); i++) {   // pointers taken after `rows` stopped growing
                    native[i].name = rows[i].name.c_str();
                    native[i].value = rows[i].value.c_str();
                    native[i].domain = rows[i].domain.c_str();
                    native[i].path = rows[i].path.c_str();
                }
                done(context, native.data(), static_cast<int32_t>(native.size()));
                return S_OK;
            });
        if (FAILED(manager->GetCookies(L"", handler.get()))) fail();
    });
}

void lyra_wv_enable_deck_audio_tap(LyraWVHost *host, LyraDeckAudio *audio) {
    if (!host || !audio) return;
    runWhenReady(host, [host, audio]() {
        if (host->dead || host->deckAudio) return;
        Com<ICoreWebView2Environment12> env12 = host->environment.as<ICoreWebView2Environment12>();
        Com<ICoreWebView2SharedBuffer> buffer;
        if (!env12 || FAILED(env12->CreateSharedBuffer(lyra_deckaudio_page_bytes(), buffer.put())) || !buffer) return;
        BYTE *raw = nullptr;
        if (FAILED(buffer->get_Buffer(&raw)) || !raw) return;
        host->tapBuffer = buffer;
        host->deckAudio = audio;
        lyra_deckaudio_attach_page(audio, raw, lyra_deckaudio_page_bytes());
        // The first document may already be loading; later ones are handled by the navigation events.
        postTapBuffer(host);
        deliverTapBuffer(host);
    });
}

int32_t lyra_wv_deck_audio_tap_supported(LyraWVHost *host) {
    if (!host || !host->environment) return 0;
    return host->environment.as<ICoreWebView2Environment12>() ? 1 : 0;
}

void lyra_wv_set_virtual_host(LyraWVHost *host, const char *host_name_utf8, const char *folder_utf8) {
    if (!host) return;
    std::wstring name = widen(host_name_utf8), folder = widen(folder_utf8);
    runWhenReady(host, [host, name, folder]() {
        if (host->dead || !host->main || !host->main->webview) return;
        Com<ICoreWebView2_3> wv3 = host->main->webview.as<ICoreWebView2_3>();
        if (wv3) wv3->SetVirtualHostNameToFolderMapping(name.c_str(), folder.c_str(), COREWEBVIEW2_HOST_RESOURCE_ACCESS_KIND_ALLOW);
    });
}

void lyra_wv_set_title(LyraWVHost *host, const char *title_utf8) {
    if (!host || host->dead || !host->main || !host->main->hwnd) return;
    SetWindowTextW(host->main->hwnd, widen(title_utf8).c_str());
}

void lyra_wv_set_popup_title(LyraWVHost *host, const char *title_utf8) {
    if (!host) return;
    host->popupTitle = widen(title_utf8);
}

void lyra_wv_show(LyraWVHost *host, int32_t width, int32_t height, int32_t topmost) {
    if (!host || host->dead || !host->main || !host->main->hwnd) return;
    HWND hwnd = host->main->hwnd;
    LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    ex &= ~static_cast<LONG_PTR>(WS_EX_NOACTIVATE);
    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex);
    if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
    int w = 0, h = 0, x = 0, y = 0;
    outerSize(hwnd, kViewStyle, static_cast<DWORD>(ex), width, height, &w, &h);
    centeredOrigin(w, h, &x, &y);
    SetWindowPos(hwnd, topmost ? HWND_TOPMOST : HWND_NOTOPMOST, x, y, w, h, SWP_SHOWWINDOW | SWP_FRAMECHANGED);
    bringToForeground(hwnd);
    if (host->main->controller) host->main->controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
    host->visible = true;
}

void lyra_wv_hide(LyraWVHost *host) {
    if (!host || host->dead || !host->main || !host->main->hwnd) return;
    HWND hwnd = host->main->hwnd;
    bool wasForeground = GetForegroundWindow() == hwnd;
    LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    ex |= WS_EX_NOACTIVATE;
    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex);
    // Giving up the foreground (the user goes back to what they were doing) needs a real hide first.
    if (wasForeground || IsIconic(hwnd)) ShowWindow(hwnd, SW_HIDE);
    int w = 0, h = 0;
    outerSize(hwnd, kViewStyle, static_cast<DWORD>(ex), 640, 480, &w, &h);
    SetWindowPos(hwnd, HWND_NOTOPMOST, kOffscreenX, kOffscreenY, w, h, SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_FRAMECHANGED);
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    if (host->main->controller) host->main->controller->put_IsVisible(TRUE);
    host->visible = false;
}

int32_t lyra_wv_is_visible(LyraWVHost *host) {
    return (host && !host->dead && host->visible) ? 1 : 0;
}

int32_t lyra_wv_popup_count(LyraWVHost *host) {
    return host ? static_cast<int32_t>(host->popups.size()) : 0;
}

void lyra_wv_close_popups(LyraWVHost *host) {
    if (!host || host->dead) return;
    auto popups = host->popups;
    for (View *popup : popups) closeView(popup);
}

}  // extern "C"
