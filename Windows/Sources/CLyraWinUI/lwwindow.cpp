// Win32 window, DirectComposition swap chain, input, run loop, EDIT hosting, clipboard.
#include "lwinternal.h"
#include <dwmapi.h>
#include <shobjidl.h>
#include <algorithm>
#include <cstring>
#include <cstdio>
#include <io.h>

static const wchar_t *kClassName = L"LyraWinUIWindow";
static std::vector<LWWindow *> g_windows;
static bool g_quit = false;
static bool g_quitOnLastWindow = false;   // only while lw_loop_run is driving the loop
static bool g_classRegistered = false;
static LWLoopHooks g_hooks = {};          // the hooks of the loop being driven (modal loops reuse them)
static bool g_haveHooks = false;
static bool g_inService = false;

// Runs the Swift side's main-queue / RunLoop.main work. Called from the loop and from every Windows modal loop
// (live resize, menus, file dialogs) so timers and MainActor work keep running while those own the thread.
static void service_main() {
    if (!g_haveHooks || !g_hooks.drain_main_queue || g_inService) return;
    g_inService = true;
    g_hooks.drain_main_queue(g_hooks.user);
    g_inService = false;
}

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

int lw_emit(LWWindow *w, LWEvent &ev) {
    if (!w || !w->cb) return 0;
    return w->cb(w->user, w, &ev);
}

static uint32_t current_modifiers() {
    uint32_t m = 0;
    if (GetKeyState(VK_SHIFT) & 0x8000) m |= LW_MOD_SHIFT;
    if (GetKeyState(VK_CONTROL) & 0x8000) m |= LW_MOD_CTRL;
    if (GetKeyState(VK_MENU) & 0x8000) m |= LW_MOD_ALT;
    if ((GetKeyState(VK_LWIN) | GetKeyState(VK_RWIN)) & 0x8000) m |= LW_MOD_META;
    return m;
}

// ---------------------------------------------------------------------------------------------------
// Swap chain + composition
// ---------------------------------------------------------------------------------------------------

void lw_window_release_swapchain(LWWindow *w) {
    w->back.Reset();
    if (w->waitable) { CloseHandle(w->waitable); w->waitable = nullptr; }
    w->visual.Reset();
    w->target.Reset();
    w->sc.Reset();
}

static bool make_back_bitmap(LWWindow *w) {
    LWGfx *g = w->g;
    ComPtr<IDXGISurface> surface;
    if (FAILED(w->sc->GetBuffer(0, __uuidof(IDXGISurface), (void **)surface.GetAddressOf()))) return false;
    D2D1_BITMAP_PROPERTIES1 p = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
                                                         D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
                                                         96.0f * w->scale, 96.0f * w->scale);
    return SUCCEEDED(g->dc->CreateBitmapFromDxgiSurface(surface.Get(), &p, w->back.ReleaseAndGetAddressOf()));
}

bool lw_window_make_swapchain(LWWindow *w) {
    LWGfx *g = w->g;
    RECT rc;
    GetClientRect(w->hwnd, &rc);
    w->pw = std::max(1, (int)(rc.right - rc.left));
    w->ph = std::max(1, (int)(rc.bottom - rc.top));
    ComPtr<IDXGIAdapter> adapter;
    ComPtr<IDXGIFactory2> factory;
    if (FAILED(g->dxgiDevice->GetAdapter(adapter.GetAddressOf()))) return false;
    if (FAILED(adapter->GetParent(__uuidof(IDXGIFactory2), (void **)factory.GetAddressOf()))) return false;
    DXGI_SWAP_CHAIN_DESC1 d = {};
    d.Width = (UINT)w->pw;
    d.Height = (UINT)w->ph;
    d.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    d.SampleDesc.Count = 1;
    d.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    d.BufferCount = 2;
    d.Scaling = DXGI_SCALING_STRETCH;
    d.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    d.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;
    d.Flags = DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
    ComPtr<IDXGISwapChain1> sc1;
    if (FAILED(factory->CreateSwapChainForComposition(g->d3d.Get(), &d, nullptr, sc1.GetAddressOf()))) return false;
    if (FAILED(sc1.As(&w->sc))) return false;
    w->sc->SetMaximumFrameLatency(1);
    w->waitable = w->sc->GetFrameLatencyWaitableObject();
    if (FAILED(g->dcomp->CreateTargetForHwnd(w->hwnd, TRUE, w->target.GetAddressOf()))) return false;
    if (FAILED(g->dcomp->CreateVisual(w->visual.GetAddressOf()))) return false;
    if (FAILED(w->visual->SetContent(w->sc.Get()))) return false;
    if (FAILED(w->target->SetRoot(w->visual.Get()))) return false;
    if (FAILED(g->dcomp->Commit())) return false;
    w->pendingResize = false;
    return make_back_bitmap(w);
}

static bool resize_swapchain(LWWindow *w) {
    LWGfx *g = w->g;
    RECT rc;
    GetClientRect(w->hwnd, &rc);
    int pw = std::max(1, (int)(rc.right - rc.left)), ph = std::max(1, (int)(rc.bottom - rc.top));
    w->pendingResize = false;
    if (pw == w->pw && ph == w->ph && w->back) return true;
    w->back.Reset();
    if (g->dc) g->dc->SetTarget(nullptr);
    HRESULT hr = w->sc->ResizeBuffers(0, (UINT)pw, (UINT)ph, DXGI_FORMAT_UNKNOWN,
                                      DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT);
    if (hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET) return lw_gfx_recover(g);
    if (FAILED(hr)) return false;
    w->pw = pw;
    w->ph = ph;
    return make_back_bitmap(w);
}

// ---------------------------------------------------------------------------------------------------
// Window procedure
// ---------------------------------------------------------------------------------------------------

static LPARAM unused_lp;

static void send_mouse(LWWindow *w, int type, LPARAM lp, int button, int clicks) {
    LWEvent ev = {};
    ev.type = type;
    ev.x = (float)GET_X_LPARAM(lp) / w->scale;
    ev.y = (float)GET_Y_LPARAM(lp) / w->scale;
    ev.button = button;
    ev.clicks = clicks;
    ev.modifiers = current_modifiers();
    ev.scale = w->scale;
    lw_emit(w, ev);
}

// Drops any pressed/hover state held by the toolkit's view routing (the host turns this into a mouse cancel).
static void reset_mouse_routing(LWWindow *w) {
    w->buttonsDown = 0;
    LWEvent ev = {};
    ev.type = LW_EV_MOUSE_CANCEL;
    lw_emit(w, ev);
}

static void mouse_down(LWWindow *w, LPARAM lp, int button, int clicks) {
    bool first = w->buttonsDown == 0;
    SetFocus(w->hwnd);
    w->buttonsDown |= 1 << button;
    send_mouse(w, LW_EV_MOUSE_DOWN, lp, button, clicks);
    // Handling the press may have moved focus into a native EDIT popup. The popup sits over the field, so the button
    // release is delivered to it and never reaches this window: forget the press now (otherwise the pressed target and
    // the button state stay stale, hover stops and the next drag gets no capture). Activating the popup while this
    // window holds capture would also make the system re-activate this window, so capture is only taken otherwise.
    if (GetFocus() != w->hwnd) { reset_mouse_routing(w); return; }
    if (first) SetCapture(w->hwnd);
}

static void mouse_up(LWWindow *w, LPARAM lp, int button) {
    send_mouse(w, LW_EV_MOUSE_UP, lp, button, 1);
    w->buttonsDown &= ~(1 << button);
    if (w->buttonsDown == 0 && GetCapture() == w->hwnd) ReleaseCapture();
}

static HCURSOR cursor_handle(int c) {
    LPCWSTR id = IDC_ARROW;
    switch (c) {
    case LW_CURSOR_IBEAM: id = IDC_IBEAM; break;
    case LW_CURSOR_HAND: id = IDC_HAND; break;
    case LW_CURSOR_SIZE_NS: id = IDC_SIZENS; break;
    case LW_CURSOR_SIZE_WE: id = IDC_SIZEWE; break;
    case LW_CURSOR_SIZE_ALL: id = IDC_SIZEALL; break;
    case LW_CURSOR_NO: id = IDC_NO; break;
    case LW_CURSOR_CROSS: id = IDC_CROSS; break;
    }
    return LoadCursorW(nullptr, id);
}

static void layout_edit(LWEdit *e);
static void rebuild_edit_font(LWEdit *e);

// ---------------------------------------------------------------------------------------------------
// OLE drop target: files (CF_HDROP) and text (CF_UNICODETEXT)
// ---------------------------------------------------------------------------------------------------

namespace {
struct LWDropFiles { DWORD pFiles; POINT pt; BOOL fNC; BOOL fWide; };   // the shell's DROPFILES header
struct DropTarget : IDropTarget {
    LWWindow *w;
    LONG refs = 1;
    explicit DropTarget(LWWindow *win) : w(win) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **out) override {
        if (riid == IID_IUnknown || riid == IID_IDropTarget) { *out = static_cast<IDropTarget *>(this); AddRef(); return S_OK; }
        *out = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return (ULONG)InterlockedIncrement(&refs); }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = (ULONG)InterlockedDecrement(&refs);
        if (r == 0) delete this;
        return r;
    }

    static bool accepts(IDataObject *d) {
        FORMATETC f = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
        FORMATETC t = {CF_UNICODETEXT, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
        return d && (d->QueryGetData(&f) == S_OK || d->QueryGetData(&t) == S_OK);
    }

    void over(POINTL pt, DWORD *effect, int type) {
        POINT p = {pt.x, pt.y};
        ScreenToClient(w->hwnd, &p);
        LWEvent ev = {};
        ev.type = type;
        ev.x = (float)p.x / w->scale;
        ev.y = (float)p.y / w->scale;
        ev.scale = w->scale;
        lw_emit(w, ev);
        if (effect) *effect = DROPEFFECT_COPY;
    }

    HRESULT STDMETHODCALLTYPE DragEnter(IDataObject *d, DWORD, POINTL pt, DWORD *effect) override {
        if (!accepts(d)) { if (effect) *effect = DROPEFFECT_NONE; return S_OK; }
        over(pt, effect, LW_EV_DROP_OVER);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL pt, DWORD *effect) override {
        over(pt, effect, LW_EV_DROP_OVER);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragLeave() override {
        LWEvent ev = {};
        ev.type = LW_EV_DROP_LEAVE;
        lw_emit(w, ev);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Drop(IDataObject *d, DWORD, POINTL pt, DWORD *effect) override {
        std::string payload;
        int isFiles = 0;
        FORMATETC f = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
        FORMATETC t = {CF_UNICODETEXT, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
        STGMEDIUM m = {};
        if (d && d->GetData(&f, &m) == S_OK) {
            // DROPFILES header then a double-NUL terminated list of paths (read by hand: no shell32 dependency).
            const BYTE *base = (const BYTE *)GlobalLock(m.hGlobal);
            if (base) {
                const LWDropFiles *df = (const LWDropFiles *)base;
                if (df->fWide) {
                    const wchar_t *p = (const wchar_t *)(base + df->pFiles);
                    while (*p) {
                        size_t n = wcslen(p);
                        if (!payload.empty()) payload += "\n";
                        payload += lw_narrow(p, (int)n);
                        p += n + 1;
                    }
                }
                GlobalUnlock(m.hGlobal);
            }
            ReleaseStgMedium(&m);
            isFiles = 1;
        } else if (d && d->GetData(&t, &m) == S_OK) {
            const wchar_t *p = (const wchar_t *)GlobalLock(m.hGlobal);
            if (p) { payload = lw_narrow(p, -1); GlobalUnlock(m.hGlobal); }
            ReleaseStgMedium(&m);
        }
        POINT p = {pt.x, pt.y};
        ScreenToClient(w->hwnd, &p);
        LWEvent ev = {};
        ev.type = LW_EV_DROP;
        ev.x = (float)p.x / w->scale;
        ev.y = (float)p.y / w->scale;
        ev.button = isFiles;
        ev.scale = w->scale;
        ev.text = payload.c_str();
        lw_emit(w, ev);
        if (effect) *effect = payload.empty() ? DROPEFFECT_NONE : DROPEFFECT_COPY;
        return S_OK;
    }
};
}   // namespace

void lw_window_enable_drop(LWWindow *w) {
    if (!w || w->dropEnabled) return;
    DropTarget *t = new DropTarget(w);
    if (SUCCEEDED(RegisterDragDrop(w->hwnd, t))) w->dropEnabled = true;
    t->Release();   // the registration holds its own reference
}

int lw_window_drop_enabled(LWWindow *w) { return w && w->dropEnabled ? 1 : 0; }

namespace {
// A one-format IDataObject (CF_HDROP or CF_UNICODETEXT) for driving the registered drop target in tests.
struct TestData : IDataObject {
    LONG refs = 1;
    CLIPFORMAT format;
    std::wstring wide;          // text, or the double-NUL terminated file list
    explicit TestData(CLIPFORMAT f, std::wstring w) : format(f), wide(std::move(w)) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **out) override {
        if (riid == IID_IUnknown || riid == IID_IDataObject) { *out = static_cast<IDataObject *>(this); AddRef(); return S_OK; }
        *out = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return (ULONG)InterlockedIncrement(&refs); }
    ULONG STDMETHODCALLTYPE Release() override { ULONG r = (ULONG)InterlockedDecrement(&refs); if (!r) delete this; return r; }
    HRESULT STDMETHODCALLTYPE GetData(FORMATETC *f, STGMEDIUM *m) override {
        if (f->cfFormat != format) return DV_E_FORMATETC;
        size_t header = format == CF_HDROP ? sizeof(LWDropFiles) : 0;
        size_t bytes = header + (wide.size() + 1) * sizeof(wchar_t);
        HGLOBAL g = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes);
        BYTE *p = (BYTE *)GlobalLock(g);
        if (header) { LWDropFiles *df = (LWDropFiles *)p; df->pFiles = (DWORD)header; df->fWide = TRUE; }
        memcpy(p + header, wide.c_str(), wide.size() * sizeof(wchar_t));
        GlobalUnlock(g);
        m->tymed = TYMED_HGLOBAL; m->hGlobal = g; m->pUnkForRelease = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC *, STGMEDIUM *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC *f) override { return f->cfFormat == format ? S_OK : DV_E_FORMATETC; }
    HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC *, FORMATETC *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE SetData(FORMATETC *, STGMEDIUM *, BOOL) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD, IEnumFORMATETC **) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC *, DWORD, IAdviseSink *, DWORD *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA **) override { return E_NOTIMPL; }
};
}   // namespace

int lw_window_debug_drop(LWWindow *w, int files, const char *payload_utf8, float x_dip, float y_dip) {
    if (!w || !w->dropEnabled) return 0;
    // OLE keeps the registered target in a window property; drive it as the shell would.
    IDropTarget *target = (IDropTarget *)GetPropW(w->hwnd, L"OleDropTargetInterface");
    if (!target) return 0;
    std::wstring wide;
    if (files) {
        // "a\nb" becomes "a\0b\0\0".
        std::wstring in = lw_widen(payload_utf8);
        for (wchar_t c : in) wide.push_back(c == L'\n' ? L'\0' : c);
        wide.push_back(L'\0');
    } else {
        wide = lw_widen(payload_utf8);
    }
    TestData *d = new TestData(files ? CF_HDROP : CF_UNICODETEXT, wide);
    POINT p = {(LONG)std::lround(x_dip * w->scale), (LONG)std::lround(y_dip * w->scale)};
    ClientToScreen(w->hwnd, &p);
    POINTL pl = {p.x, p.y};
    DWORD effect = DROPEFFECT_COPY;
    HRESULT hr = target->DragEnter(d, MK_LBUTTON, pl, &effect);
    if (SUCCEEDED(hr)) hr = target->Drop(d, MK_LBUTTON, pl, &effect);
    d->Release();
    return SUCCEEDED(hr) ? 1 : 0;
}

void lw_window_toggle_fullscreen(LWWindow *w) {
    if (!w) return;
    LONG_PTR style = GetWindowLongPtrW(w->hwnd, GWL_STYLE);
    if (!w->fullscreen) {
        MONITORINFO mi = {sizeof(mi)};
        w->savedPlacement.length = sizeof(WINDOWPLACEMENT);
        if (GetWindowPlacement(w->hwnd, &w->savedPlacement) &&
            GetMonitorInfoW(MonitorFromWindow(w->hwnd, MONITOR_DEFAULTTONEAREST), &mi)) {
            SetWindowLongPtrW(w->hwnd, GWL_STYLE, style & ~(LONG_PTR)WS_OVERLAPPEDWINDOW);
            SetWindowPos(w->hwnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top, mi.rcMonitor.right - mi.rcMonitor.left,
                         mi.rcMonitor.bottom - mi.rcMonitor.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
            w->fullscreen = true;
        }
    } else {
        SetWindowLongPtrW(w->hwnd, GWL_STYLE, style | WS_OVERLAPPEDWINDOW);
        SetWindowPlacement(w->hwnd, &w->savedPlacement);
        SetWindowPos(w->hwnd, nullptr, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
        w->fullscreen = false;
    }
}

void lw_window_set_min_size(LWWindow *w, float wd, float hd) {
    if (!w) return;
    w->minW = wd;
    w->minH = hd;
}

static double qpc_ms_now() {
    static LARGE_INTEGER freq = {};
    if (freq.QuadPart == 0) QueryPerformanceFrequency(&freq);
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return (double)t.QuadPart * 1000.0 / (double)freq.QuadPart;
}

// Present sync interval. A windowed flip-model swap chain never tears, so SyncInterval 0 only drops the
// DXGI-side vblank throttle: the frame is still composed (and shown) at the next vblank. Measured with
// LyraWinPresentProbe, SyncInterval 1 makes dwm.exe spin from present arrival to vblank (50% of a core at 57 fps),
// SyncInterval 0 does not (6-7%); in the app dwm drops from ~14% to ~2%. LYRA_PRESENT_SYNC=1 selects SyncInterval 1.
static int present_sync_interval() {
    static int v = -1;
    if (v < 0) { char b[8]; v = GetEnvironmentVariableA("LYRA_PRESENT_SYNC", b, sizeof b) ? (atoi(b) ? 1 : 0) : 0; }
    return v;
}

// Frame phase. dwm.exe burns CPU from the moment a present arrives until it composes it at the next vblank
// (measured with LyraWinPresentProbe: ~97% of a core when presenting right after a vblank, falling roughly
// linearly to the idle floor as the present moves toward the compose start). The waitable object releases the
// next frame right after the previous vblank, i.e. the worst phase. So after the waitable fires, hold the frame
// until (next vblank - drawTime - margin) so the Present lands just ahead of the compose. The picture still
// appears at the same vblank, and the state it shows is fresher. LYRA_NO_FRAME_PHASE=1 restores
// present-immediately (only with LYRA_PRESENT_SYNC=1: with SyncInterval 0 the phase is also the frame pacing,
// since nothing else holds a frame back to its vblank).
static bool frame_phase_enabled() {
    static int v = -1;
    if (v < 0) {
        char b[8];
        v = (GetEnvironmentVariableA("LYRA_NO_FRAME_PHASE", b, sizeof b) && present_sync_interval() == 1) ? 0 : 1;
    }
    return v == 1;
}

// The display's vblank timeline: vblanks happen at anchorMs + k * periodMs (QPC milliseconds).
// DwmGetCompositionTimingInfo is a call into dwm.exe, so sample it a couple of times a second and extrapolate.
static bool vblank_timeline(double *periodMs, double *anchorMs) {
    static DWM_TIMING_INFO ti = {};
    static ULONGLONG sampledAt = 0;
    static LARGE_INTEGER freq = {};
    if (freq.QuadPart == 0) QueryPerformanceFrequency(&freq);
    ULONGLONG tick = GetTickCount64();
    if (ti.qpcRefreshPeriod == 0 || tick - sampledAt > 500) {
        DWM_TIMING_INFO fresh = {};
        fresh.cbSize = sizeof fresh;
        sampledAt = tick;
        if (FAILED(DwmGetCompositionTimingInfo(nullptr, &fresh)) || fresh.qpcRefreshPeriod == 0) { ti = {}; return false; }
        ti = fresh;
    }
    double toMs = 1000.0 / (double)freq.QuadPart;
    *periodMs = (double)ti.qpcRefreshPeriod * toMs;
    *anchorMs = (double)ti.qpcVBlank * toMs;
    return *periodMs >= 4.0 && *periodMs <= 50.0;
}

// Milliseconds to wait before starting this window's frame (0 = start now). Also picks the vblank the frame is
// aimed at (w->pendingTargetMs); each vblank is aimed at most once, so a window that is released early (SyncInterval
// 0 does not throttle) still produces one frame per refresh.
static double frame_phase_delay_ms(LWWindow *w) {
    if (!frame_phase_enabled()) return 0;
    double period, anchor;
    if (!vblank_timeline(&period, &anchor)) return 0;
    double now = qpc_ms_now();
    static double margin = [] { char b[16]; return GetEnvironmentVariableA("LYRA_FRAME_MARGIN_MS", b, sizeof b) ? atof(b) : 2.5; }();
    double lead = std::min(w->drawMs * 1.5 + margin, period - 1.0);
    // First vblank strictly ahead of now, and not the one the previous frame was aimed at.
    double v = anchor + std::ceil((now - anchor) / period + 1e-9) * period;
    while (v <= w->lastTargetMs + 0.5 * period) v += period;
    double delay = (v - now) - lead;
    if (delay < 0 && (v - now) <= 1.5) {   // too close to start a frame in time: aim at the following vblank
        v += period;
        delay += period;
    }
    w->pendingTargetMs = v;
    return delay > 0 ? delay : 0;
}

// LYRA_FRAME_STATS=1: per-window frame pacing diagnostics, printed to stderr at exit. A composition swap chain has
// no GetFrameStatistics, so each Present is placed on the vblank timeline: "steps" counts the vblank distance
// between consecutive presents (1 = one frame per refresh, 0 = two presents for the same vblank, 2+ = refresh(es)
// with no new frame), "lead" is the time from the Present call to the vblank that shows it (the latency beyond the
// draw itself), and the dwm counters give the compositor's own tally of displayed/dropped/missed frames.
struct LWFrameStats {
    uint64_t presents = 0, steps[4] = {}, stepsBig = 0, tight = 0;
    int64_t lastIdx = 0;
    bool have = false, haveOrigin = false;
    double originMs = 0;
    double leadSum = 0, leadMin = 1e9, leadMax = 0, dtMin = 1e9, dtMax = 0, lastPresentMs = 0;
    DWM_TIMING_INFO first = {};
    LWFrameStats *next = nullptr;
};
static LWFrameStats *g_statsHead = nullptr;
static bool frame_stats_enabled() {
    static int v = -1;
    if (v < 0) { char b[8]; v = GetEnvironmentVariableA("LYRA_FRAME_STATS", b, sizeof b) ? 1 : 0; }
    return v == 1;
}
static void frame_stats_print() {
    DWM_TIMING_INFO last = {};
    last.cbSize = sizeof last;
    bool haveLast = SUCCEEDED(DwmGetCompositionTimingInfo(nullptr, &last));
    for (LWFrameStats *s = g_statsHead; s; s = s->next) {
        fprintf(stderr, "frame-stats: presents=%llu steps0=%llu steps1=%llu steps2=%llu steps3=%llu steps4+=%llu "
                        "lead avg=%.2f min=%.2f max=%.2f ms (<1ms: %llu) present-interval min=%.2f max=%.2f ms",
                (unsigned long long)s->presents, (unsigned long long)s->steps[0], (unsigned long long)s->steps[1],
                (unsigned long long)s->steps[2], (unsigned long long)s->steps[3], (unsigned long long)s->stepsBig,
                s->presents ? s->leadSum / (double)s->presents : 0.0, s->leadMin, s->leadMax, (unsigned long long)s->tight,
                s->dtMin, s->dtMax);
        if (haveLast && s->first.cbSize)
            fprintf(stderr, " dwm: refreshes=%llu framesDisplayed=%llu dropped=%llu missed=%llu late=%llu",
                    (unsigned long long)(last.cRefresh - s->first.cRefresh),
                    (unsigned long long)(last.cFramesDisplayed - s->first.cFramesDisplayed),
                    (unsigned long long)(last.cFramesDropped - s->first.cFramesDropped),
                    (unsigned long long)(last.cFramesMissed - s->first.cFramesMissed),
                    (unsigned long long)(last.cFramesLate - s->first.cFramesLate));
        fprintf(stderr, "\n");
    }
    fflush(stderr);
}
static void frame_stats_record(LWWindow *w, double presentMs) {
    if (!w->fstats) {
        w->fstats = new LWFrameStats();
        w->fstats->next = g_statsHead;
        g_statsHead = w->fstats;
        w->fstats->first.cbSize = sizeof(DWM_TIMING_INFO);
        if (FAILED(DwmGetCompositionTimingInfo(nullptr, &w->fstats->first))) w->fstats->first.cbSize = 0;
        static bool reg = (atexit(frame_stats_print), true);
        (void)reg;
    }
    LWFrameStats *s = w->fstats;
    double period, anchor;
    if (!vblank_timeline(&period, &anchor)) return;
    if (!s->haveOrigin) { s->originMs = anchor; s->haveOrigin = true; }
    int64_t local = (int64_t)std::ceil((presentMs - anchor) / period);   // vblanks ahead of the latest timing sample
    int64_t idx = (int64_t)std::llround((anchor - s->originMs) / period) + local;   // absolute index of the vblank showing this frame
    double lead = anchor + (double)local * period - presentMs;
    if (s->have) {
        int64_t step = idx - s->lastIdx;
        if (step >= 0 && step < 4) s->steps[step]++; else s->stepsBig++;
        double dt = presentMs - s->lastPresentMs;
        s->dtMin = std::min(s->dtMin, dt);
        s->dtMax = std::max(s->dtMax, dt);
    }
    s->have = true;
    s->lastIdx = idx;
    s->lastPresentMs = presentMs;
    s->presents++;
    s->leadSum += lead;
    s->leadMin = std::min(s->leadMin, lead);
    s->leadMax = std::max(s->leadMax, lead);
    if (lead < 1.0) s->tight++;
}

static void emit_frame_now(LWWindow *w) {
    LWEvent ev = {};
    ev.type = LW_EV_FRAME;
    ev.scale = w->scale;
    w->frameRequested = false;
    w->frameReady = false;
    if (w->pendingTargetMs > w->lastTargetMs) w->lastTargetMs = w->pendingTargetMs;
    double t0 = qpc_ms_now();
    lw_emit(w, ev);
    double dt = qpc_ms_now() - t0;
    w->drawMs = std::max(w->drawMs * 0.9 + std::min(dt, 20.0) * 0.1, std::min(dt, 20.0) * 0.5);   // react fast to a slow frame
}

static LRESULT CALLBACK WndProc(HWND h, UINT m, WPARAM wp, LPARAM lp) {
    if (m == WM_NCCREATE) {
        CREATESTRUCTW *cs = (CREATESTRUCTW *)lp;
        SetWindowLongPtrW(h, GWLP_USERDATA, (LONG_PTR)cs->lpCreateParams);
        return DefWindowProcW(h, m, wp, lp);
    }
    LWWindow *w = (LWWindow *)GetWindowLongPtrW(h, GWLP_USERDATA);
    if (!w || !w->ready) return DefWindowProcW(h, m, wp, lp);
    switch (m) {
    case WM_GETMINMAXINFO: {
        if (w->minW > 0 && w->minH > 0) {
            UINT dpi = GetDpiForWindow(h);
            float s = (float)dpi / 96.0f;
            RECT r = {0, 0, (LONG)std::lround(w->minW * s), (LONG)std::lround(w->minH * s)};
            AdjustWindowRectExForDpi(&r, (DWORD)GetWindowLongPtrW(h, GWL_STYLE), FALSE, (DWORD)GetWindowLongPtrW(h, GWL_EXSTYLE), dpi);
            MINMAXINFO *mm = (MINMAXINFO *)lp;
            mm->ptMinTrackSize.x = r.right - r.left;
            mm->ptMinTrackSize.y = r.bottom - r.top;
            return 0;
        }
        break;
    }
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        BeginPaint(h, &ps);
        EndPaint(h, &ps);
        w->frameRequested = true;
        return 0;
    }
    case WM_SIZE: {
        if (wp == SIZE_MINIMIZED) return 0;
        w->pendingResize = true;
        resize_swapchain(w);
        for (LWEdit *e : w->edits) layout_edit(e);
        LWEvent ev = {};
        ev.type = LW_EV_RESIZE;
        ev.x = (float)LOWORD(lp) / w->scale;
        ev.y = (float)HIWORD(lp) / w->scale;
        ev.scale = w->scale;
        lw_emit(w, ev);
        // Draw synchronously so live resizing never shows stale or stretched content.
        if (w->inSizeMove) emit_frame_now(w);
        else w->frameRequested = true;
        return 0;
    }
    case WM_MOVE:
        for (LWEdit *e : w->edits) layout_edit(e);
        return 0;
    case WM_ENTERSIZEMOVE: w->inSizeMove = true; SetTimer(h, 1, 8, nullptr); return 0;
    case WM_EXITSIZEMOVE: w->inSizeMove = false; KillTimer(h, 1); w->frameRequested = true; return 0;
    // The system menu / menu bar loop owns the thread like the size-move loop does: keep the model alive.
    case WM_ENTERMENULOOP: w->inMenuLoop = true; SetTimer(h, 2, 16, nullptr); return 0;
    case WM_EXITMENULOOP: w->inMenuLoop = false; KillTimer(h, 2); w->frameRequested = true; return 0;
    case WM_TIMER:
        if (wp == 1 && w->inSizeMove) { service_main(); emit_frame_now(w); return 0; }
        if (wp == 2 && w->inMenuLoop) { service_main(); return 0; }
        break;
    case WM_SYSCOMMAND:
        // A bare Alt press would open the (absent) window menu and freeze the console in a menu loop.
        if ((wp & 0xFFF0) == SC_KEYMENU && lp == 0) return 0;
        break;
    case WM_DPICHANGED: {
        float ns = (float)HIWORD(wp) / 96.0f;
        RECT *r = (RECT *)lp;
        w->scale = ns;
        SetWindowPos(h, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER | SWP_NOACTIVATE);
        w->back.Reset();
        if (w->g->dc) w->g->dc->SetTarget(nullptr);
        w->pw = 0; // force back bitmap rebuild with the new DPI
        resize_swapchain(w);
        for (LWEdit *e : w->edits) { rebuild_edit_font(e); layout_edit(e); }
        LWEvent ev = {};
        ev.type = LW_EV_DPI;
        ev.scale = ns;
        lw_emit(w, ev);
        w->frameRequested = true;
        return 0;
    }
    case WM_MOUSEMOVE: {
        if (!w->mouseTracked) {
            TRACKMOUSEEVENT t = {sizeof(t), TME_LEAVE, h, 0};
            TrackMouseEvent(&t);
            w->mouseTracked = true;
        }
        send_mouse(w, LW_EV_MOUSE_MOVE, lp, 0, 0);
        return 0;
    }
    case WM_MOUSELEAVE: w->mouseTracked = false; { LWEvent ev = {}; ev.type = LW_EV_MOUSE_LEAVE; lw_emit(w, ev); } return 0;
    case WM_LBUTTONDOWN: mouse_down(w, lp, LW_BTN_LEFT, 1); return 0;
    case WM_LBUTTONDBLCLK: mouse_down(w, lp, LW_BTN_LEFT, 2); return 0;
    case WM_LBUTTONUP: mouse_up(w, lp, LW_BTN_LEFT); return 0;
    case WM_RBUTTONDOWN: mouse_down(w, lp, LW_BTN_RIGHT, 1); return 0;
    case WM_RBUTTONDBLCLK: mouse_down(w, lp, LW_BTN_RIGHT, 2); return 0;
    case WM_RBUTTONUP: mouse_up(w, lp, LW_BTN_RIGHT); return 0;
    case WM_MBUTTONDOWN: mouse_down(w, lp, LW_BTN_MIDDLE, 1); return 0;
    case WM_MBUTTONUP: mouse_up(w, lp, LW_BTN_MIDDLE); return 0;
    case WM_CAPTURECHANGED:
        if (w->buttonsDown != 0) {
            w->buttonsDown = 0;
            LWEvent ev = {};
            ev.type = LW_EV_MOUSE_CANCEL;
            lw_emit(w, ev);
        }
        return 0;
    case WM_MOUSEWHEEL:
    case WM_MOUSEHWHEEL: {
        POINT pt = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
        ScreenToClient(h, &pt);
        LWEvent ev = {};
        ev.type = LW_EV_MOUSE_WHEEL;
        ev.x = (float)pt.x / w->scale;
        ev.y = (float)pt.y / w->scale;
        float d = (float)GET_WHEEL_DELTA_WPARAM(wp) / (float)WHEEL_DELTA;
        if (m == WM_MOUSEWHEEL) ev.dy = d; else ev.dx = d;
        ev.modifiers = current_modifiers();
        lw_emit(w, ev);
        return 0;
    }
    case WM_SYSKEYDOWN:
    case WM_KEYDOWN:
    case WM_SYSKEYUP:
    case WM_KEYUP: {
        LWEvent ev = {};
        ev.type = (m == WM_KEYDOWN || m == WM_SYSKEYDOWN) ? LW_EV_KEY_DOWN : LW_EV_KEY_UP;
        ev.keycode = (uint32_t)wp;
        ev.is_repeat = (lp & (1 << 30)) ? 1 : 0;
        ev.modifiers = current_modifiers();
        lw_emit(w, ev);
        if (m == WM_SYSKEYDOWN || m == WM_SYSKEYUP) break; // let Alt+F4 etc. through
        return 0;
    }
    case WM_CHAR: {
        wchar_t c = (wchar_t)wp;
        uint32_t scalar = c;
        if (c >= 0xD800 && c <= 0xDBFF) { w->highSurrogate = c; return 0; }
        if (c >= 0xDC00 && c <= 0xDFFF) {
            if (!w->highSurrogate) return 0;
            scalar = 0x10000 + (((uint32_t)w->highSurrogate - 0xD800) << 10) + ((uint32_t)c - 0xDC00);
            w->highSurrogate = 0;
        }
        LWEvent ev = {};
        ev.type = LW_EV_CHAR;
        ev.character = scalar;
        ev.modifiers = current_modifiers();
        lw_emit(w, ev);
        return 0;
    }
    case WM_SETFOCUS: {
        // Focus coming back from an EDIT popup: a press that began before the hand-off never saw its release.
        bool physical = ((GetAsyncKeyState(VK_LBUTTON) | GetAsyncKeyState(VK_RBUTTON) | GetAsyncKeyState(VK_MBUTTON)) & 0x8000) != 0;
        if (w->buttonsDown != 0 && !physical && GetCapture() != w->hwnd) reset_mouse_routing(w);
        LWEvent ev = {}; ev.type = LW_EV_FOCUS; lw_emit(w, ev); return 0; }
    case WM_KILLFOCUS: { LWEvent ev = {}; ev.type = LW_EV_BLUR; lw_emit(w, ev); return 0; }
    case WM_SETCURSOR:
        if (LOWORD(lp) == HTCLIENT) { SetCursor(cursor_handle(w->cursor)); return TRUE; }
        break;
    case WM_QUERYENDSESSION: return TRUE;   // never veto a logoff / shutdown
    case WM_ENDSESSION:
        if (wp) { LWEvent ev = {}; ev.type = LW_EV_END_SESSION; lw_emit(w, ev); }
        return 0;
    case WM_CLOSE: {
        LWEvent ev = {};
        ev.type = LW_EV_CLOSE;
        if (lw_emit(w, ev) != 0) return 0;
        DestroyWindow(h);
        return 0;
    }
    case WM_DESTROY: {
        if (w->dropEnabled) { RevokeDragDrop(h); w->dropEnabled = false; }
        auto it = std::find(g_windows.begin(), g_windows.end(), w);
        if (it != g_windows.end()) g_windows.erase(it);
        auto &gw = w->g->windows;
        auto it2 = std::find(gw.begin(), gw.end(), w);
        if (it2 != gw.end()) gw.erase(it2);
        w->ready = false;
        if (g_windows.empty() && g_quitOnLastWindow) PostQuitMessage(0);
        return 0;
    }
    }
    return DefWindowProcW(h, m, wp, lp);
}

// ---------------------------------------------------------------------------------------------------
// Window API
// ---------------------------------------------------------------------------------------------------

LWWindow *lw_window_create(LWGfx *g, const char *title, float wd, float hd, LWEventCallback cb, void *user) {
    lw_init();
    if (!g) return nullptr;
    if (!g_classRegistered) {
        WNDCLASSEXW wc = {sizeof(wc)};
        wc.style = CS_DBLCLKS;
        wc.lpfnWndProc = WndProc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.hCursor = nullptr;
        wc.hbrBackground = nullptr;
        wc.lpszClassName = kClassName;
        RegisterClassExW(&wc);
        g_classRegistered = true;
    }
    LWWindow *w = new LWWindow();
    w->g = g;
    w->cb = cb;
    w->user = user;
    float scale = (float)GetDpiForSystem() / 96.0f;
    DWORD style = WS_OVERLAPPEDWINDOW;
    RECT r = {0, 0, (LONG)std::lround(wd * scale), (LONG)std::lround(hd * scale)};
    AdjustWindowRectExForDpi(&r, style, FALSE, 0, GetDpiForSystem());
    std::wstring wt = lw_widen(title);
    w->hwnd = CreateWindowExW(0, kClassName, wt.c_str(), style, CW_USEDEFAULT, CW_USEDEFAULT, r.right - r.left,
                              r.bottom - r.top, nullptr, nullptr, GetModuleHandleW(nullptr), w);
    if (!w->hwnd) { delete w; return nullptr; }
    BOOL dark = TRUE;
    DwmSetWindowAttribute(w->hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
    float actual = (float)GetDpiForWindow(w->hwnd) / 96.0f;
    if (std::fabs(actual - scale) > 0.001f) {
        RECT nr = {0, 0, (LONG)std::lround(wd * actual), (LONG)std::lround(hd * actual)};
        AdjustWindowRectExForDpi(&nr, style, FALSE, 0, GetDpiForWindow(w->hwnd));
        SetWindowPos(w->hwnd, nullptr, 0, 0, nr.right - nr.left, nr.bottom - nr.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        scale = actual;
    }
    w->scale = scale;
    // First placement: never larger than the primary monitor's work area (taskbar excluded), and centred in it.
    {
        MONITORINFO mi = {sizeof(mi)};
        HMONITOR mon = MonitorFromWindow(w->hwnd, MONITOR_DEFAULTTOPRIMARY);
        RECT wr = {};
        if (mon && GetMonitorInfoW(mon, &mi) && GetWindowRect(w->hwnd, &wr)) {
            LONG areaW = mi.rcWork.right - mi.rcWork.left, areaH = mi.rcWork.bottom - mi.rcWork.top;
            LONG ww = std::min<LONG>(wr.right - wr.left, areaW), hh = std::min<LONG>(wr.bottom - wr.top, areaH);
            LONG x = mi.rcWork.left + (areaW - ww) / 2, y = mi.rcWork.top + (areaH - hh) / 2;
            SetWindowPos(w->hwnd, nullptr, x, y, ww, hh, SWP_NOZORDER | SWP_NOACTIVATE);
        }
    }
    g->windows.push_back(w);
    g_windows.push_back(w);
    if (!lw_window_make_swapchain(w)) {
        DestroyWindow(w->hwnd);
        delete w;
        return nullptr;
    }
    w->ready = true;
    w->frameRequested = true;
    return w;
}

void lw_window_destroy(LWWindow *w) {
    if (!w) return;
    for (LWEdit *e : std::vector<LWEdit *>(w->edits)) lw_edit_destroy(e);
    if (w->ready && w->hwnd) {
        w->cb = nullptr;
        DestroyWindow(w->hwnd);
    }
    auto &gw = w->g->windows;
    auto it = std::find(gw.begin(), gw.end(), w);
    if (it != gw.end()) gw.erase(it);
    lw_window_release_swapchain(w);
    delete w;
}

void lw_window_show(LWWindow *w) {
    ShowWindow(w->hwnd, SW_SHOW);
    SetForegroundWindow(w->hwnd);
    UpdateWindow(w->hwnd);
    w->frameRequested = true;
}

void lw_window_set_title(LWWindow *w, const char *t) { SetWindowTextW(w->hwnd, lw_widen(t).c_str()); }
void lw_window_size(LWWindow *w, float *wd, float *hd) {
    if (wd) *wd = (float)w->pw / w->scale;
    if (hd) *hd = (float)w->ph / w->scale;
}
float lw_window_scale(LWWindow *w) { return w->scale; }
void *lw_window_hwnd(LWWindow *w) { return w->hwnd; }
void lw_window_close(LWWindow *w) { PostMessageW(w->hwnd, WM_CLOSE, 0, 0); }
void lw_window_focus(LWWindow *w) { SetFocus(w->hwnd); }
void lw_window_post_click(LWWindow *w, float x, float y) {
    LPARAM lp = MAKELPARAM((int)std::lround(x * w->scale), (int)std::lround(y * w->scale));
    PostMessageW(w->hwnd, WM_LBUTTONDOWN, MK_LBUTTON, lp);
    PostMessageW(w->hwnd, WM_LBUTTONUP, 0, lp);
}
void lw_window_request_frame(LWWindow *w) { w->frameRequested = true; }
void lw_window_set_cursor(LWWindow *w, int c) {
    if (w->cursor == c) return;
    w->cursor = c;
    POINT pt;
    GetCursorPos(&pt);
    ScreenToClient(w->hwnd, &pt);
    RECT rc;
    GetClientRect(w->hwnd, &rc);
    if (PtInRect(&rc, pt)) SetCursor(cursor_handle(c));
}

int lw_window_capture_screen_png(LWWindow *w, const char *path) {
    POINT origin = {0, 0};
    ClientToScreen(w->hwnd, &origin);
    int cw = w->pw, ch = w->ph;
    HDC screen = GetDC(nullptr);
    HDC mem = CreateCompatibleDC(screen);
    BITMAPINFO bi = {};
    bi.bmiHeader.biSize = sizeof(bi.bmiHeader);
    bi.bmiHeader.biWidth = cw;
    bi.bmiHeader.biHeight = -ch;
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    bi.bmiHeader.biCompression = BI_RGB;
    void *bits = nullptr;
    HBITMAP dib = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
    HGDIOBJ old = SelectObject(mem, dib);
    BOOL ok = BitBlt(mem, 0, 0, cw, ch, screen, origin.x, origin.y, SRCCOPY | CAPTUREBLT);
    int result = 0;
    if (ok && bits) {
        std::vector<uint8_t> px((size_t)cw * ch * 4);
        memcpy(px.data(), bits, px.size());
        for (size_t i = 3; i < px.size(); i += 4) px[i] = 255;
        result = lw_save_png_pixels(w->g, path, cw, ch, cw * 4, px.data()) ? 1 : 0;
    }
    SelectObject(mem, old);
    DeleteObject(dib);
    DeleteDC(mem);
    ReleaseDC(nullptr, screen);
    return result;
}

int lw_window_begin_frame(LWWindow *w) {
    LWGfx *g = w->g;
    if (g->recoverFailed && !g->inDraw) {
        ULONGLONG now = GetTickCount64();
        if (now - g->lastRecoverTry < 1000) return 0;
        g->lastRecoverTry = now;
        if (!lw_gfx_recover(g)) return 0;
    }
    if (!w->ready || IsIconic(w->hwnd) || !w->sc || g->inDraw) return 0;
    if (w->pendingResize && !resize_swapchain(w)) return 0;
    if (!w->back && !make_back_bitmap(w)) return 0;
    g->dc->SetTarget(w->back.Get());
    g->dc->SetDpi(96.0f * w->scale, 96.0f * w->scale);
    g->dc->BeginDraw();
    g->inDraw = true;
    return 1;
}

int lw_window_end_frame(LWWindow *w) {
    LWGfx *g = w->g;
    if (!g->inDraw) return 0;
    while (!g->clips.empty()) lw_pop_clip(g);
    if (lw_prof_enabled()) { static bool said = false; if (!said) { said = true; fprintf(stderr, "frame-profile: window %dx%d px, scale %.2f\n", w->pw, w->ph, w->scale); } }
    HRESULT hr;
    { LWProfScope ps("gpu.EndDraw"); hr = g->dc->EndDraw(); }
    g->dc->SetTarget(nullptr);
    g->inDraw = false;
    if (hr == D2DERR_RECREATE_TARGET) { lw_gfx_recover(g); return 0; }
    if (FAILED(hr)) return 0;
    double presentQpc = frame_stats_enabled() ? qpc_ms_now() : 0;
    { LWProfScope ps("gpu.Present"); hr = w->sc->Present(present_sync_interval(), 0); }
    if (presentQpc > 0 && SUCCEEDED(hr)) frame_stats_record(w, presentQpc);
    if (hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET) { lw_gfx_recover(g); return 0; }
    return SUCCEEDED(hr) ? 1 : 0;
}

// ---------------------------------------------------------------------------------------------------
// Run loop
// ---------------------------------------------------------------------------------------------------

void lw_attach_parent_console(void) {
    static bool done = false;
    if (done) return;
    done = true;
    auto missing = [](HANDLE h) { return h == nullptr || h == INVALID_HANDLE_VALUE; };
    bool needOut = missing(GetStdHandle(STD_OUTPUT_HANDLE)), needErr = missing(GetStdHandle(STD_ERROR_HANDLE));
    if (!needOut && !needErr) return;            // redirected to a file or pipe: the CRT already uses it
    if (!AttachConsole(ATTACH_PARENT_PROCESS)) return;   // started from Explorer: no console, nothing to print to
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

void lw_loop_quit(void) {
    g_quit = true;
    PostQuitMessage(0);
}

static bool loop_iteration(const LWLoopHooks *hooks, DWORD timeoutMs) {
    if (hooks) { g_hooks = *hooks; g_haveHooks = true; }
    {
        LWProfScope ps("loop.messages");
        MSG msg;
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) { g_quit = true; return false; }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    if (hooks && hooks->drain_main_queue) { LWProfScope ps("loop.drain-1"); hooks->drain_main_queue(hooks->user); }
    if (g_quit) return false;

    // Deliver frames for windows whose swap chain is ready for another frame.
    double phaseDelay = -1;
    for (LWWindow *w : std::vector<LWWindow *>(g_windows)) {
        if (!w->frameRequested || !w->ready) continue;
        if (w->frameReady || !w->waitable || WaitForSingleObject(w->waitable, 0) == WAIT_OBJECT_0) {
            double d = w->waitable ? frame_phase_delay_ms(w) : 0;
            if (d > 0.3) {
                w->frameReady = true;   // the waitable is consumed; remember that and start the frame at its phase
                phaseDelay = phaseDelay < 0 ? d : std::min(phaseDelay, d);
            } else {
                LWProfScope ps("frame (total)");
                if (lw_prof_enabled()) lw_prof_note_cpu();
                emit_frame_now(w);
            }
        }
    }
    // No second drain here: whatever a frame (or a message) queued on the main queue signals main_queue_handle, which is the
    // first handle of the wait below, so the wait returns at once and the next iteration drains it. RunLoop.main timers
    // made due or created by the frame are covered by next_wake_ms.

    HANDLE handles[16];
    LWWindow *owners[16];
    DWORD n = 0;
    if (hooks && hooks->main_queue_handle) { handles[n] = (HANDLE)hooks->main_queue_handle; owners[n] = nullptr; n++; }
    bool framePending = false;
    for (LWWindow *w : g_windows) {
        if (w->frameRequested && w->waitable && !w->frameReady && n < 16) {
            // One wake per frame: the frame is released at its phase, so sleep on the high-resolution timer until then and
            // look at the frame-latency waitable (without waiting) when it fires. Waking on the waitable first (right after the
            // previous vblank) and then again on the timer cost a second wake-up, with its context switch and cold caches, every
            // frame. If the waitable is still not signalled at the phase, the next iteration falls back to waiting for it.
            double d = frame_phase_enabled() ? frame_phase_delay_ms(w) : 0;
            if (d > 0.3 && n < 15) {
                phaseDelay = phaseDelay < 0 ? d : std::min(phaseDelay, d);
                framePending = true;
                continue;
            }
            handles[n] = w->waitable;
            owners[n] = w;
            n++;
            framePending = true;
        }
    }
    DWORD wait = framePending ? std::min<DWORD>(timeoutMs, 50) : timeoutMs;
    if (hooks && hooks->next_wake_ms) {
        int next = hooks->next_wake_ms(hooks->user);
        if (next >= 0) wait = std::min<DWORD>(wait, (DWORD)std::max(1, next));
    }
    DWORD phaseIdx = 0xFFFFFFFF;
    if (phaseDelay > 0 && n < 16) {
        static HANDLE timer = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
        if (timer) {
            LARGE_INTEGER due;
            due.QuadPart = -(LONGLONG)(phaseDelay * 10000.0);
            if (SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE)) {
                phaseIdx = n;
                handles[n] = timer;
                owners[n] = nullptr;
                n++;
            }
        }
        wait = std::min<DWORD>(wait, (DWORD)phaseDelay + 2);   // fallback if the high-resolution timer is unavailable
    }
    DWORD r;
    {
        LWProfScope ps("loop.wait");
        lw_prof_set_wait(1);
        r = MsgWaitForMultipleObjectsEx(n, n ? handles : nullptr, wait, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
        lw_prof_set_wait(0);
    }
    if (lw_prof_enabled()) {
        const char *why = r == WAIT_TIMEOUT ? "wake: timeout" : r == WAIT_OBJECT_0 + n ? "wake: message"
                          : (r == WAIT_OBJECT_0 + phaseIdx && phaseIdx != 0xFFFFFFFF) ? "wake: phase timer"
                          : (r < WAIT_OBJECT_0 + n && owners[r - WAIT_OBJECT_0]) ? "wake: waitable"
                          : (r == WAIT_OBJECT_0 && hooks && hooks->main_queue_handle) ? "wake: main queue" : "wake: other";
        lw_prof_add(why, 0, 0);
    }
    if (phaseIdx != 0xFFFFFFFF && r == WAIT_OBJECT_0 + phaseIdx) { /* phase reached: the next iteration emits the held frames */ }
    else if (r < WAIT_OBJECT_0 + n && owners[r - WAIT_OBJECT_0]) owners[r - WAIT_OBJECT_0]->frameReady = true;
    else if (r == WAIT_TIMEOUT && framePending) {
        for (LWWindow *w : g_windows) if (w->frameRequested) w->frameReady = true; // never stall on a stuck waitable
    }
    return !g_quit;
}

void lw_loop_run(const LWLoopHooks *hooks) {
    g_quit = false;
    g_quitOnLastWindow = true;
    while (loop_iteration(hooks, INFINITE)) {}
    g_quitOnLastWindow = false;
}

int lw_loop_pump(const LWLoopHooks *hooks, int timeout_ms) {
    return loop_iteration(hooks, (DWORD)std::max(0, timeout_ms)) ? 1 : 0;
}

// ---------------------------------------------------------------------------------------------------
// EDIT control
// ---------------------------------------------------------------------------------------------------

static LRESULT CALLBACK EditProc(HWND h, UINT m, WPARAM wp, LPARAM lp) {
    LWEdit *e = (LWEdit *)GetWindowLongPtrW(h, GWLP_USERDATA);
    if (!e) return DefWindowProcW(h, m, wp, lp);
    auto notify = [&](int type) {
        LWEvent ev = {};
        ev.type = type;
        ev.edit = e;
        ev.modifiers = current_modifiers();
        lw_emit(e->win, ev);
    };
    switch (m) {
    case WM_SYSKEYDOWN:
        // The popup owns the keyboard while a field is edited: Alt+F4 must still close the application window (the
        // system would close this popup instead), and a bare Alt must not open the window menu loop.
        if (wp == VK_F4) { PostMessageW(e->win->hwnd, WM_CLOSE, 0, 0); return 0; }
        break;
    case WM_KEYDOWN:
        // A single-line EDIT has no Ctrl+A of its own.
        if ((wp == 'A') && (GetKeyState(VK_CONTROL) & 0x8000) && !(GetKeyState(VK_MENU) & 0x8000)) {
            SendMessageW(h, EM_SETSEL, 0, -1);
            return 0;
        }
        if (wp == VK_RETURN) { notify(LW_EV_EDIT_COMMIT); return 0; }
        if (wp == VK_ESCAPE) { notify(LW_EV_EDIT_CANCEL); return 0; }
        if (wp == VK_TAB) { notify(LW_EV_EDIT_TAB); return 0; }
        break;
    case WM_CHAR:
        if (wp == VK_RETURN || wp == VK_ESCAPE || wp == VK_TAB || wp == 0x01) return 0; // no beep (0x01: Ctrl+A)
        break;
    case WM_KILLFOCUS: e->focusMovingToHost = ((HWND)wp == e->host || (HWND)wp == h); break;
    case WM_GETDLGCODE: return DLGC_WANTALLKEYS | DLGC_WANTCHARS;
    case WM_NCDESTROY: SetWindowLongPtrW(h, GWLP_USERDATA, 0); break;
    }
    return CallWindowProcW(e->orig, h, m, wp, lp);
}

static void rebuild_edit_font(LWEdit *e) {
    if (e->font) DeleteObject(e->font);
    int px = -(int)std::lround(e->sizeDip * e->win->scale);
    e->font = CreateFontW(px, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                          CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE, e->family.c_str());
    SendMessageW(e->hwnd, WM_SETFONT, (WPARAM)e->font, TRUE);
    SendMessageW(e->hwnd, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, 0);
}

// The EDIT lives in a small owned popup window rather than as a child of the main window: GDI-drawn child
// windows of a DirectComposition-presented window end up hidden beneath (or with zero alpha under) the
// composition visual, whereas a separate top-level window is composed by DWM above it. The popup is owned by
// the main window (so it stays above it, hides with it, and the owner's caption stays active) and is kept
// aligned to the field's rectangle on every move/resize/DPI change.
static void layout_edit(LWEdit *e) {
    float s = e->win->scale;
    HDC dc = GetDC(e->hwnd);
    HGDIOBJ old = SelectObject(dc, e->font);
    TEXTMETRICW tm = {};
    GetTextMetricsW(dc, &tm);
    SelectObject(dc, old);
    ReleaseDC(e->hwnd, dc);
    int th = tm.tmHeight > 0 ? tm.tmHeight : (int)std::lround(e->sizeDip * s * 1.3f);
    int boxH = (int)std::lround(e->h * s);
    int h = std::min(th, boxH);
    POINT origin = {0, 0};
    ClientToScreen(e->win->hwnd, &origin);
    int x = origin.x + (int)std::lround(e->x * s);
    int y = origin.y + (int)std::lround(e->y * s) + std::max(0, (boxH - th) / 2);
    int w = (int)std::lround(e->w * s);
    SetWindowPos(e->host, HWND_TOP, x, y, w, h, SWP_NOACTIVATE | (e->visible ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
    MoveWindow(e->hwnd, 0, 0, w, h, TRUE);
}

static LRESULT CALLBACK EditHostProc(HWND h, UINT m, WPARAM wp, LPARAM lp) {
    LWEdit *e = (LWEdit *)GetWindowLongPtrW(h, GWLP_USERDATA);
    if (e) {
        switch (m) {
        case WM_COMMAND: {
            if ((HWND)lp != e->hwnd) break;
            LWEvent ev = {};
            ev.edit = e;
            switch (HIWORD(wp)) {
            case EN_CHANGE: ev.type = LW_EV_EDIT_CHANGED; break;
            case EN_SETFOCUS: ev.type = LW_EV_EDIT_FOCUS; break;
            case EN_KILLFOCUS:
                // Focus bouncing between the EDIT and its popup host during activation is not a real blur.
                if (e->focusMovingToHost) { e->focusMovingToHost = false; return 0; }
                ev.type = LW_EV_EDIT_BLUR;
                break;
            default: return 0;
            }
            lw_emit(e->win, ev);
            return 0;
        }
        case WM_CTLCOLOREDIT:
        case WM_CTLCOLORSTATIC: {
            HDC dc = (HDC)wp;
            SetTextColor(dc, e->fg);
            SetBkColor(dc, e->bg);
            if (!e->bgBrush) e->bgBrush = CreateSolidBrush(e->bg);
            return (LRESULT)e->bgBrush;
        }
        case WM_SETFOCUS: SetFocus(e->hwnd); return 0;
        case WM_ERASEBKGND: return 1;
        // Closing the popup is the application window's business (Alt+F4, the taskbar): forward it.
        case WM_CLOSE: PostMessageW(e->win->hwnd, WM_CLOSE, 0, 0); return 0;
        case WM_SYSCOMMAND:
            if ((wp & 0xFFF0) == SC_KEYMENU) return 0;
            break;
        }
    }
    return DefWindowProcW(h, m, wp, lp);
}

LWEdit *lw_edit_create(LWWindow *w) {
    static bool hostRegistered = false;
    if (!hostRegistered) {
        WNDCLASSEXW wc = {sizeof(wc)};
        wc.lpfnWndProc = EditHostProc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.lpszClassName = L"LyraWinUIEditHost";
        wc.hCursor = LoadCursorW(nullptr, IDC_IBEAM);
        RegisterClassExW(&wc);
        hostRegistered = true;
    }
    LWEdit *e = new LWEdit();
    e->win = w;
    e->visible = false;
    e->host = CreateWindowExW(WS_EX_TOOLWINDOW, L"LyraWinUIEditHost", L"", WS_POPUP, 0, 0, 100, 24, w->hwnd, nullptr,
                              GetModuleHandleW(nullptr), nullptr);
    if (!e->host) { delete e; return nullptr; }
    e->hwnd = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL | ES_LEFT, 0, 0, 100, 24, e->host,
                              nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!e->hwnd) { DestroyWindow(e->host); delete e; return nullptr; }
    SetWindowLongPtrW(e->host, GWLP_USERDATA, (LONG_PTR)e);
    SetWindowLongPtrW(e->hwnd, GWLP_USERDATA, (LONG_PTR)e);
    e->orig = (WNDPROC)SetWindowLongPtrW(e->hwnd, GWLP_WNDPROC, (LONG_PTR)EditProc);
    w->edits.push_back(e);
    rebuild_edit_font(e);
    layout_edit(e);
    return e;
}

void lw_edit_destroy(LWEdit *e) {
    if (!e) return;
    auto &v = e->win->edits;
    auto it = std::find(v.begin(), v.end(), e);
    if (it != v.end()) v.erase(it);
    SetWindowLongPtrW(e->host, GWLP_USERDATA, 0);
    if (e->host) DestroyWindow(e->host);
    if (e->font) DeleteObject(e->font);
    if (e->bgBrush) DeleteObject(e->bgBrush);
    delete e;
}

void lw_edit_set_frame(LWEdit *e, float x, float y, float w, float h) {
    e->x = x; e->y = y; e->w = w; e->h = h;
    layout_edit(e);
}

void lw_edit_set_font(LWEdit *e, const char *family, float size) {
    e->family = lw_widen(family);
    e->sizeDip = size;
    rebuild_edit_font(e);
    layout_edit(e);
}

static COLORREF rgb_to_ref(uint32_t c) { return RGB((c >> 16) & 255, (c >> 8) & 255, c & 255); }

void lw_edit_set_colors(LWEdit *e, uint32_t fg, uint32_t bg) {
    e->fg = rgb_to_ref(fg);
    e->bg = rgb_to_ref(bg);
    if (e->bgBrush) { DeleteObject(e->bgBrush); e->bgBrush = nullptr; }
    InvalidateRect(e->hwnd, nullptr, TRUE);
}

void lw_edit_set_text(LWEdit *e, const char *utf8) { SetWindowTextW(e->hwnd, lw_widen(utf8).c_str()); }

char *lw_edit_get_text(LWEdit *e) {
    int n = GetWindowTextLengthW(e->hwnd);
    std::wstring w((size_t)n + 1, L'\0');
    GetWindowTextW(e->hwnd, &w[0], n + 1);
    std::string s = lw_narrow(w.c_str(), n);
    char *out = (char *)malloc(s.size() + 1);
    memcpy(out, s.c_str(), s.size() + 1);
    return out;
}

void lw_edit_set_visible(LWEdit *e, int v) {
    e->visible = v != 0;
    ShowWindow(e->host, v ? SW_SHOWNA : SW_HIDE);
}
void lw_edit_focus(LWEdit *e) { SetFocus(e->hwnd); }
void lw_edit_select_all(LWEdit *e) { SendMessageW(e->hwnd, EM_SETSEL, 0, -1); }
void lw_edit_set_password(LWEdit *e, int on) { SendMessageW(e->hwnd, EM_SETPASSWORDCHAR, on ? 0x2022 : 0, 0); }

// ---------------------------------------------------------------------------------------------------
// Clipboard
// ---------------------------------------------------------------------------------------------------

void lw_free(void *p) { free(p); }

char *lw_clipboard_get_text(void) {
    if (!OpenClipboard(nullptr)) return nullptr;
    char *out = nullptr;
    HANDLE h = GetClipboardData(CF_UNICODETEXT);
    if (h) {
        const wchar_t *p = (const wchar_t *)GlobalLock(h);
        if (p) {
            std::string s = lw_narrow(p);
            out = (char *)malloc(s.size() + 1);
            memcpy(out, s.c_str(), s.size() + 1);
            GlobalUnlock(h);
        }
    }
    CloseClipboard();
    return out;
}

int lw_clipboard_set_text(const char *utf8) {
    std::wstring w = lw_widen(utf8);
    if (!OpenClipboard(nullptr)) return 0;
    EmptyClipboard();
    HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, (w.size() + 1) * sizeof(wchar_t));
    int ok = 0;
    if (mem) {
        memcpy(GlobalLock(mem), w.c_str(), (w.size() + 1) * sizeof(wchar_t));
        GlobalUnlock(mem);
        if (SetClipboardData(CF_UNICODETEXT, mem)) ok = 1; else GlobalFree(mem);
    }
    CloseClipboard();
    return ok;
}

// ---------------------------------------------------------------------------------------------------
// File / folder picker
// ---------------------------------------------------------------------------------------------------

char *lw_dialog_open(void *owner_hwnd, int folders, int multiple, const char *title_utf8) {
    ComPtr<IFileOpenDialog> dlg;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(dlg.GetAddressOf())))) return nullptr;
    DWORD opts = 0;
    dlg->GetOptions(&opts);
    opts |= FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST;
    if (folders) opts |= FOS_PICKFOLDERS; else opts |= FOS_FILEMUSTEXIST;
    if (multiple) opts |= FOS_ALLOWMULTISELECT;
    dlg->SetOptions(opts);
    if (title_utf8 && *title_utf8) dlg->SetTitle(lw_widen(title_utf8).c_str());
    if (!folders) {
        static const COMDLG_FILTERSPEC specs[] = {
            {L"Audio files", L"*.mp3;*.m4a;*.aac;*.wav;*.flac;*.aif;*.aiff;*.ogg;*.opus;*.wma"},
            {L"All files", L"*.*"}};
        dlg->SetFileTypes(2, specs);
    }
    // IFileOpenDialog::Show runs its own modal loop on this thread; a thread timer keeps the main queue and
    // RunLoop.main (autopilot ticks, deck polling) serviced meanwhile.
    UINT_PTR pump = SetTimer(nullptr, 0, 16, [](HWND, UINT, UINT_PTR, DWORD) { service_main(); });
    HRESULT shown = dlg->Show((HWND)owner_hwnd);
    if (pump) KillTimer(nullptr, pump);
    if (FAILED(shown)) return nullptr;
    ComPtr<IShellItemArray> items;
    if (FAILED(dlg->GetResults(items.GetAddressOf()))) return nullptr;
    DWORD n = 0;
    items->GetCount(&n);
    std::string out;
    for (DWORD i = 0; i < n; i++) {
        ComPtr<IShellItem> it;
        if (FAILED(items->GetItemAt(i, it.GetAddressOf()))) continue;
        PWSTR path = nullptr;
        if (SUCCEEDED(it->GetDisplayName(SIGDN_FILESYSPATH, &path)) && path) {
            int len = WideCharToMultiByte(CP_UTF8, 0, path, -1, nullptr, 0, nullptr, nullptr);
            if (len > 1) {
                std::string u((size_t)len - 1, '\0');
                WideCharToMultiByte(CP_UTF8, 0, path, -1, u.data(), len, nullptr, nullptr);
                out += u;
                out += "\n";
            }
            CoTaskMemFree(path);
        }
    }
    if (out.empty()) return nullptr;
    char *r = (char *)malloc(out.size() + 1);
    memcpy(r, out.c_str(), out.size() + 1);
    return r;
}
