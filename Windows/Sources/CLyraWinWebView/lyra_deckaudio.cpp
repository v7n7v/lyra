// Lyra for Windows, streaming helper: the page-ring drain thread, the cross-process ring, and direct-audio routing
// to a second endpoint. See include/lyra_deckaudio.h and Sources/CLyraWinAudio/include/lyra_deckaudio_shm.h.

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <objbase.h>
#include <sddl.h>
#include <mmdeviceapi.h>
#include <endpointvolume.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "lyra_deckaudio.h"
#include "lyra_deckaudio_shm.h"

#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
#define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

namespace {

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

void copyOut(const std::string &text, char *out, int32_t capacity) {
    if (!out || capacity <= 0) return;
    size_t n = std::min(text.size(), static_cast<size_t>(capacity - 1));
    memcpy(out, text.data(), n);
    out[n] = 0;
}

// MARK: - Streaming 4-point Hermite resampler (interleaved stereo)

class Resampler {
public:
    void reset(double rateIn, double rateOut) {
        step_ = rateIn / rateOut;
        buf_.assign(2 * 2, 0.0f);   // two frames of zero history
        pos_ = 1.0;
    }
    bool active() const { return step_ != 1.0; }
    void process(const float *in, size_t frames, std::vector<float> &out) {
        buf_.insert(buf_.end(), in, in + frames * 2);
        size_t total = buf_.size() / 2;
        while (static_cast<size_t>(pos_) + 2 < total) {
            size_t i = static_cast<size_t>(pos_);
            float t = static_cast<float>(pos_ - static_cast<double>(i));
            for (int ch = 0; ch < 2; ch++) {
                float y0 = buf_[(i - 1) * 2 + ch], y1 = buf_[i * 2 + ch];
                float y2 = buf_[(i + 1) * 2 + ch], y3 = buf_[(i + 2) * 2 + ch];
                float c0 = y1;
                float c1 = 0.5f * (y2 - y0);
                float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
                float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);
                out.push_back(((c3 * t + c2) * t + c1) * t + c0);
            }
            pos_ += step_;
        }
        size_t drop = static_cast<size_t>(pos_) > 1 ? static_cast<size_t>(pos_) - 1 : 0;
        if (drop > 0) {
            buf_.erase(buf_.begin(), buf_.begin() + static_cast<std::ptrdiff_t>(drop * 2));
            pos_ -= static_cast<double>(drop);
        }
    }
private:
    double step_ = 1.0;
    double pos_ = 1.0;
    std::vector<float> buf_;
};

// MARK: - Current-user-only security descriptor

// SDDL "D:P(A;;GA;;;<user SID>)": a protected DACL with one ACE for the current user.
bool currentUserSecurity(SECURITY_ATTRIBUTES *sa, PSECURITY_DESCRIPTOR *descriptor) {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    DWORD bytes = 0;
    GetTokenInformation(token, TokenUser, nullptr, 0, &bytes);
    std::vector<BYTE> storage(bytes ? bytes : 64);
    bool ok = GetTokenInformation(token, TokenUser, storage.data(), static_cast<DWORD>(storage.size()), &bytes) != FALSE;
    CloseHandle(token);
    if (!ok) return false;
    LPWSTR sidText = nullptr;
    if (!ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER *>(storage.data())->User.Sid, &sidText)) return false;
    std::wstring sddl = L"D:P(A;;GA;;;" + std::wstring(sidText) + L")";
    LocalFree(sidText);
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, descriptor, nullptr)) return false;
    sa->nLength = sizeof(*sa);
    sa->lpSecurityDescriptor = *descriptor;
    sa->bInheritHandle = FALSE;
    return true;
}

}  // namespace

// MARK: - LyraDeckAudio

struct LyraDeckAudio {
    char deck = 'A';
    std::string name;
    HANDLE mapping = nullptr;
    lyra_deckaudio_header *shm = nullptr;

    std::mutex pageLock;                       // held by the drain thread for a whole tick, and while (de)attaching
    lyra_deckaudio_header *page = nullptr;
    uint64_t pageBytes = 0;
    uint32_t readIndex = 0;
    uint32_t seenEpoch = 0;
    bool havePage = false;
    Resampler resampler;
    uint32_t resamplerRate = 0;

    HANDLE thread = nullptr;
    HANDLE stopEvent = nullptr;
    std::atomic<bool> stop{false};
    std::atomic<uint32_t> flags{0};

    std::atomic<uint64_t> framesIn{0}, framesOut{0}, overruns{0};
    std::atomic<uint32_t> pageMode{0}, pageDetail{0}, pageRate{0}, tapSources{0}, pageBlocks{0};
    std::atomic<int32_t> pageAttached{0};

    std::vector<float> chunk = std::vector<float>(4096 * 2);
    std::vector<float> resampled;
};

namespace {

void drainOnce(LyraDeckAudio *a) {
    std::lock_guard<std::mutex> guard(a->pageLock);
    lyra_deckaudio_header *shm = a->shm;
    lyra_deckaudio_add(&shm->heartbeat, 1);
    lyra_deckaudio_store(&shm->flags, a->flags.load());

    uint32_t mode = LYRA_DECKAUDIO_MODE_NONE, detail = 0, tapSources = 0;
    if (a->page && lyra_deckaudio_header_valid(a->page, static_cast<size_t>(a->pageBytes)) &&
        lyra_deckaudio_load(&a->page->attach) != 0) {
        lyra_deckaudio_header *page = a->page;
        mode = lyra_deckaudio_load(&page->mode);
        detail = lyra_deckaudio_load(&page->detail);
        tapSources = lyra_deckaudio_load(&page->tap_sources);
        uint32_t rate = lyra_deckaudio_load(&page->sample_rate);
        uint32_t epoch = lyra_deckaudio_load(&page->epoch);
        a->pageRate = rate;
        a->pageBlocks = lyra_deckaudio_load(&page->tap_blocks);
        a->pageAttached = 1;
        if (!a->havePage || epoch != a->seenEpoch) {
            // First sight of this stream (or it restarted): start from its newest data.
            a->havePage = true;
            a->seenEpoch = epoch;
            a->readIndex = lyra_deckaudio_load(&page->write_index);
            a->resamplerRate = 0;
            lyra_deckaudio_add(&shm->epoch, 1);
        }
        if (rate != a->resamplerRate && rate >= 8000 && rate <= 384000) {
            a->resamplerRate = rate;
            a->resampler.reset(static_cast<double>(rate), LYRA_DECKAUDIO_SAMPLE_RATE);
            lyra_deckaudio_store(&shm->source_rate, rate);
        }
        if (mode == LYRA_DECKAUDIO_MODE_INPAGE && rate >= 8000) {
            for (int guardCount = 0; guardCount < 64; guardCount++) {
                int overrun = 0;
                uint32_t n = lyra_deckaudio_read(page, &a->readIndex, a->chunk.data(), 4096, &overrun);
                if (overrun) {
                    a->overruns++;
                    lyra_deckaudio_add(&shm->dropped, 1);
                    a->resampler.reset(static_cast<double>(rate), LYRA_DECKAUDIO_SAMPLE_RATE);
                }
                if (n == 0) break;
                a->framesIn += n;
                if (a->resampler.active()) {
                    a->resampled.clear();
                    a->resampler.process(a->chunk.data(), n, a->resampled);
                    size_t outFrames = a->resampled.size() / 2;
                    if (outFrames > 0) {
                        lyra_deckaudio_write(shm, a->resampled.data(), static_cast<uint32_t>(outFrames));
                        a->framesOut += outFrames;
                    }
                } else {
                    lyra_deckaudio_write(shm, a->chunk.data(), n);
                    a->framesOut += n;
                }
            }
        } else {
            // Not tapping: keep the position at the newest data so a later switch starts fresh.
            a->readIndex = lyra_deckaudio_load(&page->write_index);
        }
    } else {
        a->pageAttached = 0;
        a->havePage = false;
        a->pageRate = 0;
    }
    a->pageMode = mode;
    a->pageDetail = detail;
    a->tapSources = tapSources;
    lyra_deckaudio_store(&shm->detail, detail);
    lyra_deckaudio_store(&shm->tap_sources, tapSources);
    lyra_deckaudio_store(&shm->mode, mode);   // last: the frames of this tick are already published
}

DWORD WINAPI drainThread(LPVOID param) {
    auto *a = static_cast<LyraDeckAudio *>(param);
    HANDLE timer = CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    if (!timer) timer = CreateWaitableTimerExW(nullptr, nullptr, 0, TIMER_ALL_ACCESS);
    if (timer) {
        LARGE_INTEGER due;
        due.QuadPart = -10000LL * 5;
        SetWaitableTimer(timer, &due, 5, nullptr, nullptr, FALSE);
    }
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL);
    HANDLE handles[2] = {a->stopEvent, timer};
    while (!a->stop.load()) {
        DWORD w = timer ? WaitForMultipleObjects(2, handles, FALSE, 1000) : WaitForSingleObject(a->stopEvent, 5);
        if (w == WAIT_OBJECT_0) break;
        drainOnce(a);
    }
    if (timer) CloseHandle(timer);
    return 0;
}

}  // namespace

extern "C" {

LyraDeckAudio *lyra_deckaudio_create(char deck, uint32_t app_pid, int32_t *error_out) {
    auto *a = new LyraDeckAudio();
    a->deck = (deck == 'B' || deck == 'b') ? 'B' : 'A';
    char name[128];
    snprintf(name, sizeof(name), LYRA_DECKAUDIO_NAME_FORMAT, a->deck, app_pid);
    a->name = name;

    SECURITY_ATTRIBUTES sa{};
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!currentUserSecurity(&sa, &descriptor)) {
        if (error_out) *error_out = static_cast<int32_t>(GetLastError());
        delete a;
        return nullptr;
    }
    size_t bytes = LYRA_DECKAUDIO_SHM_BYTES(LYRA_DECKAUDIO_SHM_FRAMES);
    a->mapping = CreateFileMappingW(INVALID_HANDLE_VALUE, &sa, PAGE_READWRITE, 0, static_cast<DWORD>(bytes), widen(name).c_str());
    DWORD createError = GetLastError();
    LocalFree(descriptor);
    if (!a->mapping) {
        if (error_out) *error_out = static_cast<int32_t>(createError);
        delete a;
        return nullptr;
    }
    a->shm = static_cast<lyra_deckaudio_header *>(MapViewOfFile(a->mapping, FILE_MAP_ALL_ACCESS, 0, 0, bytes));
    if (!a->shm) {
        if (error_out) *error_out = static_cast<int32_t>(GetLastError());
        CloseHandle(a->mapping);
        delete a;
        return nullptr;
    }
    if (createError == ERROR_ALREADY_EXISTS && lyra_deckaudio_header_valid(a->shm, bytes)) {
        // A previous helper for this deck left it (the app's reader still holds it open): take it over and
        // tell the reader the stream restarted.
        lyra_deckaudio_store(&a->shm->mode, LYRA_DECKAUDIO_MODE_NONE);
        lyra_deckaudio_store(&a->shm->flags, 0);
        lyra_deckaudio_store(&a->shm->writer_pid, GetCurrentProcessId());
        lyra_deckaudio_add(&a->shm->epoch, 1);
    } else {
        lyra_deckaudio_header_init(a->shm, LYRA_DECKAUDIO_SHM_FRAMES, LYRA_DECKAUDIO_SAMPLE_RATE, GetCurrentProcessId());
    }
    a->stopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    a->thread = CreateThread(nullptr, 0, drainThread, a, 0, nullptr);
    if (!a->thread || !a->stopEvent) {
        if (error_out) *error_out = static_cast<int32_t>(GetLastError());
        lyra_deckaudio_destroy(a);
        return nullptr;
    }
    if (error_out) *error_out = 0;
    return a;
}

void lyra_deckaudio_destroy(LyraDeckAudio *a) {
    if (!a) return;
    a->stop = true;
    if (a->stopEvent) SetEvent(a->stopEvent);
    if (a->thread) {
        WaitForSingleObject(a->thread, 5000);
        CloseHandle(a->thread);
    }
    if (a->stopEvent) CloseHandle(a->stopEvent);
    if (a->shm) {
        lyra_deckaudio_store(&a->shm->mode, LYRA_DECKAUDIO_MODE_NONE);
        lyra_deckaudio_store(&a->shm->flags, 0);
        UnmapViewOfFile(a->shm);
    }
    if (a->mapping) CloseHandle(a->mapping);
    delete a;
}

void lyra_deckaudio_set_playing(LyraDeckAudio *a, int32_t playing) {
    if (!a) return;
    uint32_t f = a->flags.load();
    while (!a->flags.compare_exchange_weak(f, playing ? (f | LYRA_DECKAUDIO_FLAG_PLAYING) : (f & ~LYRA_DECKAUDIO_FLAG_PLAYING))) {}
}

void lyra_deckaudio_set_direct_routed(LyraDeckAudio *a, int32_t routed) {
    if (!a) return;
    uint32_t f = a->flags.load();
    while (!a->flags.compare_exchange_weak(f, routed ? (f | LYRA_DECKAUDIO_FLAG_DIRECT_ROUTED) : (f & ~LYRA_DECKAUDIO_FLAG_DIRECT_ROUTED))) {}
}

void lyra_deckaudio_info(LyraDeckAudio *a, LyraDeckAudioInfo *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (!a) return;
    out->page_attached = a->pageAttached.load();
    out->page_mode = a->pageMode.load();
    out->page_detail = a->pageDetail.load();
    out->page_sample_rate = a->pageRate.load();
    out->tap_sources = a->tapSources.load();
    out->frames_in = a->framesIn.load();
    out->frames_out = a->framesOut.load();
    out->overruns = a->overruns.load();
    out->blocks = a->pageBlocks.load();
}

const char *lyra_deckaudio_mapping_name_of(LyraDeckAudio *a) {
    return a ? a->name.c_str() : "";
}

uint64_t lyra_deckaudio_page_bytes(void) {
    return LYRA_DECKAUDIO_SHM_BYTES(LYRA_DECKAUDIO_PAGE_FRAMES);
}

void lyra_deckaudio_attach_page(LyraDeckAudio *a, void *buffer, uint64_t bytes) {
    if (!a) return;
    std::lock_guard<std::mutex> guard(a->pageLock);
    if (!buffer || bytes < LYRA_DECKAUDIO_SHM_BYTES(LYRA_DECKAUDIO_PAGE_FRAMES)) {
        a->page = nullptr;
        a->pageBytes = 0;
        a->havePage = false;
        return;
    }
    auto *header = static_cast<lyra_deckaudio_header *>(buffer);
    lyra_deckaudio_header_init(header, LYRA_DECKAUDIO_PAGE_FRAMES, 0, GetCurrentProcessId());
    a->page = header;
    a->pageBytes = bytes;
    a->havePage = false;
}

void lyra_deckaudio_page_reset(LyraDeckAudio *a) {
    if (!a) return;
    std::lock_guard<std::mutex> guard(a->pageLock);
    if (!a->page) return;
    lyra_deckaudio_store(&a->page->attach, 0);
    lyra_deckaudio_store(&a->page->mode, LYRA_DECKAUDIO_MODE_NONE);
    lyra_deckaudio_store(&a->page->detail, 0);
    lyra_deckaudio_store(&a->page->tap_sources, 0);
    lyra_deckaudio_add(&a->page->epoch, 1);
    a->havePage = false;
}

const char *lyra_deckaudio_layout_json(void) {
    static std::string json;
    if (json.empty()) {
        char text[1024];
        snprintf(text, sizeof(text),
                 "{\"hdr\":%u,\"cap\":%u,\"rate\":%u,\"magic\":%u,"
                 "\"off\":{\"magic\":%u,\"capacity\":%u,\"sampleRate\":%u,\"mode\":%u,\"epoch\":%u,\"flags\":%u,"
                 "\"writeIndex\":%u,\"heartbeat\":%u,\"dropped\":%u,\"attach\":%u,\"detail\":%u,\"blocks\":%u,\"sources\":%u},"
                 "\"mode\":{\"none\":%u,\"inpage\":%u,\"drm\":%u,\"unavailable\":%u},"
                 "\"detail\":{\"none\":%u,\"mediakeys\":%u,\"silent\":%u,\"cors\":%u,\"noworklet\":%u,\"tapoff\":%u}}",
                 LYRA_DECKAUDIO_HEADER_BYTES, LYRA_DECKAUDIO_PAGE_FRAMES, LYRA_DECKAUDIO_SAMPLE_RATE, LYRA_DECKAUDIO_MAGIC,
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, magic)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, capacity_frames)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, sample_rate)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, mode)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, epoch)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, flags)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, write_index)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, heartbeat)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, dropped)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, attach)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, detail)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, tap_blocks)),
                 static_cast<unsigned>(offsetof(lyra_deckaudio_header, tap_sources)),
                 LYRA_DECKAUDIO_MODE_NONE, LYRA_DECKAUDIO_MODE_INPAGE, LYRA_DECKAUDIO_MODE_DRM, LYRA_DECKAUDIO_MODE_UNAVAILABLE,
                 LYRA_DECKAUDIO_DETAIL_NONE, LYRA_DECKAUDIO_DETAIL_MEDIAKEYS, LYRA_DECKAUDIO_DETAIL_SILENT_TAP,
                 LYRA_DECKAUDIO_DETAIL_CROSS_ORIGIN, LYRA_DECKAUDIO_DETAIL_NO_WORKLET, LYRA_DECKAUDIO_DETAIL_TAP_OFF);
        json = text;
    }
    return json.c_str();
}

}  // extern "C"

// MARK: - Render endpoints (direct audio routing)

namespace {

template <class T>
struct Rel {
    T *p = nullptr;
    Rel() = default;
    explicit Rel(T *x) : p(x) {}
    Rel(const Rel &) = delete;
    Rel &operator=(const Rel &) = delete;
    ~Rel() { if (p) p->Release(); }
    T **put() { if (p) { p->Release(); p = nullptr; } return &p; }
    T *operator->() const { return p; }
    explicit operator bool() const { return p != nullptr; }
};

struct ComScope {
    bool entered = false;
    ComScope() {
        HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        entered = SUCCEEDED(hr);   // S_OK or S_FALSE: balanced below; RPC_E_CHANGED_MODE: the thread already has COM
    }
    ~ComScope() { if (entered) CoUninitialize(); }
};

const PROPERTYKEY kFriendlyName = {{0xA45C254E, 0xDF1C, 0x4EFD, {0x80, 0x20, 0x67, 0xD1, 0x46, 0xA8, 0x50, 0xE0}}, 14};

bool makeEnumerator(Rel<IMMDeviceEnumerator> &e) {
    return SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                      reinterpret_cast<void **>(e.put())));
}

std::string deviceId(IMMDevice *device) {
    LPWSTR id = nullptr;
    std::string out;
    if (SUCCEEDED(device->GetId(&id)) && id) out = narrow(id);
    if (id) CoTaskMemFree(id);
    return out;
}

std::string deviceName(IMMDevice *device) {
    Rel<IPropertyStore> store;
    std::string out;
    if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, store.put()))) {
        PROPVARIANT value;
        PropVariantInit(&value);
        if (SUCCEEDED(store->GetValue(kFriendlyName, &value)) && value.vt == VT_LPWSTR && value.pwszVal) out = narrow(value.pwszVal);
        PropVariantClear(&value);
    }
    return out;
}

std::string defaultRenderId(IMMDeviceEnumerator *e) {
    Rel<IMMDevice> device;
    if (FAILED(e->GetDefaultAudioEndpoint(eRender, eConsole, device.put())) || !device) return std::string();
    return deviceId(device.p);
}

std::wstring markerPath(char deck) {
    wchar_t local[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
    std::wstring base = (n > 0 && n < MAX_PATH) ? std::wstring(local) : L".";
    base += L"\\Lyra";
    CreateDirectoryW(base.c_str(), nullptr);
    return base + L"\\EndpointMute-" + std::wstring(1, static_cast<wchar_t>(deck)) + L".txt";
}

struct Marker {
    std::string endpoint;
    int prevMuted = 0;
    bool valid = false;
};

Marker readMarker(char deck) {
    Marker m;
    HANDLE f = CreateFileW(markerPath(deck).c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return m;
    char buf[1024];
    DWORD got = 0;
    ReadFile(f, buf, sizeof(buf) - 1, &got, nullptr);
    CloseHandle(f);
    buf[got] = 0;
    char *nl = strchr(buf, '\n');
    if (!nl) return m;
    *nl = 0;
    m.prevMuted = atoi(buf);
    std::string rest = nl + 1;
    while (!rest.empty() && (rest.back() == '\n' || rest.back() == '\r')) rest.pop_back();
    m.endpoint = rest;
    m.valid = !m.endpoint.empty();
    return m;
}

void writeMarker(char deck, const std::string &endpoint, int prevMuted) {
    HANDLE f = CreateFileW(markerPath(deck).c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return;
    std::string text = std::to_string(prevMuted) + "\n" + endpoint + "\n";
    DWORD wrote = 0;
    WriteFile(f, text.data(), static_cast<DWORD>(text.size()), &wrote, nullptr);
    CloseHandle(f);
}

void deleteMarker(char deck) { DeleteFileW(markerPath(deck).c_str()); }

bool openEndpointVolume(IMMDeviceEnumerator *e, const std::string &id, Rel<IAudioEndpointVolume> &volume) {
    Rel<IMMDevice> device;
    if (FAILED(e->GetDevice(widen(id.c_str()).c_str(), device.put())) || !device) return false;
    return SUCCEEDED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, reinterpret_cast<void **>(volume.put())));
}

bool setEndpointMute(const std::string &id, bool mute, int *previous) {
    Rel<IMMDeviceEnumerator> e;
    if (!makeEnumerator(e)) return false;
    Rel<IAudioEndpointVolume> volume;
    if (!openEndpointVolume(e.p, id, volume)) return false;
    BOOL was = FALSE;
    volume->GetMute(&was);
    if (previous) *previous = was ? 1 : 0;
    return SUCCEEDED(volume->SetMute(mute ? TRUE : FALSE, nullptr));
}

}  // namespace

struct LyraEndpointMute {
    char deck;
    std::string endpoint;
    int prevMuted;
};

extern "C" {

int32_t lyra_route_default_id(char *id, int32_t capacity) {
    ComScope com;
    Rel<IMMDeviceEnumerator> e;
    if (!makeEnumerator(e)) return 0;
    std::string text = defaultRenderId(e.p);
    copyOut(text, id, capacity);
    return static_cast<int32_t>(text.size());
}

int32_t lyra_route_endpoint_count(void) {
    ComScope com;
    Rel<IMMDeviceEnumerator> e;
    if (!makeEnumerator(e)) return -1;
    Rel<IMMDeviceCollection> collection;
    if (FAILED(e->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, collection.put()))) return -1;
    UINT count = 0;
    collection->GetCount(&count);
    return static_cast<int32_t>(count);
}

int32_t lyra_route_pick_secondary(const char *master_id, const char *cue_id, char *id, int32_t id_capacity, char *name,
                                  int32_t name_capacity) {
    ComScope com;
    Rel<IMMDeviceEnumerator> e;
    if (!makeEnumerator(e)) return -1;
    std::string master = (master_id && *master_id) ? master_id : defaultRenderId(e.p);
    std::string cue = (cue_id && *cue_id) ? cue_id : std::string();
    Rel<IMMDeviceCollection> collection;
    if (FAILED(e->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, collection.put()))) return -1;
    UINT count = 0;
    collection->GetCount(&count);
    for (UINT i = 0; i < count; i++) {
        Rel<IMMDevice> device;
        if (FAILED(collection->Item(i, device.put())) || !device) continue;
        std::string candidate = deviceId(device.p);
        if (candidate.empty() || candidate == master || (!cue.empty() && candidate == cue)) continue;
        copyOut(candidate, id, id_capacity);
        copyOut(deviceName(device.p), name, name_capacity);
        return 1;
    }
    return 0;
}

LyraEndpointMute *lyra_endpoint_mute_begin(char deck, const char *endpoint_id, const char *master_id, const char *cue_id) {
    if (!endpoint_id || !*endpoint_id) return nullptr;
    ComScope com;
    Rel<IMMDeviceEnumerator> e;
    if (!makeEnumerator(e)) return nullptr;
    std::string target = endpoint_id;
    std::string master = (master_id && *master_id) ? master_id : defaultRenderId(e.p);
    // Never the endpoint Lyra's master (or cue) plays on.
    if (target == master) return nullptr;
    if (cue_id && *cue_id && target == cue_id) return nullptr;
    // Even with an explicit master, never the default endpoint when nothing says Lyra is not using it.
    if (!(master_id && *master_id) && target == defaultRenderId(e.p)) return nullptr;

    Rel<IAudioEndpointVolume> volume;
    if (!openEndpointVolume(e.p, target, volume)) return nullptr;
    BOOL was = FALSE;
    volume->GetMute(&was);
    int prev = was ? 1 : 0;
    // The other deck may already hold this endpoint muted: keep its record of the true original state.
    char other = (deck == 'A') ? 'B' : 'A';
    Marker otherMarker = readMarker(other);
    if (otherMarker.valid && otherMarker.endpoint == target) prev = otherMarker.prevMuted;
    writeMarker(deck, target, prev);   // before the mute: a crash after it must be recoverable
    if (FAILED(volume->SetMute(TRUE, nullptr))) {
        deleteMarker(deck);
        return nullptr;
    }
    auto *m = new LyraEndpointMute();
    m->deck = deck;
    m->endpoint = target;
    m->prevMuted = prev;
    return m;
}

void lyra_endpoint_mute_end(LyraEndpointMute *m) {
    if (!m) return;
    ComScope com;
    char other = (m->deck == 'A') ? 'B' : 'A';
    Marker otherMarker = readMarker(other);
    deleteMarker(m->deck);
    // The other deck still has this endpoint muted: leave the restore to it (it recorded the true original).
    if (!(otherMarker.valid && otherMarker.endpoint == m->endpoint)) setEndpointMute(m->endpoint, m->prevMuted != 0, nullptr);
    delete m;
}

void lyra_route_recover(char deck) {
    Marker marker = readMarker(deck);
    if (!marker.valid) return;
    ComScope com;
    char other = (deck == 'A') ? 'B' : 'A';
    Marker otherMarker = readMarker(other);
    deleteMarker(deck);
    if (!(otherMarker.valid && otherMarker.endpoint == marker.endpoint)) setEndpointMute(marker.endpoint, marker.prevMuted != 0, nullptr);
}

}  // extern "C"
