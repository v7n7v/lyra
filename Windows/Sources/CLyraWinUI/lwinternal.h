// Internal header for CLyraWinUI (C++). Not part of the public interface.
#pragma once
#ifndef UNICODE
#define UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <windowsx.h>
#include <ole2.h>
#include <d3d11.h>
#include <dxgi1_3.h>
#include <d2d1_1.h>
#include <dwrite_1.h>
#include <dcomp.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <algorithm>
#include <cmath>
#include <set>
#include <string>
#include <vector>
#include "lwui.h"

using Microsoft::WRL::ComPtr;

struct LWGradient {
    std::vector<D2D1_GRADIENT_STOP> stops;
    ComPtr<ID2D1GradientStopCollection> coll;
    uint64_t epoch = 0;
    LWGfx *owner = nullptr;
};

struct LWClipEntry {
    bool layer = false;
    ComPtr<ID2D1Geometry> geometry;
};

struct LWGfx {
    ComPtr<ID3D11Device> d3d;
    ComPtr<ID3D11DeviceContext> d3dContext;
    ComPtr<IDXGIDevice1> dxgiDevice;
    ComPtr<ID2D1Factory1> d2dFactory;
    ComPtr<ID2D1Device> d2dDevice;
    ComPtr<ID2D1DeviceContext> dc;
    ComPtr<IDWriteFactory> dwrite;
    ComPtr<IDCompositionDevice> dcomp;
    ComPtr<IWICImagingFactory> wic;
    ComPtr<ID2D1SolidColorBrush> solid;
    ComPtr<ID2D1LinearGradientBrush> linBrush;
    ComPtr<ID2D1RadialGradientBrush> radBrush;
    ID2D1GradientStopCollection *linColl = nullptr;   // identity of the collection linBrush was built with
    ID2D1GradientStopCollection *radColl = nullptr;
    ID2D1Brush *brush = nullptr;                       // current brush (borrowed)
    std::vector<LWClipEntry> clips;
    struct RRectGeo { float k[6]; ComPtr<ID2D1RoundedRectangleGeometry> geo; };
    std::vector<RRectGeo> rrectGeos;                   // rounded-rect clip geometries by rectangle, reused across frames
    size_t rrectNext = 0;
    ComPtr<ID2D1BitmapBrush1> backdropBrush;           // the window snapshot as a brush (corner patches), keyed by its bitmap
    ID2D1Bitmap1 *backdropSrc = nullptr;
    struct CornerGeo { float k[3]; ComPtr<ID2D1PathGeometry> geo; };
    std::vector<CornerGeo> cornerGeos;                 // corner spandrel geometries by rectangle size and radius
    size_t cornerNext = 0;
    bool forceWarp = false;
    bool warp = false;
    bool inDraw = false;
    bool lost = false;                                  // EndDraw reported RECREATE_TARGET
    bool recoverFailed = false;                         // the devices could not be re-created (retried, at most once a second)
    unsigned long long lastRecoverTry = 0;              // GetTickCount64 of the last attempt after a failure
    uint64_t epoch = 1;
    std::set<struct LWBitmap *> bitmaps;
    std::set<LWGradient *> gradients;
    std::vector<struct LWWindow *> windows;
};

struct LWBitmap {
    LWGfx *g = nullptr;
    ComPtr<ID2D1Bitmap1> bmp;
    int pw = 0, ph = 0;
    float scale = 1;
    uint64_t epoch = 0;
    bool drawing = false;
};

struct LWPath {
    ComPtr<ID2D1PathGeometry> geo;
};

struct LWText {
    ComPtr<IDWriteTextLayout> layout;
    float w = 0, h = 0, baseline = 0;
};

struct LWEdit {
    struct LWWindow *win = nullptr;
    HWND host = nullptr;   // owned popup window that hosts the EDIT above the composition surface
    HWND hwnd = nullptr;   // the EDIT itself (child of host)
    WNDPROC orig = nullptr;
    HFONT font = nullptr;
    HBRUSH bgBrush = nullptr;
    COLORREF fg = RGB(230, 230, 230), bg = RGB(30, 32, 38);
    std::wstring family = L"Segoe UI";
    float sizeDip = 13;
    float x = 0, y = 0, w = 100, h = 24;
    bool visible = true;
    bool focusMovingToHost = false;
};

struct LWWindow {
    LWGfx *g = nullptr;
    HWND hwnd = nullptr;
    LWEventCallback cb = nullptr;
    void *user = nullptr;
    float scale = 1;
    int pw = 0, ph = 0;               // client size in pixels
    bool ready = false;
    bool inSizeMove = false;
    bool inMenuLoop = false;
    bool frameRequested = false;
    bool frameReady = false;
    double drawMs = 4.0;              // smoothed draw+present duration, for frame phasing
    double lastTargetMs = 0, pendingTargetMs = 0;   // QPC ms of the vblank the last / the pending frame is aimed at
    struct LWFrameStats *fstats = nullptr;   // LYRA_FRAME_STATS=1 diagnostics
    bool pendingResize = false;
    bool mouseTracked = false;
    int buttonsDown = 0;
    int cursor = LW_CURSOR_ARROW;
    ComPtr<IDXGISwapChain2> sc;
    HANDLE waitable = nullptr;
    ComPtr<IDCompositionTarget> target;
    ComPtr<IDCompositionVisual> visual;
    ComPtr<ID2D1Bitmap1> back;
    std::vector<LWEdit *> edits;
    wchar_t highSurrogate = 0;
    float minW = 0, minH = 0;         // minimum client size in DIPs
    bool dropEnabled = false;
    bool fullscreen = false;
    WINDOWPLACEMENT savedPlacement = {};
};

// shared helpers
std::wstring lw_widen(const char *utf8);
std::string lw_narrow(const wchar_t *w, int len = -1);
bool lw_gfx_recover(LWGfx *g);
bool lw_window_make_swapchain(LWWindow *w);
void lw_window_release_swapchain(LWWindow *w);
bool lw_save_png_pixels(LWGfx *g, const char *path_utf8, int w, int h, int stride, const uint8_t *bgra);
int lw_emit(LWWindow *w, LWEvent &ev);

// Scoped LYRA_FRAME_PROFILE section (no-ops unless the variable is set).
struct LWProfScope {
    const char *name;
    double w0 = 0, c0 = 0;
    bool on;
    explicit LWProfScope(const char *n) : name(n), on(lw_prof_enabled() != 0) { if (on) { w0 = lw_time_seconds(); c0 = lw_thread_cpu_seconds(); } }
    ~LWProfScope() { if (on) lw_prof_add(name, lw_time_seconds() - w0, lw_thread_cpu_seconds() - c0); }
};
