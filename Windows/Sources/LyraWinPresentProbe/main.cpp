// LyraWinPresentProbe: minimal "clear and present" window used to bisect Desktop Window Manager (dwm.exe) cost.
// Build: cl /nologo /O2 /EHsc main.cpp user32.lib d3d11.lib dxgi.lib dcomp.lib
// Usage: LyraWinPresentProbe [--mode dcomp|hwnd] [--w N --h N] [--sync 0|1|2] [--commit] [--dirty] [--opaque]
//        [--buffers N] [--discard] [--tearing] [--noWaitable] [--latency N] [--adapter N] [--popup] [--seconds N]
//        [--static] [--hdr-off]
#include <windows.h>
#include <d3d11.h>
#include <dxgi1_6.h>
#include <dcomp.h>
#include <wrl.h>
#include <stdio.h>
#include <math.h>
#include <dwmapi.h>
#include <timeapi.h>
#include <stdlib.h>
#include <string.h>
using Microsoft::WRL::ComPtr;

static bool has(int c, char **v, const char *k) { for (int i = 1; i < c; i++) if (!strcmp(v[i], k)) return true; return false; }
static int num(int c, char **v, const char *k, int d) { for (int i = 1; i + 1 < c; i++) if (!strcmp(v[i], k)) return atoi(v[i + 1]); return d; }
static const char *str(int c, char **v, const char *k, const char *d) { for (int i = 1; i + 1 < c; i++) if (!strcmp(v[i], k)) return v[i + 1]; return d; }

static LRESULT CALLBACK Proc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == WM_DESTROY) { PostQuitMessage(0); return 0; }
    if (m == WM_ERASEBKGND) return 1;
    return DefWindowProcW(h, m, w, l);
}

int main(int argc, char **argv) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const char *mode = str(argc, argv, "--mode", "dcomp");
    int W = num(argc, argv, "--w", 1280), H = num(argc, argv, "--h", 800);
    int sync = num(argc, argv, "--sync", 1), seconds = num(argc, argv, "--seconds", 12);
    int buffers = num(argc, argv, "--buffers", 2), adapterIdx = num(argc, argv, "--adapter", 0);
    int latency = num(argc, argv, "--latency", 1);
    bool commit = has(argc, argv, "--commit"), dirty = has(argc, argv, "--dirty"), opaque = has(argc, argv, "--opaque");
    bool discard = has(argc, argv, "--discard"), tearing = has(argc, argv, "--tearing"), noWait = has(argc, argv, "--noWaitable");
    bool popup = has(argc, argv, "--popup"), isStatic = has(argc, argv, "--static");
    bool dcompMode = !strcmp(mode, "dcomp") || !strcmp(mode, "surface");
    bool surfMode = !strcmp(mode, "surface");
    int fps = num(argc, argv, "--fps", 0);
    timeBeginPeriod(1);
    const char *pace = str(argc, argv, "--pace", "waitable");

    WNDCLASSW wc = {}; wc.lpfnWndProc = Proc; wc.hInstance = GetModuleHandleW(nullptr); wc.lpszClassName = L"Probe";
    wc.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512)); RegisterClassW(&wc);
    RECT r = {0, 0, W, H}; AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
    HWND hwnd = CreateWindowExW(0, L"Probe", L"LyraWinPresentProbe", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 100, 100, r.right - r.left, r.bottom - r.top, nullptr, nullptr, wc.hInstance, nullptr);
    if (popup) {
        HWND e = CreateWindowExW(WS_EX_TOOLWINDOW, L"EDIT", L"popup", WS_POPUP | WS_VISIBLE | WS_BORDER, 140, 140, 200, 24, hwnd, nullptr, wc.hInstance, nullptr);
        (void)e;
    }

    ComPtr<IDXGIFactory6> f6; CreateDXGIFactory1(IID_PPV_ARGS(&f6));
    ComPtr<IDXGIAdapter1> ad; f6->EnumAdapters1(adapterIdx, &ad);
    DXGI_ADAPTER_DESC1 ad1; ad->GetDesc1(&ad1);
    ComPtr<ID3D11Device> dev; ComPtr<ID3D11DeviceContext> ctx;
    HRESULT hr = D3D11CreateDevice(ad.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, &dev, nullptr, &ctx);
    if (FAILED(hr)) { printf("device fail %lx\n", hr); return 1; }
    ComPtr<IDXGIDevice1> dxd; dev.As(&dxd); dxd->SetMaximumFrameLatency(latency);
    ComPtr<IDXGIFactory2> fac; ad->GetParent(IID_PPV_ARGS(&fac));

    DXGI_SWAP_CHAIN_DESC1 d = {};
    d.Width = W; d.Height = H; d.Format = DXGI_FORMAT_B8G8R8A8_UNORM; d.SampleDesc.Count = 1;
    d.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT; d.BufferCount = buffers;
    d.Scaling = dcompMode ? DXGI_SCALING_STRETCH : DXGI_SCALING_NONE;
    d.SwapEffect = discard ? DXGI_SWAP_EFFECT_FLIP_DISCARD : DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    d.AlphaMode = opaque ? DXGI_ALPHA_MODE_IGNORE : DXGI_ALPHA_MODE_PREMULTIPLIED;
    if (!dcompMode) d.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
    d.Flags = (noWait ? 0 : DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT) | (tearing ? DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING : 0);
    ComPtr<IDXGISwapChain1> sc; ComPtr<IDCompositionSurface> csurf;
    ComPtr<IDCompositionDevice> dc; ComPtr<IDCompositionTarget> tgt; ComPtr<IDCompositionVisual> vis;
    if (surfMode) {
        DCompositionCreateDevice(dxd.Get(), IID_PPV_ARGS(&dc));
        dc->CreateSurface(W, H, DXGI_FORMAT_B8G8R8A8_UNORM, opaque ? DXGI_ALPHA_MODE_IGNORE : DXGI_ALPHA_MODE_PREMULTIPLIED, &csurf);
        dc->CreateTargetForHwnd(hwnd, TRUE, &tgt); dc->CreateVisual(&vis); vis->SetContent(csurf.Get()); tgt->SetRoot(vis.Get()); dc->Commit();
    } else if (dcompMode) {
        hr = fac->CreateSwapChainForComposition(dev.Get(), &d, nullptr, &sc);
        if (FAILED(hr)) { printf("sc fail %lx\n", hr); return 1; }
        DCompositionCreateDevice(dxd.Get(), IID_PPV_ARGS(&dc));
        dc->CreateTargetForHwnd(hwnd, TRUE, &tgt); dc->CreateVisual(&vis); vis->SetContent(sc.Get()); tgt->SetRoot(vis.Get()); dc->Commit();
    } else {
        hr = fac->CreateSwapChainForHwnd(dev.Get(), hwnd, &d, nullptr, nullptr, &sc);
        if (FAILED(hr)) { printf("sc fail %lx\n", hr); return 1; }
    }
    ComPtr<IDXGISwapChain2> sc2; if (sc) sc.As(&sc2);
    HANDLE waitable = nullptr;
    if (sc2 && !noWait) { sc2->SetMaximumFrameLatency(latency); waitable = sc2->GetFrameLatencyWaitableObject(); }

    printf("probe adapter=%ls mode=%s %dx%d sync=%d buffers=%d %s alpha=%s commit=%d dirty=%d tearing=%d waitable=%d popup=%d static=%d\n",
           ad1.Description, mode, W, H, sync, buffers, discard ? "DISCARD" : "SEQUENTIAL", opaque ? "ignore" : "premul", commit, dirty, tearing, !noWait, popup, isStatic);
    fflush(stdout);

    LARGE_INTEGER fq, t0, now; QueryPerformanceFrequency(&fq); QueryPerformanceCounter(&t0);
    long frames = 0; bool quit = false; float phase = 0;
    while (!quit) {
        MSG m;
        while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) { if (m.message == WM_QUIT) quit = true; TranslateMessage(&m); DispatchMessageW(&m); }
        QueryPerformanceCounter(&now);
        double el = (double)(now.QuadPart - t0.QuadPart) / fq.QuadPart;
        if (el > seconds) break;
        if (fps > 0) { static double next = 0; if (el < next) { Sleep(1); continue; } next = el + 1.0 / fps; }
        if (surfMode) { QueryPerformanceCounter(&now); /* pace by DwmFlush-like sleep */ }
        if (!strcmp(pace, "dwmflush")) DwmFlush();
        else if (!strcmp(pace, "compclock")) DCompositionWaitForCompositorClock(0, nullptr, 100);
        else if (!strcmp(pace, "vblank")) { static ComPtr<IDXGIOutput> out; if (!out) ad->EnumOutputs(0, &out); out->WaitForVBlank(); }
        else if (waitable) { if (WaitForSingleObjectEx(waitable, 100, TRUE) != WAIT_OBJECT_0) continue; }
        if (surfMode) {
            POINT off; ComPtr<ID3D11Texture2D> tex;
            if (FAILED(csurf->BeginDraw(nullptr, IID_PPV_ARGS(&tex), &off))) { printf("BeginDraw fail\n"); break; }
            ComPtr<ID3D11RenderTargetView> rtv2; dev->CreateRenderTargetView(tex.Get(), nullptr, &rtv2);
            phase += 0.02f; float v2 = isStatic ? 0.2f : 0.5f + 0.5f * sinf(phase); float col2[4] = {0.1f*v2,0.15f*v2,0.2f+0.3f*v2,1};
            D3D11_VIEWPORT vp = {(float)off.x,(float)off.y,64,64,0,1}; (void)vp;
            ctx->ClearRenderTargetView(rtv2.Get(), col2); csurf->EndDraw(); dc->Commit(); frames++; DwmFlush(); continue;
        }
        { int ph = num(argc, argv, "--phase", 0); if (ph > 0) Sleep(ph); }
        ComPtr<ID3D11Texture2D> bb; sc->GetBuffer(0, IID_PPV_ARGS(&bb));
        ComPtr<ID3D11RenderTargetView> rtv; dev->CreateRenderTargetView(bb.Get(), nullptr, &rtv);
        phase += 0.02f; float v = isStatic ? 0.2f : 0.5f + 0.5f * sinf(phase);
        float col[4] = {0.1f * v, 0.15f * v, 0.2f + 0.3f * v, 1};
        ctx->ClearRenderTargetView(rtv.Get(), col);
        UINT flags = (tearing && sync == 0) ? DXGI_PRESENT_ALLOW_TEARING : 0;
        if (dirty) {
            RECT dr = {0, 0, 64, 64}; DXGI_PRESENT_PARAMETERS pp = {1, &dr, nullptr, nullptr};
            hr = sc->Present1(sync, flags, &pp);
        } else hr = sc->Present(sync, flags);
        if (FAILED(hr)) { printf("present fail %lx\n", hr); break; }
        if (commit && dc) dc->Commit();
        frames++;
    }
    printf("frames=%ld (%.1f fps)\n", frames, frames / (double)seconds);
    return 0;
}
