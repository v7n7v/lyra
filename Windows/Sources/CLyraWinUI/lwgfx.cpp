// Graphics device, drawing, text, bitmaps.
#include "lwinternal.h"
#include <cstring>
#include <objbase.h>

std::wstring lw_widen(const char *utf8) {
    if (!utf8) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
    if (n <= 1) return std::wstring();
    std::wstring w((size_t)n - 1, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8, -1, &w[0], n);
    return w;
}

std::string lw_narrow(const wchar_t *w, int len) {
    if (!w) return std::string();
    int n = WideCharToMultiByte(CP_UTF8, 0, w, len, nullptr, 0, nullptr, nullptr);
    if (n <= 0) return std::string();
    std::string s((size_t)n, '\0');
    WideCharToMultiByte(CP_UTF8, 0, w, len, &s[0], n, nullptr, nullptr);
    if (len < 0 && !s.empty() && s.back() == '\0') s.pop_back();
    return s;
}

void lw_init(void) {
    static bool done = false;
    if (done) return;
    done = true;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    // A live audio and video app must not be throttled when its window is behind another one: Windows 11's automatic
    // efficiency mode (EcoQoS) moves such a process to low clocks / efficiency cores and coarsens its timers, which makes
    // the frame loop (and the CPU it costs per frame) worse exactly when the DJ is using another program on top.
    // LYRA_ALLOW_THROTTLING=1 leaves the decision to the system.
    {
        char b[8];
        if (!GetEnvironmentVariableA("LYRA_ALLOW_THROTTLING", b, sizeof b)) {
            PROCESS_POWER_THROTTLING_STATE st = {};
            st.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
            st.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED | 0x4 /* PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION */;
            st.StateMask = 0;   // controlled and off: never throttle
            SetProcessInformation(GetCurrentProcess(), ProcessPowerThrottling, &st, sizeof st);
        }
    }
    OleInitialize(nullptr);   // STA COM plus OLE (drag and drop)
}

double lw_time_seconds(void) {
    static LARGE_INTEGER freq = {};
    if (freq.QuadPart == 0) QueryPerformanceFrequency(&freq);
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return (double)t.QuadPart / (double)freq.QuadPart;
}

// LYRA_FRAME_PROFILE=1: per-section wall and thread-CPU time of the main thread (the frame loop and the frame
// itself), printed to stderr at exit. Thread CPU comes from QueryThreadCycleTime scaled by a one-off calibration, so
// a section that blocks (a GPU wait inside Present) shows wall time without CPU time.
static double thread_cycles_per_second() {
    static double rate = [] {
        LARGE_INTEGER f, a, b;
        QueryPerformanceFrequency(&f);
        ULONG64 c0, c1;
        QueryThreadCycleTime(GetCurrentThread(), &c0);
        QueryPerformanceCounter(&a);
        do { QueryPerformanceCounter(&b); } while ((b.QuadPart - a.QuadPart) * 1000 < f.QuadPart * 20);   // spin 20 ms
        QueryThreadCycleTime(GetCurrentThread(), &c1);
        return (double)(c1 - c0) / ((double)(b.QuadPart - a.QuadPart) / (double)f.QuadPart);
    }();
    return rate;
}
double lw_thread_cpu_seconds(void) {
    ULONG64 c;
    QueryThreadCycleTime(GetCurrentThread(), &c);
    return (double)c / thread_cycles_per_second();
}
// LYRA_FRAME_PROFILE=2: also sample where the main thread is executing (every ~0.5 ms: suspend, read RIP, resume) and
// report the share of busy samples per module, to tell the app's own code from Direct2D, the D3D runtime and the GPU
// driver. Only samples where the thread consumed CPU since the last sample count.
#include <psapi.h>
#include <map>
#include <string>
#include <atomic>
static std::atomic<bool> g_samplerRun{false};
static std::atomic<int> g_inWait{0};
void lw_prof_set_wait(int w) { g_inWait = w; }
static HANDLE g_samplerThread = nullptr, g_samplerTarget = nullptr;
static std::map<std::string, uint64_t> g_samples, g_chains, g_leaves;
#include <dbghelp.h>
typedef BOOL (WINAPI *PFN_StackWalk64)(DWORD, HANDLE, HANDLE, LPSTACKFRAME64, PVOID, PREAD_PROCESS_MEMORY_ROUTINE64, PFUNCTION_TABLE_ACCESS_ROUTINE64, PGET_MODULE_BASE_ROUTINE64, PTRANSLATE_ADDRESS_ROUTINE64);
static std::string module_of(DWORD64 addr) {
    HMODULE m = nullptr;
    char name[MAX_PATH] = "?";
    if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCSTR)addr, &m)) {
        GetModuleFileNameA(m, name, MAX_PATH);
        const char *base = strrchr(name, 0x5C);
        return base ? base + 1 : name;
    }
    return name;
}
static uint64_t g_busySamples = 0, g_allSamples = 0;
static DWORD WINAPI sampler_main(LPVOID) {
    ULONG64 lastCycles = 0;
    HMODULE dbg = LoadLibraryA("dbghelp.dll");
    PFN_StackWalk64 walk = dbg ? (PFN_StackWalk64)GetProcAddress(dbg, "StackWalk64") : nullptr;
    auto fnTable = dbg ? (PFUNCTION_TABLE_ACCESS_ROUTINE64)GetProcAddress(dbg, "SymFunctionTableAccess64") : nullptr;
    auto fnBase = dbg ? (PGET_MODULE_BASE_ROUTINE64)GetProcAddress(dbg, "SymGetModuleBase64") : nullptr;
    if (dbg) { auto init = (BOOL (WINAPI *)(HANDLE, PCSTR, BOOL))GetProcAddress(dbg, "SymInitialize"); if (init) init(GetCurrentProcess(), nullptr, TRUE); }
    HANDLE timer = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    LARGE_INTEGER due;
    due.QuadPart = -5000;   // 0.5 ms
    SetWaitableTimer(timer, &due, 1, nullptr, nullptr, FALSE);
    while (g_samplerRun) {
        WaitForSingleObject(timer, 50);
        if (SuspendThread(g_samplerTarget) == (DWORD)-1) continue;
        CONTEXT ctx = {};
        ctx.ContextFlags = CONTEXT_FULL;
        bool ok = GetThreadContext(g_samplerTarget, &ctx) != 0;
        DWORD64 chain[16] = {};
        int depth = 0;
        if (ok && !g_inWait && walk) {
            STACKFRAME64 sf = {};
            sf.AddrPC.Offset = ctx.Rip; sf.AddrPC.Mode = AddrModeFlat;
            sf.AddrFrame.Offset = ctx.Rbp; sf.AddrFrame.Mode = AddrModeFlat;
            sf.AddrStack.Offset = ctx.Rsp; sf.AddrStack.Mode = AddrModeFlat;
            CONTEXT c2 = ctx;
            chain[depth++] = ctx.Rip;
            while (depth < 16 && walk(IMAGE_FILE_MACHINE_AMD64, GetCurrentProcess(), g_samplerTarget, &sf, &c2, nullptr, fnTable, fnBase, nullptr) && sf.AddrPC.Offset) chain[depth++] = sf.AddrPC.Offset;
        }
        ResumeThread(g_samplerTarget);
        g_allSamples++;
        (void)lastCycles;
        HMODULE m = nullptr;
        char name[MAX_PATH] = "?";
        if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCSTR)ctx.Rip, &m)) {
            GetModuleFileNameA(m, name, MAX_PATH);
            const char *base = strrchr(name, 0x5C);
            strcpy_s(name, base ? base + 1 : name);
        }
        if (!ok) continue;
        if (g_inWait) continue;   // parked in the loop wait
        g_samples[name]++;
        g_busySamples++;
        if (depth > 0) {
            std::string c;
            std::string last;
            for (int i = 0; i < depth; i++) {
                std::string mname = module_of(chain[i]);
                if (mname == last) continue;
                last = mname;
                if (!c.empty()) c += " < ";
                c += mname;
                if (c.size() > 150) break;
            }
            g_chains[c]++;
        }
    }
    return 0;
}
static void sampler_start() {
    DuplicateHandle(GetCurrentProcess(), GetCurrentThread(), GetCurrentProcess(), &g_samplerTarget, THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, 0);
    g_samplerRun = true;
    g_samplerThread = CreateThread(nullptr, 0, sampler_main, nullptr, 0, nullptr);
}
static void sampler_print() {
    if (!g_samplerRun) return;
    g_samplerRun = false;
    WaitForSingleObject(g_samplerThread, 2000);
    std::vector<std::pair<uint64_t, std::string>> v;
    for (auto &kv : g_samples) v.push_back({kv.second, kv.first});
    std::sort(v.begin(), v.end(), [](auto &a, auto &b) { return a.first > b.first; });
    fprintf(stderr, "frame-profile: sampled %llu busy of %llu samples of the main thread\n", (unsigned long long)g_busySamples, (unsigned long long)g_allSamples);
    for (size_t i = 0; i < v.size() && i < 12; i++)
        fprintf(stderr, "frame-profile:   %-32s %5.1f%% of busy samples\n", v[i].second.c_str(), 100.0 * (double)v[i].first / (double)std::max<uint64_t>(1, g_busySamples));
    std::vector<std::pair<uint64_t, std::string>> cv;
    for (auto &kv : g_chains) cv.push_back({kv.second, kv.first});
    std::sort(cv.begin(), cv.end(), [](auto &a, auto &b) { return a.first > b.first; });
    for (size_t i = 0; i < cv.size() && i < 25; i++)
        fprintf(stderr, "frame-profile:   chain %5.1f%%  %s\n", 100.0 * (double)cv[i].first / (double)std::max<uint64_t>(1, g_busySamples), cv[i].second.c_str());
}

struct LWProfSlot { const char *name; uint64_t calls; double wall, cpu; uint64_t extra; };
static LWProfSlot g_prof[48];
static uint64_t g_cpuHist[64];
void lw_prof_note_cpu(void) { DWORD n = GetCurrentProcessorNumber(); if (n < 64) g_cpuHist[n]++; }
static uint64_t g_cnt[12];   // draw-call counters: rect, rrect, ellipse, line, path, text, bitmap, clip-rect, clip-rrect (layer), opacity layer, bitmap-scaled
static const char *kCntNames[12] = {"fill/stroke rect", "rrect", "ellipse", "line", "path", "text", "bitmap", "clip rect", "clip rrect (layer)", "opacity layer", "", ""};
static int g_profCount = 0;
static double g_profStartWall = 0, g_profStartCpu = 0;
int lw_prof_enabled(void) {
    static int v = -1;
    if (v < 0) {
        char b[8];
        v = GetEnvironmentVariableA("LYRA_FRAME_PROFILE", b, sizeof b) ? 1 : 0;
        if (v) { thread_cycles_per_second(); lw_prof_reset(); atexit(lw_prof_print); }
        if (v && b[0] == '2') sampler_start();
    }
    return v;
}
void lw_prof_reset(void) {
    memset(g_cnt, 0, sizeof g_cnt);
    for (int i = 0; i < g_profCount; i++) { g_prof[i].calls = 0; g_prof[i].wall = 0; g_prof[i].cpu = 0; g_prof[i].extra = 0; }
    g_profStartWall = lw_time_seconds();
    g_profStartCpu = lw_thread_cpu_seconds();
}
uint64_t lw_prof_primitives(void) { uint64_t n = 0; for (int i = 0; i < 12; i++) n += g_cnt[i]; return n; }
void lw_prof_add2(const char *name, double wall, double cpu, uint64_t extra) {
    LWProfSlot *s = nullptr;
    for (int i = 0; i < g_profCount; i++) if (g_prof[i].name == name || strcmp(g_prof[i].name, name) == 0) { s = &g_prof[i]; break; }
    if (!s) { if (g_profCount >= 48) return; s = &g_prof[g_profCount++]; s->name = _strdup(name); s->calls = 0; s->wall = 0; s->cpu = 0; s->extra = 0; }
    s->calls++; s->wall += wall; s->cpu += cpu; s->extra += extra;
}
void lw_prof_add(const char *name, double wall, double cpu) { lw_prof_add2(name, wall, cpu, 0); }
void lw_prof_print(void) {
    sampler_print();
    double wall = lw_time_seconds() - g_profStartWall, cpu = lw_thread_cpu_seconds() - g_profStartCpu;
    fprintf(stderr, "frame-profile: main thread %.1f%% CPU over %.1f s\n", cpu / wall * 100, wall);
    for (int i = 0; i < g_profCount; i++) {
        LWProfSlot &s = g_prof[i];
        if (!s.calls) continue;
        fprintf(stderr, "frame-profile: %-22s calls=%-6llu wall avg=%.3f ms  cpu avg=%.3f ms  cpu share=%.2f%%  prims/call=%.1f\n", s.name,
                (unsigned long long)s.calls, s.wall / (double)s.calls * 1000, s.cpu / (double)s.calls * 1000, s.cpu / wall * 100,
                (double)s.extra / (double)s.calls);
    }
    { uint64_t tot = 0; for (int i = 0; i < 64; i++) tot += g_cpuHist[i]; if (tot) { fprintf(stderr, "frame-profile: main thread ran on logical CPU:"); for (int i = 0; i < 64; i++) if (g_cpuHist[i]) fprintf(stderr, " %d=%.0f%%", i, 100.0 * (double)g_cpuHist[i] / (double)tot); fprintf(stderr, "\n"); } }
    uint64_t frames = 1;
    for (int i = 0; i < g_profCount; i++) if (strcmp(g_prof[i].name, "gpu.EndDraw") == 0 && g_prof[i].calls) frames = g_prof[i].calls;
    for (int i = 0; i < 10; i++) if (g_cnt[i]) fprintf(stderr, "frame-profile: per frame %-20s %.1f\n", kCntNames[i], (double)g_cnt[i] / (double)frames);
    fflush(stderr);
}

double lw_process_cpu_seconds(void) {
    FILETIME c, e, k, u;
    if (!GetProcessTimes(GetCurrentProcess(), &c, &e, &k, &u)) return 0;
    auto v = [](FILETIME f) { return (double)(((uint64_t)f.dwHighDateTime << 32) | f.dwLowDateTime) * 1e-7; };
    return v(k) + v(u);
}

// ---------------------------------------------------------------------------------------------------
// Device creation
// ---------------------------------------------------------------------------------------------------

static bool gfx_create_devices(LWGfx *g) {
    UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    static const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1,
                                               D3D_FEATURE_LEVEL_10_0};
    HRESULT hr = E_FAIL;
    g->warp = false;
    if (!g->forceWarp) {
        hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags, levels, 4, D3D11_SDK_VERSION,
                               g->d3d.ReleaseAndGetAddressOf(), nullptr, g->d3dContext.ReleaseAndGetAddressOf());
    }
    if (FAILED(hr)) {
        g->warp = true;
        hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, flags, levels, 4, D3D11_SDK_VERSION,
                               g->d3d.ReleaseAndGetAddressOf(), nullptr, g->d3dContext.ReleaseAndGetAddressOf());
    }
    if (FAILED(hr)) return false;
    if (FAILED(g->d3d.As(&g->dxgiDevice))) return false;
    g->dxgiDevice->SetMaximumFrameLatency(1);
    if (!g->d2dFactory) {
        D2D1_FACTORY_OPTIONS opts = {};
        if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory1), &opts,
                                     (void **)g->d2dFactory.GetAddressOf())))
            return false;
    }
    if (FAILED(g->d2dFactory->CreateDevice(g->dxgiDevice.Get(), g->d2dDevice.ReleaseAndGetAddressOf()))) return false;
    if (FAILED(g->d2dDevice->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, g->dc.ReleaseAndGetAddressOf())))
        return false;
    g->dc->SetUnitMode(D2D1_UNIT_MODE_DIPS);
    g->dc->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    if (FAILED(g->dc->CreateSolidColorBrush(D2D1::ColorF(1, 1, 1, 1), g->solid.ReleaseAndGetAddressOf()))) return false;
    g->brush = g->solid.Get();
    g->linBrush.Reset(); g->radBrush.Reset(); g->linColl = g->radColl = nullptr;
    g->backdropBrush.Reset(); g->backdropSrc = nullptr;
    if (!g->dwrite) {
        if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                                       (IUnknown **)g->dwrite.GetAddressOf())))
            return false;
    }
    if (FAILED(DCompositionCreateDevice(g->dxgiDevice.Get(), __uuidof(IDCompositionDevice),
                                        (void **)g->dcomp.ReleaseAndGetAddressOf())))
        return false;
    if (!g->wic) {
        CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IWICImagingFactory),
                         (void **)g->wic.GetAddressOf());
    }
    return true;
}

LWGfx *lw_gfx_create(int force_warp) {
    lw_init();
    LWGfx *g = new LWGfx();
    g->forceWarp = force_warp != 0;
    if (!gfx_create_devices(g)) {
        delete g;
        return nullptr;
    }
    return g;
}

void lw_gfx_destroy(LWGfx *g) {
    if (!g) return;
    for (auto *b : g->bitmaps) b->g = nullptr;
    for (auto *gr : g->gradients) gr->owner = nullptr;
    delete g;
}

int lw_gfx_is_warp(LWGfx *g) { return g && g->warp; }
uint64_t lw_gfx_epoch(LWGfx *g) { return g ? g->epoch : 0; }

bool lw_gfx_recover(LWGfx *g) {
    if (!g) return false;
    if (g->dc) {
        while (!g->clips.empty()) {
            if (g->clips.back().layer) g->dc->PopLayer(); else g->dc->PopAxisAlignedClip();
            g->clips.pop_back();
        }
        if (g->inDraw) g->dc->EndDraw();
        g->dc->SetTarget(nullptr);
    }
    g->inDraw = false;
    g->clips.clear();
    for (auto *w : g->windows) lw_window_release_swapchain(w);
    for (auto *b : g->bitmaps) b->bmp.Reset();
    for (auto *gr : g->gradients) gr->coll.Reset();
    g->solid.Reset(); g->linBrush.Reset(); g->radBrush.Reset(); g->brush = nullptr;
    g->backdropBrush.Reset(); g->backdropSrc = nullptr;
    g->dc.Reset(); g->d2dDevice.Reset(); g->dcomp.Reset(); g->dxgiDevice.Reset(); g->d3dContext.Reset(); g->d3d.Reset();
    g->epoch++;
    g->lost = false;
    if (!gfx_create_devices(g)) {
        // No device now (driver reset in progress, GPU gone): the windows stay without swap chains and draw nothing;
        // lw_window_begin_frame retries about once a second instead of dereferencing a missing device.
        g->recoverFailed = true;
        g->lastRecoverTry = GetTickCount64();
        return false;
    }
    g->recoverFailed = false;
    bool ok = true;
    for (auto *w : g->windows) ok = lw_window_make_swapchain(w) && ok;
    for (auto *w : std::vector<LWWindow *>(g->windows)) {
        LWEvent ev = {};
        ev.type = LW_EV_DEVICE_RESET;
        ev.scale = w->scale;
        lw_emit(w, ev);
    }
    return ok;
}

int lw_gfx_simulate_device_loss(LWGfx *g) { return lw_gfx_recover(g) ? 1 : 0; }

// ---------------------------------------------------------------------------------------------------
// Brushes, gradients
// ---------------------------------------------------------------------------------------------------

LWGradient *lw_gradient_create(const float *s, int count) {
    LWGradient *gr = new LWGradient();
    for (int i = 0; i < count; i++) {
        D2D1_GRADIENT_STOP st;
        st.position = s[i * 5];
        st.color = D2D1::ColorF(s[i * 5 + 1], s[i * 5 + 2], s[i * 5 + 3], s[i * 5 + 4]);
        gr->stops.push_back(st);
    }
    return gr;
}

void lw_gradient_destroy(LWGradient *gr) {
    if (!gr) return;
    if (gr->owner) gr->owner->gradients.erase(gr);
    delete gr;
}

static ID2D1GradientStopCollection *gradient_collection(LWGfx *g, LWGradient *gr) {
    if (gr->coll && gr->epoch == g->epoch) return gr->coll.Get();
    gr->coll.Reset();
    if (SUCCEEDED(g->dc->CreateGradientStopCollection(gr->stops.data(), (UINT32)gr->stops.size(),
                                                      D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP,
                                                      gr->coll.GetAddressOf()))) {
        gr->epoch = g->epoch;
        if (!gr->owner) { gr->owner = g; g->gradients.insert(gr); }
    }
    return gr->coll.Get();
}

void lw_set_brush_solid(LWGfx *g, float r, float gg, float b, float a) {
    g->solid->SetColor(D2D1::ColorF(r, gg, b, a));
    g->brush = g->solid.Get();
}

void lw_set_brush_linear(LWGfx *g, LWGradient *gr, float x0, float y0, float x1, float y1) {
    ID2D1GradientStopCollection *c = gradient_collection(g, gr);
    if (!c) return;
    if (!g->linBrush || g->linColl != c) {
        g->linBrush.Reset();
        D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES p = {D2D1::Point2F(x0, y0), D2D1::Point2F(x1, y1)};
        if (FAILED(g->dc->CreateLinearGradientBrush(p, c, g->linBrush.GetAddressOf()))) return;
        g->linColl = c;
    } else {
        g->linBrush->SetStartPoint(D2D1::Point2F(x0, y0));
        g->linBrush->SetEndPoint(D2D1::Point2F(x1, y1));
    }
    g->brush = g->linBrush.Get();
}

void lw_set_brush_radial(LWGfx *g, LWGradient *gr, float cx, float cy, float rx, float ry) {
    ID2D1GradientStopCollection *c = gradient_collection(g, gr);
    if (!c) return;
    if (!g->radBrush || g->radColl != c) {
        g->radBrush.Reset();
        D2D1_RADIAL_GRADIENT_BRUSH_PROPERTIES p = {D2D1::Point2F(cx, cy), D2D1::Point2F(0, 0), rx, ry};
        if (FAILED(g->dc->CreateRadialGradientBrush(p, c, g->radBrush.GetAddressOf()))) return;
        g->radColl = c;
    } else {
        g->radBrush->SetCenter(D2D1::Point2F(cx, cy));
        g->radBrush->SetGradientOriginOffset(D2D1::Point2F(0, 0));
        g->radBrush->SetRadiusX(rx);
        g->radBrush->SetRadiusY(ry);
    }
    g->brush = g->radBrush.Get();
}

// ---------------------------------------------------------------------------------------------------
// Primitives
// ---------------------------------------------------------------------------------------------------

void lw_clear(LWGfx *g, float r, float gg, float b, float a) { g->dc->Clear(D2D1::ColorF(r, gg, b, a)); }
void lw_fill_rect(LWGfx *g, float x, float y, float w, float h) {
    g_cnt[0]++;
    g->dc->FillRectangle(D2D1::RectF(x, y, x + w, y + h), g->brush);
}
void lw_stroke_rect(LWGfx *g, float x, float y, float w, float h, float width) {
    g_cnt[0]++;
    g->dc->DrawRectangle(D2D1::RectF(x, y, x + w, y + h), g->brush, width);
}
void lw_fill_rrect(LWGfx *g, float x, float y, float w, float h, float rx, float ry) {
    g_cnt[1]++;
    g->dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(x, y, x + w, y + h), rx, ry), g->brush);
}
void lw_stroke_rrect(LWGfx *g, float x, float y, float w, float h, float rx, float ry, float width) {
    g_cnt[1]++;
    g->dc->DrawRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(x, y, x + w, y + h), rx, ry), g->brush, width);
}
void lw_fill_ellipse(LWGfx *g, float cx, float cy, float rx, float ry) {
    g_cnt[2]++;
    g->dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(cx, cy), rx, ry), g->brush);
}
void lw_stroke_ellipse(LWGfx *g, float cx, float cy, float rx, float ry, float width) {
    g_cnt[2]++;
    g->dc->DrawEllipse(D2D1::Ellipse(D2D1::Point2F(cx, cy), rx, ry), g->brush, width);
}

static ID2D1StrokeStyle *round_stroke(LWGfx *g, bool caps) {
    static ID2D1StrokeStyle *roundStyle = nullptr;
    static ID2D1Factory1 *owner = nullptr;
    if (!caps) return nullptr;
    if (!roundStyle || owner != g->d2dFactory.Get()) {
        if (roundStyle) roundStyle->Release();
        D2D1_STROKE_STYLE_PROPERTIES p = D2D1::StrokeStyleProperties(D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND,
                                                                      D2D1_CAP_STYLE_ROUND, D2D1_LINE_JOIN_ROUND);
        g->d2dFactory->CreateStrokeStyle(p, nullptr, 0, &roundStyle);
        owner = g->d2dFactory.Get();
    }
    return roundStyle;
}

void lw_line(LWGfx *g, float x0, float y0, float x1, float y1, float width, int round_caps) {
    g_cnt[3]++;
    g->dc->DrawLine(D2D1::Point2F(x0, y0), D2D1::Point2F(x1, y1), g->brush, width, round_stroke(g, round_caps != 0));
}

// ---------------------------------------------------------------------------------------------------
// Paths
// ---------------------------------------------------------------------------------------------------

LWPath *lw_path_create(LWGfx *g, const uint8_t *ops, int op_count, const float *pts, int pt_count) {
    (void)pt_count;
    ComPtr<ID2D1PathGeometry> geo;
    if (FAILED(g->d2dFactory->CreatePathGeometry(geo.GetAddressOf()))) return nullptr;
    ComPtr<ID2D1GeometrySink> sink;
    if (FAILED(geo->Open(sink.GetAddressOf()))) return nullptr;
    bool open = false;
    int p = 0;
    for (int i = 0; i < op_count; i++) {
        switch (ops[i]) {
        case 0:
            if (open) sink->EndFigure(D2D1_FIGURE_END_OPEN);
            sink->BeginFigure(D2D1::Point2F(pts[p], pts[p + 1]), D2D1_FIGURE_BEGIN_FILLED);
            open = true; p += 2; break;
        case 1:
            if (open) sink->AddLine(D2D1::Point2F(pts[p], pts[p + 1]));
            p += 2; break;
        case 2:
            if (open) sink->AddBezier(D2D1::BezierSegment(D2D1::Point2F(pts[p], pts[p + 1]),
                                                            D2D1::Point2F(pts[p + 2], pts[p + 3]),
                                                            D2D1::Point2F(pts[p + 4], pts[p + 5])));
            p += 6; break;
        case 3:
            if (open) sink->EndFigure(D2D1_FIGURE_END_CLOSED);
            open = false; break;
        case 4:
            if (open) sink->AddQuadraticBezier(D2D1::QuadraticBezierSegment(D2D1::Point2F(pts[p], pts[p + 1]),
                                                                              D2D1::Point2F(pts[p + 2], pts[p + 3])));
            p += 4; break;
        case 5:
            if (open) sink->AddArc(D2D1::ArcSegment(D2D1::Point2F(pts[p], pts[p + 1]), D2D1::SizeF(pts[p + 2], pts[p + 3]),
                                                     pts[p + 4],
                                                     pts[p + 5] != 0 ? D2D1_SWEEP_DIRECTION_CLOCKWISE
                                                                     : D2D1_SWEEP_DIRECTION_COUNTER_CLOCKWISE,
                                                     pts[p + 6] != 0 ? D2D1_ARC_SIZE_LARGE : D2D1_ARC_SIZE_SMALL));
            p += 7; break;
        }
    }
    if (open) sink->EndFigure(D2D1_FIGURE_END_OPEN);
    sink->Close();
    LWPath *path = new LWPath();
    path->geo = geo;
    return path;
}

void lw_path_destroy(LWPath *p) { delete p; }

void lw_fill_path(LWGfx *g, LWPath *p, float tx, float ty) {
    g_cnt[4]++;
    if (!p) return;
    D2D1_MATRIX_3X2_F old;
    g->dc->GetTransform(&old);
    g->dc->SetTransform(D2D1::Matrix3x2F::Translation(tx, ty) * old);
    g->dc->FillGeometry(p->geo.Get(), g->brush);
    g->dc->SetTransform(old);
}

void lw_stroke_path(LWGfx *g, LWPath *p, float tx, float ty, float width, int round_joins) {
    g_cnt[4]++;
    if (!p) return;
    D2D1_MATRIX_3X2_F old;
    g->dc->GetTransform(&old);
    g->dc->SetTransform(D2D1::Matrix3x2F::Translation(tx, ty) * old);
    g->dc->DrawGeometry(p->geo.Get(), g->brush, width, round_stroke(g, round_joins != 0));
    g->dc->SetTransform(old);
}

// ---------------------------------------------------------------------------------------------------
// Clips / opacity
// ---------------------------------------------------------------------------------------------------

void lw_push_clip_rect(LWGfx *g, float x, float y, float w, float h) {
    g_cnt[7]++;
    g->dc->PushAxisAlignedClip(D2D1::RectF(x, y, x + w, y + h), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
    g->clips.push_back(LWClipEntry());
}

// A hard-edged (aliased) clip for repainting a region of a cached bitmap: a rectangle on whole device pixels clips
// and clears exactly, with no soft edge to blend with what is already there.
void lw_push_clip_rect_aliased(LWGfx *g, float x, float y, float w, float h) {
    g_cnt[7]++;
    g->dc->PushAxisAlignedClip(D2D1::RectF(x, y, x + w, y + h), D2D1_ANTIALIAS_MODE_ALIASED);
    g->clips.push_back(LWClipEntry());
}

void lw_push_clip_rrect(LWGfx *g, float x, float y, float w, float h, float rx, float ry) {
    g_cnt[8]++;
    LWClipEntry e;
    e.layer = true;
    // The same few rectangles clip every frame (lanes, cards): keep their geometries so Direct2D reuses what it built for them
    // (its tessellation lives on the geometry object) instead of creating and tessellating a new one per frame.
    ComPtr<ID2D1RoundedRectangleGeometry> geo;
    const float key[6] = {x, y, w, h, rx, ry};
    for (auto &c : g->rrectGeos) if (memcmp(c.k, key, sizeof key) == 0) { geo = c.geo; break; }
    if (!geo) {
        g->d2dFactory->CreateRoundedRectangleGeometry(D2D1::RoundedRect(D2D1::RectF(x, y, x + w, y + h), rx, ry), geo.GetAddressOf());
        if (geo) {
            LWGfx::RRectGeo entry;
            memcpy(entry.k, key, sizeof key);
            entry.geo = geo;
            if (g->rrectGeos.size() < 48) g->rrectGeos.push_back(entry);
            else { g->rrectGeos[g->rrectNext] = entry; g->rrectNext = (g->rrectNext + 1) % g->rrectGeos.size(); }
        }
    }
    e.geometry = geo;
    D2D1_LAYER_PARAMETERS1 lp = D2D1::LayerParameters1(D2D1::InfiniteRect(), geo.Get(), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
                                                       D2D1::IdentityMatrix(), 1.0f, nullptr, D2D1_LAYER_OPTIONS1_NONE);
    g->dc->PushLayer(lp, nullptr);
    g->clips.push_back(e);
}

// The four corner spandrels of a w x h rectangle with corner radius r (what a rounded clip hides), as one geometry.
static ID2D1PathGeometry *corner_geometry(LWGfx *g, float w, float h, float r) {
    const float key[3] = {w, h, r};
    for (auto &c : g->cornerGeos) if (memcmp(c.k, key, sizeof key) == 0) return c.geo.Get();
    ComPtr<ID2D1PathGeometry> geo;
    if (FAILED(g->d2dFactory->CreatePathGeometry(geo.GetAddressOf()))) return nullptr;
    ComPtr<ID2D1GeometrySink> sink;
    if (FAILED(geo->Open(sink.GetAddressOf()))) return nullptr;
    auto arc = [&](float x, float y) {
        sink->AddArc(D2D1::ArcSegment(D2D1::Point2F(x, y), D2D1::SizeF(r, r), 0, D2D1_SWEEP_DIRECTION_COUNTER_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
    };
    sink->BeginFigure(D2D1::Point2F(0, 0), D2D1_FIGURE_BEGIN_FILLED);
    sink->AddLine(D2D1::Point2F(r, 0)); arc(0, r);
    sink->EndFigure(D2D1_FIGURE_END_CLOSED);
    sink->BeginFigure(D2D1::Point2F(w, 0), D2D1_FIGURE_BEGIN_FILLED);
    sink->AddLine(D2D1::Point2F(w, r)); arc(w - r, 0);
    sink->EndFigure(D2D1_FIGURE_END_CLOSED);
    sink->BeginFigure(D2D1::Point2F(w, h), D2D1_FIGURE_BEGIN_FILLED);
    sink->AddLine(D2D1::Point2F(w - r, h)); arc(w, h - r);
    sink->EndFigure(D2D1_FIGURE_END_CLOSED);
    sink->BeginFigure(D2D1::Point2F(0, h), D2D1_FIGURE_BEGIN_FILLED);
    sink->AddLine(D2D1::Point2F(0, h - r)); arc(r, h);
    sink->EndFigure(D2D1_FIGURE_END_CLOSED);
    if (FAILED(sink->Close())) return nullptr;
    LWGfx::CornerGeo entry;
    memcpy(entry.k, key, sizeof key);
    entry.geo = geo;
    if (g->cornerGeos.size() < 32) g->cornerGeos.push_back(entry);
    else { g->cornerGeos[g->cornerNext] = entry; g->cornerNext = (g->cornerNext + 1) % g->cornerGeos.size(); }
    return geo.Get();
}

// Rounds the corners of a rectangle that was drawn square: paints the four corner spandrels with what `backdrop` (a bitmap
// of the whole window, device pixels 1:1, window origin at 0,0) holds under them, anti-aliased. A cheap stand-in for a
// rounded clip layer, which costs an offscreen pass per use. (x, y) is the rectangle's top-left in the target's DIP space and (wx, wy) the same point in window DIPs (they differ when painting into a bitmap).
void lw_fill_corners_from_backdrop(LWGfx *g, LWBitmap *backdrop, float x, float y, float wx, float wy, float w, float h, float radius) {
    g_cnt[4]++;
    if (!lw_bitmap_valid(backdrop) || radius <= 0 || w <= 0 || h <= 0) return;
    radius = std::min(radius, std::min(w, h) / 2);
    ID2D1PathGeometry *geo = corner_geometry(g, w, h, radius);
    if (!geo) return;
    if (!g->backdropBrush || g->backdropSrc != backdrop->bmp.Get()) {
        g->backdropBrush.Reset();
        D2D1_BITMAP_BRUSH_PROPERTIES1 bp = D2D1::BitmapBrushProperties1(D2D1_EXTEND_MODE_CLAMP, D2D1_EXTEND_MODE_CLAMP, D2D1_INTERPOLATION_MODE_NEAREST_NEIGHBOR);
        if (FAILED(g->dc->CreateBitmapBrush(backdrop->bmp.Get(), bp, D2D1::BrushProperties(), g->backdropBrush.GetAddressOf()))) return;
        g->backdropSrc = backdrop->bmp.Get();
    }
    // The geometry is drawn translated to (x, y) and the brush moves with it, so the bitmap is shifted back to the rectangle's
    // place in the window (wx, wy): geometry point p then reads the snapshot at (wx + p.x, wy + p.y).
    g->backdropBrush->SetTransform(D2D1::Matrix3x2F::Translation(-wx, -wy));
    D2D1_MATRIX_3X2_F old;
    g->dc->GetTransform(&old);
    g->dc->SetTransform(D2D1::Matrix3x2F::Translation(x, y) * old);
    g->dc->FillGeometry(geo, g->backdropBrush.Get());
    g->dc->SetTransform(old);
}

void lw_pop_clip(LWGfx *g) {
    if (g->clips.empty()) return;
    if (g->clips.back().layer) g->dc->PopLayer(); else g->dc->PopAxisAlignedClip();
    g->clips.pop_back();
}

void lw_push_opacity(LWGfx *g, float opacity) {
    g_cnt[9]++;
    LWClipEntry e;
    e.layer = true;
    D2D1_LAYER_PARAMETERS1 lp = D2D1::LayerParameters1(D2D1::InfiniteRect(), nullptr, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
                                                       D2D1::IdentityMatrix(), opacity, nullptr, D2D1_LAYER_OPTIONS1_NONE);
    g->dc->PushLayer(lp, nullptr);
    g->clips.push_back(e);
}

void lw_pop_opacity(LWGfx *g) { lw_pop_clip(g); }

// ---------------------------------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------------------------------

LWText *lw_text_create(LWGfx *g, const char *utf8, const char *family, float size, int weight, int italic, int align,
                       float max_width, float max_height, float letter_spacing, int wrap, int ellipsis) {
    std::wstring text = lw_widen(utf8);
    std::wstring fam = lw_widen(family && *family ? family : "Segoe UI");
    ComPtr<IDWriteTextFormat> fmt;
    if (FAILED(g->dwrite->CreateTextFormat(fam.c_str(), nullptr, (DWRITE_FONT_WEIGHT)weight,
                                           italic ? DWRITE_FONT_STYLE_ITALIC : DWRITE_FONT_STYLE_NORMAL,
                                           DWRITE_FONT_STRETCH_NORMAL, size, L"en-us", fmt.GetAddressOf())))
        return nullptr;
    fmt->SetTextAlignment(align == 1 ? DWRITE_TEXT_ALIGNMENT_CENTER
                                     : align == 2 ? DWRITE_TEXT_ALIGNMENT_TRAILING : DWRITE_TEXT_ALIGNMENT_LEADING);
    fmt->SetWordWrapping(wrap ? DWRITE_WORD_WRAPPING_WRAP : DWRITE_WORD_WRAPPING_NO_WRAP);
    ComPtr<IDWriteTextLayout> layout;
    float mw = max_width > 0 ? max_width : 100000.0f;
    float mh = max_height > 0 ? max_height : 100000.0f;
    if (FAILED(g->dwrite->CreateTextLayout(text.c_str(), (UINT32)text.size(), fmt.Get(), mw, mh, layout.GetAddressOf())))
        return nullptr;
    if (letter_spacing != 0) {
        ComPtr<IDWriteTextLayout1> l1;
        if (SUCCEEDED(layout.As(&l1))) l1->SetCharacterSpacing(0, letter_spacing, 0, DWRITE_TEXT_RANGE{0, (UINT32)text.size()});
    }
    if (ellipsis && max_width > 0) {
        ComPtr<IDWriteInlineObject> sign;
        if (SUCCEEDED(g->dwrite->CreateEllipsisTrimmingSign(fmt.Get(), sign.GetAddressOf()))) {
            DWRITE_TRIMMING t = {DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
            layout->SetTrimming(&t, sign.Get());
        }
    }
    DWRITE_TEXT_METRICS m = {};
    layout->GetMetrics(&m);
    if (max_width <= 0) layout->SetMaxWidth(std::max(1.0f, std::ceil(m.widthIncludingTrailingWhitespace)));
    LWText *t = new LWText();
    t->layout = layout;
    t->w = max_width > 0 && !wrap && m.width > max_width ? max_width : m.width;
    t->h = m.height;
    UINT32 lc = 0;
    layout->GetLineMetrics(nullptr, 0, &lc);
    if (lc > 0) {
        std::vector<DWRITE_LINE_METRICS> lm(lc);
        layout->GetLineMetrics(lm.data(), lc, &lc);
        t->baseline = lm[0].baseline;
    }
    return t;
}

int lw_font_family_exists(LWGfx *g, const char *family_utf8) {
    if (!g || !family_utf8) return 0;
    ComPtr<IDWriteFontCollection> col;
    if (FAILED(g->dwrite->GetSystemFontCollection(col.GetAddressOf(), FALSE))) return 0;
    UINT32 idx = 0; BOOL found = FALSE;
    std::wstring fam = lw_widen(family_utf8);
    if (FAILED(col->FindFamilyName(fam.c_str(), &idx, &found))) return 0;
    return found ? 1 : 0;
}

void lw_text_destroy(LWText *t) { delete t; }

void lw_text_metrics(LWText *t, float *width, float *height, float *baseline) {
    if (width) *width = t ? t->w : 0;
    if (height) *height = t ? t->h : 0;
    if (baseline) *baseline = t ? t->baseline : 0;
}

void lw_draw_text(LWGfx *g, LWText *t, float x, float y) {
    g_cnt[5]++;
    if (!t) return;
    g->dc->DrawTextLayout(D2D1::Point2F(x, y), t->layout.Get(), g->brush, D2D1_DRAW_TEXT_OPTIONS_NO_SNAP);
}

// ---------------------------------------------------------------------------------------------------
// Bitmaps
// ---------------------------------------------------------------------------------------------------

LWBitmap *lw_bitmap_create(LWGfx *g, float wd, float hd, float scale) {
    LWBitmap *b = new LWBitmap();
    b->g = g;
    b->scale = scale;
    b->pw = std::max(1, (int)std::ceil(wd * scale - 0.001f));
    b->ph = std::max(1, (int)std::ceil(hd * scale - 0.001f));
    D2D1_BITMAP_PROPERTIES1 p = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET,
                                                         D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
                                                         96.0f * scale, 96.0f * scale);
    if (FAILED(g->dc->CreateBitmap(D2D1::SizeU(b->pw, b->ph), nullptr, 0, p, b->bmp.GetAddressOf()))) {
        delete b;
        return nullptr;
    }
    b->epoch = g->epoch;
    g->bitmaps.insert(b);
    return b;
}

void lw_bitmap_destroy(LWBitmap *b) {
    if (!b) return;
    if (b->g) b->g->bitmaps.erase(b);
    delete b;
}

int lw_bitmap_valid(LWBitmap *b) { return b && b->g && b->bmp && b->epoch == b->g->epoch; }

int lw_bitmap_begin(LWBitmap *b, int clear, float r, float gg, float bl, float a) {
    if (!lw_bitmap_valid(b)) return 0;
    LWGfx *g = b->g;
    if (g->inDraw || !g->dc) return 0;
    g->dc->SetTarget(b->bmp.Get());
    g->dc->SetDpi(96.0f * b->scale, 96.0f * b->scale);
    g->dc->BeginDraw();
    g->inDraw = true;
    b->drawing = true;
    if (clear) g->dc->Clear(D2D1::ColorF(r, gg, bl, a));
    return 1;
}

int lw_bitmap_end(LWBitmap *b) {
    if (!b || !b->g || !b->drawing) return 0;
    LWGfx *g = b->g;
    while (!g->clips.empty()) lw_pop_clip(g);
    HRESULT hr = g->dc->EndDraw();
    g->dc->SetTarget(nullptr);
    g->inDraw = false;
    b->drawing = false;
    if (hr == D2DERR_RECREATE_TARGET) {
        g->lost = true;
        lw_gfx_recover(g);
        return 0;
    }
    return SUCCEEDED(hr) ? 1 : 0;
}

void lw_draw_bitmap(LWGfx *g, LWBitmap *b, float x, float y, float opacity) {
    if (!lw_bitmap_valid(b)) return;
    float w = (float)b->pw / b->scale, h = (float)b->ph / b->scale;
    lw_draw_bitmap_scaled(g, b, x, y, w, h, opacity);
}

void lw_draw_bitmap_scaled(LWGfx *g, LWBitmap *b, float x, float y, float w, float h, float opacity) {
    g_cnt[6]++;
    if (!lw_bitmap_valid(b)) return;
    D2D1_RECT_F dst = D2D1::RectF(x, y, x + w, y + h);
    g->dc->DrawBitmap(b->bmp.Get(), &dst, opacity, D2D1_INTERPOLATION_MODE_LINEAR, nullptr, nullptr);
}

void lw_bitmap_pixel_size(LWBitmap *b, int *w, int *h) {
    if (w) *w = b ? b->pw : 0;
    if (h) *h = b ? b->ph : 0;
}

int lw_bitmap_read_pixels(LWBitmap *b, uint8_t *dst, int stride) {
    if (!lw_bitmap_valid(b)) return 0;
    LWGfx *g = b->g;
    D2D1_BITMAP_PROPERTIES1 p = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_CPU_READ | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
                                                         D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
                                                         96.0f * b->scale, 96.0f * b->scale);
    ComPtr<ID2D1Bitmap1> staging;
    if (FAILED(g->dc->CreateBitmap(D2D1::SizeU(b->pw, b->ph), nullptr, 0, p, staging.GetAddressOf()))) return 0;
    if (FAILED(staging->CopyFromBitmap(nullptr, b->bmp.Get(), nullptr))) return 0;
    D2D1_MAPPED_RECT mapped;
    if (FAILED(staging->Map(D2D1_MAP_OPTIONS_READ, &mapped))) return 0;
    for (int y = 0; y < b->ph; y++) memcpy(dst + (size_t)y * stride, mapped.bits + (size_t)y * mapped.pitch, (size_t)b->pw * 4);
    staging->Unmap();
    return 1;
}

bool lw_save_png_pixels(LWGfx *g, const char *path_utf8, int w, int h, int stride, const uint8_t *bgra) {
    if (!g || !g->wic) return false;
    std::wstring path = lw_widen(path_utf8);
    ComPtr<IWICStream> stream;
    if (FAILED(g->wic->CreateStream(stream.GetAddressOf()))) return false;
    if (FAILED(stream->InitializeFromFilename(path.c_str(), GENERIC_WRITE))) return false;
    ComPtr<IWICBitmapEncoder> enc;
    if (FAILED(g->wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, enc.GetAddressOf()))) return false;
    if (FAILED(enc->Initialize(stream.Get(), WICBitmapEncoderNoCache))) return false;
    ComPtr<IWICBitmapFrameEncode> frame;
    ComPtr<IPropertyBag2> props;
    if (FAILED(enc->CreateNewFrame(frame.GetAddressOf(), props.GetAddressOf()))) return false;
    if (FAILED(frame->Initialize(props.Get()))) return false;
    frame->SetSize((UINT)w, (UINT)h);
    WICPixelFormatGUID fmt = GUID_WICPixelFormat32bppBGRA;
    frame->SetPixelFormat(&fmt);
    if (FAILED(frame->WritePixels((UINT)h, (UINT)stride, (UINT)(stride * h), const_cast<BYTE *>(bgra)))) return false;
    if (FAILED(frame->Commit())) return false;
    if (FAILED(enc->Commit())) return false;
    return true;
}

int lw_bitmap_save_png(LWBitmap *b, const char *path_utf8) {
    if (!lw_bitmap_valid(b)) return 0;
    int stride = b->pw * 4;
    std::vector<uint8_t> px((size_t)stride * b->ph);
    if (!lw_bitmap_read_pixels(b, px.data(), stride)) return 0;
    // Un-premultiply for PNG (BGRA straight alpha).
    for (size_t i = 0; i < px.size(); i += 4) {
        uint8_t a = px[i + 3];
        if (a != 0 && a != 255) {
            px[i] = (uint8_t)std::min(255, px[i] * 255 / a);
            px[i + 1] = (uint8_t)std::min(255, px[i + 1] * 255 / a);
            px[i + 2] = (uint8_t)std::min(255, px[i + 2] * 255 / a);
        }
    }
    return lw_save_png_pixels(b->g, path_utf8, b->pw, b->ph, stride, px.data()) ? 1 : 0;
}

static LWBitmap *bitmap_from_decoder(LWGfx *g, IWICBitmapDecoder *dec, float scale) {
    ComPtr<IWICBitmapFrameDecode> frame;
    if (FAILED(dec->GetFrame(0, frame.GetAddressOf()))) return nullptr;
    ComPtr<IWICFormatConverter> conv;
    if (FAILED(g->wic->CreateFormatConverter(conv.GetAddressOf()))) return nullptr;
    if (FAILED(conv->Initialize(frame.Get(), GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone, nullptr, 0,
                                WICBitmapPaletteTypeCustom)))
        return nullptr;
    UINT w = 0, h = 0;
    conv->GetSize(&w, &h);
    LWBitmap *b = new LWBitmap();
    b->g = g; b->scale = scale; b->pw = (int)w; b->ph = (int)h;
    D2D1_BITMAP_PROPERTIES1 p = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET,
                                                         D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
                                                         96.0f * scale, 96.0f * scale);
    std::vector<uint8_t> px((size_t)w * h * 4);
    if (FAILED(conv->CopyPixels(nullptr, w * 4, (UINT)px.size(), px.data())) ||
        FAILED(g->dc->CreateBitmap(D2D1::SizeU(w, h), px.data(), w * 4, p, b->bmp.GetAddressOf()))) {
        delete b;
        return nullptr;
    }
    b->epoch = g->epoch;
    g->bitmaps.insert(b);
    return b;
}

LWBitmap *lw_bitmap_load_file(LWGfx *g, const char *path_utf8, float scale) {
    if (!g || !g->wic) return nullptr;
    std::wstring path = lw_widen(path_utf8);
    ComPtr<IWICBitmapDecoder> dec;
    if (FAILED(g->wic->CreateDecoderFromFilename(path.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand,
                                                  dec.GetAddressOf())))
        return nullptr;
    return bitmap_from_decoder(g, dec.Get(), scale);
}

LWBitmap *lw_bitmap_load_memory(LWGfx *g, const uint8_t *bytes, size_t length, float scale) {
    if (!g || !g->wic || !bytes || length == 0) return nullptr;
    ComPtr<IWICStream> stream;
    if (FAILED(g->wic->CreateStream(stream.GetAddressOf()))) return nullptr;
    if (FAILED(stream->InitializeFromMemory(const_cast<BYTE *>(bytes), (DWORD)length))) return nullptr;
    ComPtr<IWICBitmapDecoder> dec;
    if (FAILED(g->wic->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, dec.GetAddressOf())))
        return nullptr;
    return bitmap_from_decoder(g, dec.Get(), scale);
}

int lw_decode_thumbnail(const uint8_t *bytes, size_t length, int size, uint8_t *out) {
    if (!bytes || length == 0 || size <= 0 || size > 4096 || !out) return 0;
    HRESULT co = CoInitializeEx(nullptr, COINIT_MULTITHREADED);   // this thread's own apartment: no shared GPU state
    bool balanced = SUCCEEDED(co);
    int ok = 0;
    {
        ComPtr<IWICImagingFactory> wic;
        ComPtr<IWICStream> stream;
        ComPtr<IWICBitmapDecoder> dec;
        ComPtr<IWICBitmapFrameDecode> frame;
        ComPtr<IWICFormatConverter> conv;
        ComPtr<IWICBitmapScaler> scaler;
        UINT w = 0, h = 0;
        if (SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IWICImagingFactory),
                                       (void **)wic.GetAddressOf())) &&
            SUCCEEDED(wic->CreateStream(stream.GetAddressOf())) &&
            SUCCEEDED(stream->InitializeFromMemory(const_cast<BYTE *>(bytes), (DWORD)length)) &&
            SUCCEEDED(wic->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, dec.GetAddressOf())) &&
            SUCCEEDED(dec->GetFrame(0, frame.GetAddressOf())) &&
            SUCCEEDED(wic->CreateFormatConverter(conv.GetAddressOf())) &&
            SUCCEEDED(conv->Initialize(frame.Get(), GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone, nullptr, 0,
                                       WICBitmapPaletteTypeCustom)) &&
            SUCCEEDED(conv->GetSize(&w, &h)) && w > 0 && h > 0 && w < 32768 && h < 32768) {
            double k = std::max((double)size / w, (double)size / h);
            UINT sw = std::max<UINT>((UINT)size, (UINT)std::lround(w * k)), sh = std::max<UINT>((UINT)size, (UINT)std::lround(h * k));
            if (SUCCEEDED(wic->CreateBitmapScaler(scaler.GetAddressOf())) &&
                SUCCEEDED(scaler->Initialize(conv.Get(), sw, sh, WICBitmapInterpolationModeFant))) {
                WICRect rc = {(INT)((sw - (UINT)size) / 2), (INT)((sh - (UINT)size) / 2), size, size};
                ok = SUCCEEDED(scaler->CopyPixels(&rc, (UINT)size * 4, (UINT)size * (UINT)size * 4, out)) ? 1 : 0;
            }
        }
    }
    if (balanced) CoUninitialize();
    return ok;
}

uint8_t *lw_decode_image(const uint8_t *bytes, size_t length, int max_edge, int *outW, int *outH) {
    if (!bytes || length == 0 || max_edge <= 0 || max_edge > 8192 || !outW || !outH) return nullptr;
    HRESULT co = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    bool balanced = SUCCEEDED(co);
    uint8_t *result = nullptr;
    {
        ComPtr<IWICImagingFactory> wic;
        ComPtr<IWICStream> stream;
        ComPtr<IWICBitmapDecoder> dec;
        ComPtr<IWICBitmapFrameDecode> frame;
        ComPtr<IWICFormatConverter> conv;
        UINT w = 0, h = 0;
        if (SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IWICImagingFactory),
                                       (void **)wic.GetAddressOf())) &&
            SUCCEEDED(wic->CreateStream(stream.GetAddressOf())) &&
            SUCCEEDED(stream->InitializeFromMemory(const_cast<BYTE *>(bytes), (DWORD)length)) &&
            SUCCEEDED(wic->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, dec.GetAddressOf())) &&
            SUCCEEDED(dec->GetFrame(0, frame.GetAddressOf())) &&
            SUCCEEDED(wic->CreateFormatConverter(conv.GetAddressOf())) &&
            SUCCEEDED(conv->Initialize(frame.Get(), GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone, nullptr, 0,
                                       WICBitmapPaletteTypeCustom)) &&
            SUCCEEDED(conv->GetSize(&w, &h)) && w > 0 && h > 0 && w < 32768 && h < 32768) {
            IWICBitmapSource *source = conv.Get();
            ComPtr<IWICBitmapScaler> scaler;
            UINT tw = w, th = h;
            if ((int)std::max(w, h) > max_edge) {
                double k = (double)max_edge / std::max(w, h);
                tw = std::max<UINT>(1, (UINT)std::lround(w * k));
                th = std::max<UINT>(1, (UINT)std::lround(h * k));
                if (SUCCEEDED(wic->CreateBitmapScaler(scaler.GetAddressOf())) &&
                    SUCCEEDED(scaler->Initialize(conv.Get(), tw, th, WICBitmapInterpolationModeFant))) {
                    source = scaler.Get();
                } else {
                    tw = 0;
                }
            }
            if (tw > 0) {
                size_t bytesNeeded = (size_t)tw * th * 4;
                uint8_t *buffer = (uint8_t *)malloc(bytesNeeded);
                if (buffer && SUCCEEDED(source->CopyPixels(nullptr, tw * 4, (UINT)bytesNeeded, buffer))) {
                    *outW = (int)tw;
                    *outH = (int)th;
                    result = buffer;
                } else {
                    free(buffer);
                }
            }
        }
    }
    if (balanced) CoUninitialize();
    return result;
}

LWBitmap *lw_bitmap_create_from_pixels(LWGfx *g, const uint8_t *px, int w, int h, int stride, float scale, int rgba) {
    if (!g || !px || w <= 0 || h <= 0 || stride < w * 4) return nullptr;
    std::vector<uint8_t> buf((size_t)w * h * 4);
    for (int y = 0; y < h; y++) {
        const uint8_t *src = px + (size_t)y * stride;
        uint8_t *dst = buf.data() + (size_t)y * w * 4;
        if (rgba) {
            for (int x = 0; x < w; x++) { dst[0] = src[2]; dst[1] = src[1]; dst[2] = src[0]; dst[3] = src[3]; src += 4; dst += 4; }
        } else {
            memcpy(dst, src, (size_t)w * 4);
        }
    }
    LWBitmap *b = new LWBitmap();
    b->g = g; b->scale = scale; b->pw = w; b->ph = h;
    D2D1_BITMAP_PROPERTIES1 p = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET,
                                                         D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
                                                         96.0f * scale, 96.0f * scale);
    if (FAILED(g->dc->CreateBitmap(D2D1::SizeU(w, h), buf.data(), w * 4, p, b->bmp.GetAddressOf()))) {
        delete b;
        return nullptr;
    }
    b->epoch = g->epoch;
    g->bitmaps.insert(b);
    return b;
}
