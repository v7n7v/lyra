// Lyra for Windows, streaming helper: the page-ring drain thread, the cross-process ring, and the crash recovery
// of an endpoint an older build muted. See include/lyra_deckaudio.h and Windows/Sources/CLyraWinAudio/include/lyra_deckaudio_shm.h.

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
    // The page owns the buffer's contents: nothing in it is trusted. The ring capacity is the compile-time page
    // capacity (a page that claims another one is not tapped), and the mapping must hold that many frames.
    if (a->page && a->pageBytes >= LYRA_DECKAUDIO_SHM_BYTES(LYRA_DECKAUDIO_PAGE_FRAMES) &&
        lyra_deckaudio_header_valid(a->page, static_cast<size_t>(a->pageBytes)) &&
        lyra_deckaudio_load(&a->page->capacity_frames) == LYRA_DECKAUDIO_PAGE_FRAMES &&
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
                uint32_t n = lyra_deckaudio_read(page, LYRA_DECKAUDIO_PAGE_FRAMES, &a->readIndex, a->chunk.data(), 4096, &overrun);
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
                        lyra_deckaudio_write(shm, LYRA_DECKAUDIO_SHM_FRAMES, a->resampled.data(), static_cast<uint32_t>(outFrames));
                        a->framesOut += outFrames;
                    }
                } else {
                    lyra_deckaudio_write(shm, LYRA_DECKAUDIO_SHM_FRAMES, a->chunk.data(), n);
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

// MARK: - Crash recovery for an endpoint an older build muted
//
// Older builds routed a DRM deck's media element to a second render endpoint and muted that endpoint (an
// IAudioEndpointVolume mute, with a marker file written first). That route is gone (it could not work: WebView2
// denies the media permission, so the page cannot name its outputs), but a build that crashed while it held a
// mute may have left an endpoint muted for ever. Recovery reads those markers and puts the endpoint back. It only
// ever UNMUTES (a marker whose original state was "muted" is just deleted), so a damaged or forged marker cannot
// mute the default console / multimedia / communications endpoint or any other. It runs under a named mutex, from
// the app at startup and from each helper at start, so two processes never restore the same marker at once.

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

// Holds the recovery mutex for its lifetime (waits up to 3 s; proceeds without it if the wait times out, as a
// stuck holder must not keep an endpoint muted for ever).
struct RecoveryLock {
    HANDLE mutex = nullptr;
    bool held = false;
    RecoveryLock() {
        mutex = CreateMutexW(nullptr, FALSE, L"Local\\Lyra-EndpointMute-Recover");
        if (mutex) {
            DWORD r = WaitForSingleObject(mutex, 3000);
            held = (r == WAIT_OBJECT_0 || r == WAIT_ABANDONED);
        }
    }
    ~RecoveryLock() {
        if (mutex) { if (held) ReleaseMutex(mutex); CloseHandle(mutex); }
    }
};

std::wstring markerPath(char deck) {
    wchar_t local[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
    std::wstring base = (n > 0 && n < MAX_PATH) ? std::wstring(local) : L".";
    base += L"\\Lyra";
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

void deleteMarker(char deck) { DeleteFileW(markerPath(deck).c_str()); }

// Unmutes `id` (never mutes anything).
void unmuteEndpoint(const std::string &id) {
    Rel<IMMDeviceEnumerator> e;
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                reinterpret_cast<void **>(e.put())))) return;
    Rel<IMMDevice> device;
    if (FAILED(e->GetDevice(widen(id.c_str()).c_str(), device.put())) || !device) return;
    Rel<IAudioEndpointVolume> volume;
    if (FAILED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, reinterpret_cast<void **>(volume.put())))) return;
    volume->SetMute(FALSE, nullptr);
}

void recoverLocked(char deck) {
    Marker marker = readMarker(deck);
    if (!marker.valid) return;
    deleteMarker(deck);
    // Only an endpoint the user had not muted themselves goes back to unmuted.
    if (marker.prevMuted == 0) unmuteEndpoint(marker.endpoint);
}

}  // namespace

extern "C" {

void lyra_route_recover(char deck) {
    if (deck != 'A' && deck != 'B') return;
    RecoveryLock lock;
    ComScope com;
    recoverLocked(deck);
}

void lyra_route_recover_all(void) {
    RecoveryLock lock;
    ComScope com;
    recoverLocked('A');
    recoverLocked('B');
}

}  // extern "C"
