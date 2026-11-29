// Windows per-process loopback capture (Windows 10 2004+): the audio a process (tree) renders, tapped before
// it reaches the endpoint mix. The Windows equivalent of the Mac CoreAudio process tap. See lyra_winaudio.h.
#include "lyra_internal.h"
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <avrt.h>
#include <string.h>
#include <stdlib.h>

// Spelled out locally (the toolchain's headers may predate them and IID_* externs do not link).
LY_GUID(LY_IID_IActivateAudioInterfaceCompletionHandler, 0x41D949AB, 0x9862, 0x444A, 0x80, 0xF6, 0xC2, 0x61, 0x33, 0x4D, 0xA5, 0xEB);
LY_GUID(LY_IID_IAgileObject, 0x94EA2B94, 0xE9CC, 0x49E0, 0xC0, 0xFF, 0xEE, 0x64, 0xCA, 0x8F, 0x5B, 0x90);
LY_GUID(LY_IID_IUnknown_, 0x00000000, 0x0000, 0x0000, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46);
LY_GUID(LY_IID_IAudioCaptureClient, 0xC8ADBD64, 0xE71E, 0x48A0, 0xA4, 0xDE, 0x18, 0x5C, 0x39, 0x5C, 0xD3, 0x17);

#define LY_E_DEVICE_INVALIDATED ((HRESULT)0x88890004L)
#define LY_E_RESOURCES_INVALIDATED ((HRESULT)0x88890026L)

#define LY_ACTIVATION_TIMEOUT_MS 8000
#define LY_ZERO_FRAMES 4096

// AUDIOCLIENT_ACTIVATION_PARAMS and friends (audioclientactivationparams.h), layout-compatible.
typedef struct {
    DWORD ActivationType;        // 1 = AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK
    DWORD TargetProcessId;
    DWORD ProcessLoopbackMode;   // 0 = INCLUDE_TARGET_PROCESS_TREE, 1 = EXCLUDE_TARGET_PROCESS_TREE
} ly_activation_params;

static const WCHAR LY_VAD_PROCESS_LOOPBACK[] = L"VAD\\Process_Loopback";

// MARK: - Completion handler (an agile COM object implemented in C)

typedef struct {
    IActivateAudioInterfaceCompletionHandler iface; // must be first
    volatile LONG refs;
    HANDLE done;
} ly_handler;

static HRESULT STDMETHODCALLTYPE h_query(IActivateAudioInterfaceCompletionHandler *self, REFIID riid, void **out) {
    if (!out) return E_POINTER;
    if (IsEqualIID(riid, &LY_IID_IUnknown_) || IsEqualIID(riid, &LY_IID_IActivateAudioInterfaceCompletionHandler) ||
        IsEqualIID(riid, &LY_IID_IAgileObject)) {
        *out = self;
        InterlockedIncrement(&((ly_handler *)self)->refs);
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE h_addref(IActivateAudioInterfaceCompletionHandler *self) {
    return (ULONG)InterlockedIncrement(&((ly_handler *)self)->refs);
}

static ULONG STDMETHODCALLTYPE h_release(IActivateAudioInterfaceCompletionHandler *self) {
    ly_handler *h = (ly_handler *)self;
    LONG n = InterlockedDecrement(&h->refs);
    if (n == 0) {
        CloseHandle(h->done);
        free(h);
    }
    return (ULONG)n;
}

static HRESULT STDMETHODCALLTYPE h_completed(IActivateAudioInterfaceCompletionHandler *self,
                                             IActivateAudioInterfaceAsyncOperation *op) {
    (void)op;
    SetEvent(((ly_handler *)self)->done);
    return S_OK;
}

static IActivateAudioInterfaceCompletionHandlerVtbl g_handler_vtbl = {
    h_query, h_addref, h_release, h_completed
};

// MARK: - Capture object

struct lyra_loopback {
    IAudioClient *client;
    IAudioCaptureClient *capture;
    HANDLE buffer_event;
    HANDLE stop_event;
    HANDLE thread;
    DWORD thread_id;
    lyra_capture_fn callback;
    lyra_event_fn event;
    void *context;
    float *zeros;                 // LY_ZERO_FRAMES of silence for SILENT packets (no allocation on the thread)
    volatile LONG stop_requested;
    volatile LONG free_on_exit;
    volatile LONG64 frames;
    volatile LONG64 discontinuities;
    volatile LONG64 packets;
    volatile LONG max_packet;
    volatile LONG silent_packets;
    ly_muter *muter;              // mutes the target's own sessions while it is captured (NULL: endpoint capture)
    int polling;                  // endpoint capture: no event callback (loopback streams raise none when silent)
};

static void free_loopback(lyra_loopback *l) {
    ly_muter_stop(l->muter);
    if (l->capture) IAudioCaptureClient_Release(l->capture);
    if (l->client) IAudioClient_Release(l->client);
    if (l->buffer_event) CloseHandle(l->buffer_event);
    if (l->stop_event) CloseHandle(l->stop_event);
    free(l->zeros);
    free(l);
}

// Drains every pending packet. Returns a failing HRESULT when the stream died.
static HRESULT drain(lyra_loopback *l) {
    for (;;) {
        UINT32 next = 0;
        HRESULT hr = IAudioCaptureClient_GetNextPacketSize(l->capture, &next);
        if (FAILED(hr)) return hr;
        if (next == 0) return S_OK;
        BYTE *data = NULL;
        UINT32 frames = 0;
        DWORD flags = 0;
        hr = IAudioCaptureClient_GetBuffer(l->capture, &data, &frames, &flags, NULL, NULL);
        if (hr == AUDCLNT_S_BUFFER_EMPTY) return S_OK;
        if (FAILED(hr)) return hr;
        InterlockedIncrement64(&l->packets);
        if ((LONG)frames > l->max_packet) InterlockedExchange(&l->max_packet, (LONG)frames);
        if (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) InterlockedIncrement64(&l->discontinuities);
        if (frames > 0 && l->callback) {
            if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
                InterlockedIncrement(&l->silent_packets);
                UINT32 left = frames;
                while (left > 0) {
                    UINT32 chunk = left < LY_ZERO_FRAMES ? left : LY_ZERO_FRAMES;
                    l->callback(l->context, l->zeros, chunk);
                    left -= chunk;
                }
            } else {
                l->callback(l->context, (const float *)data, frames);
            }
        }
        InterlockedAdd64(&l->frames, (LONG64)frames);
        IAudioCaptureClient_ReleaseBuffer(l->capture, frames);
        // The callback may have asked to stop / destroy: never touch the callback again then.
        if (InterlockedCompareExchange(&l->stop_requested, 0, 0)) return S_OK;
    }
}

static DWORD WINAPI capture_thread(LPVOID param) {
    lyra_loopback *l = (lyra_loopback *)param;
    int com = ly_com_enter();
    DWORD task_index = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &task_index);
    if (!mmcss) mmcss = AvSetMmThreadCharacteristicsW(L"Capture", &task_index);

    HRESULT loop_hr = S_OK;
    HANDLE handles[2] = { l->buffer_event, l->stop_event };
    for (;;) {
        DWORD w = WaitForMultipleObjects(2, handles, FALSE, l->polling ? 5 : 200);
        if (w == WAIT_OBJECT_0 + 1) break;
        if (w == WAIT_FAILED) { loop_hr = HRESULT_FROM_WIN32(GetLastError()); break; }
        if (InterlockedCompareExchange(&l->stop_requested, 0, 0)) break;
        HRESULT hr = drain(l); // also drains on a timeout: a quiet process may still have a packet pending
        if (FAILED(hr)) { loop_hr = hr; break; }
        if (InterlockedCompareExchange(&l->stop_requested, 0, 0)) break;
    }
    IAudioClient_Stop(l->client);
    ly_muter_stop(l->muter); // the target is audible again once the capture is over
    l->muter = NULL;
    int notify = FAILED(loop_hr) && !InterlockedCompareExchange(&l->stop_requested, 0, 0);
    if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    if (notify && l->event) {
        l->event(l->context, (loop_hr == LY_E_DEVICE_INVALIDATED || loop_hr == LY_E_RESOURCES_INVALIDATED)
                                 ? LYRA_OUTPUT_EVENT_DEVICE_LOST : LYRA_OUTPUT_EVENT_FAILED);
    }
    ly_com_leave(com);
    if (InterlockedCompareExchange(&l->free_on_exit, 0, 0)) {
        if (l->thread) CloseHandle(l->thread);
        l->thread = NULL;
        free_loopback(l);
    }
    return 0;
}

// MARK: - Start / stop

lyra_loopback *lyra_loopback_start(uint32_t pid, int32_t include_tree, lyra_capture_fn cb, lyra_event_fn ev,
                                   void *ctx, int32_t *hr_out) {
    HRESULT hr = S_OK;
    int com = ly_com_enter();
    lyra_loopback *l = NULL;
    ly_handler *handler = NULL;
    IActivateAudioInterfaceAsyncOperation *op = NULL;
    IUnknown *unk = NULL;
    ly_activation_params params;
    PROPVARIANT pv;
    WAVEFORMATEX fmt;
    HRESULT activate_hr = E_FAIL;

    if (pid == 0 || !cb) { hr = E_INVALIDARG; goto fail; }
    // Activation succeeds for a PID that does not exist (and then captures silence for ever), so check that the
    // process is there and still running. A process that cannot be opened (access denied) is assumed alive.
    {
        HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
        if (process) {
            DWORD exit_code = 0;
            BOOL got = GetExitCodeProcess(process, &exit_code);
            CloseHandle(process);
            if (got && exit_code != STILL_ACTIVE) { hr = HRESULT_FROM_WIN32(ERROR_INVALID_PARAMETER); goto fail; }
        } else if (GetLastError() != ERROR_ACCESS_DENIED) {
            hr = HRESULT_FROM_WIN32(ERROR_INVALID_PARAMETER);
            goto fail;
        }
    }
    l = (lyra_loopback *)calloc(1, sizeof(*l));
    handler = (ly_handler *)calloc(1, sizeof(*handler));
    if (!l || !handler) { hr = E_OUTOFMEMORY; goto fail; }
    l->callback = cb; l->event = ev; l->context = ctx;
    l->zeros = (float *)calloc((size_t)LY_ZERO_FRAMES * 2, sizeof(float));
    l->buffer_event = CreateEventW(NULL, FALSE, FALSE, NULL);
    l->stop_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    handler->done = CreateEventW(NULL, TRUE, FALSE, NULL);
    handler->iface.lpVtbl = &g_handler_vtbl;
    handler->refs = 1;
    if (!l->zeros || !l->buffer_event || !l->stop_event || !handler->done) { hr = E_OUTOFMEMORY; goto fail; }

    params.ActivationType = 1;
    params.TargetProcessId = pid;
    params.ProcessLoopbackMode = include_tree ? 0 : 1;
    memset(&pv, 0, sizeof(pv));
    pv.vt = VT_BLOB;
    pv.blob.cbSize = sizeof(params);
    pv.blob.pBlobData = (BYTE *)&params;

    hr = ActivateAudioInterfaceAsync(LY_VAD_PROCESS_LOOPBACK, &LY_IID_IAudioClient, &pv,
                                     (IActivateAudioInterfaceCompletionHandler *)handler, &op);
    if (FAILED(hr)) goto fail;
    if (WaitForSingleObject(handler->done, LY_ACTIVATION_TIMEOUT_MS) != WAIT_OBJECT_0) {
        hr = HRESULT_FROM_WIN32(ERROR_TIMEOUT);
        goto fail;
    }
    hr = IActivateAudioInterfaceAsyncOperation_GetActivateResult(op, &activate_hr, &unk);
    if (SUCCEEDED(hr)) hr = activate_hr;
    if (FAILED(hr)) goto fail;
    if (!unk) { hr = E_NOINTERFACE; goto fail; }
    hr = IUnknown_QueryInterface(unk, &LY_IID_IAudioClient, (void **)&l->client);
    if (FAILED(hr)) goto fail;

    // The client does not support GetMixFormat: supply the format. AUTOCONVERTPCM lets the engine convert
    // whatever the target renders to 48 kHz stereo float.
    memset(&fmt, 0, sizeof(fmt));
    fmt.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
    fmt.nChannels = 2;
    fmt.nSamplesPerSec = 48000;
    fmt.wBitsPerSample = 32;
    fmt.nBlockAlign = 8;
    fmt.nAvgBytesPerSec = 48000 * 8;
    fmt.cbSize = 0;
    hr = IAudioClient_Initialize(l->client, AUDCLNT_SHAREMODE_SHARED,
                                 AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK |
                                 AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                                 0, 0, &fmt, NULL);
    if (FAILED(hr)) goto fail;
    hr = IAudioClient_SetEventHandle(l->client, l->buffer_event);
    if (FAILED(hr)) goto fail;
    hr = IAudioClient_GetService(l->client, &LY_IID_IAudioCaptureClient, (void **)&l->capture);
    if (FAILED(hr)) goto fail;
    // Opt-in diagnostics (off by default): muting the target silences the capture too, see lyra_winaudio.h.
    l->muter = ly_muter_start(pid, include_tree, 0);
    hr = IAudioClient_Start(l->client);
    if (FAILED(hr)) goto fail;
    l->thread = CreateThread(NULL, 0, capture_thread, l, CREATE_SUSPENDED, &l->thread_id);
    if (!l->thread) { hr = HRESULT_FROM_WIN32(GetLastError()); IAudioClient_Stop(l->client); goto fail; }
    ResumeThread(l->thread);

    if (unk) IUnknown_Release(unk);
    if (op) IActivateAudioInterfaceAsyncOperation_Release(op);
    IActivateAudioInterfaceCompletionHandler_Release(&handler->iface);
    ly_com_leave(com);
    if (hr_out) *hr_out = 0;
    return l;

fail:
    if (unk) IUnknown_Release(unk);
    if (op) IActivateAudioInterfaceAsyncOperation_Release(op);
    if (handler) IActivateAudioInterfaceCompletionHandler_Release(&handler->iface);
    if (l) free_loopback(l);
    ly_com_leave(com);
    if (hr_out) *hr_out = (int32_t)(FAILED(hr) ? hr : E_FAIL);
    return NULL;
}

// Standard WASAPI loopback of the default render endpoint: what the speakers play (test / diagnostics).
lyra_loopback *lyra_endpoint_loopback_start(lyra_capture_fn cb, void *ctx, int32_t *hr_out) {
    HRESULT hr = S_OK;
    int com = ly_com_enter();
    lyra_loopback *l = NULL;
    IMMDeviceEnumerator *enumerator = NULL;
    IMMDevice *device = NULL;
    WAVEFORMATEX fmt;

    if (!cb) { hr = E_INVALIDARG; goto fail; }
    l = (lyra_loopback *)calloc(1, sizeof(*l));
    if (!l) { hr = E_OUTOFMEMORY; goto fail; }
    l->callback = cb; l->context = ctx; l->polling = 1;
    l->zeros = (float *)calloc((size_t)LY_ZERO_FRAMES * 2, sizeof(float));
    l->buffer_event = CreateEventW(NULL, FALSE, FALSE, NULL);
    l->stop_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!l->zeros || !l->buffer_event || !l->stop_event) { hr = E_OUTOFMEMORY; goto fail; }
    hr = CoCreateInstance(&LY_CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &LY_IID_IMMDeviceEnumerator, (void **)&enumerator);
    if (FAILED(hr)) goto fail;
    hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(enumerator, eRender, eConsole, &device);
    if (FAILED(hr)) goto fail;
    hr = IMMDevice_Activate(device, &LY_IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&l->client);
    if (FAILED(hr)) goto fail;
    memset(&fmt, 0, sizeof(fmt));
    fmt.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
    fmt.nChannels = 2;
    fmt.nSamplesPerSec = 48000;
    fmt.wBitsPerSample = 32;
    fmt.nBlockAlign = 8;
    fmt.nAvgBytesPerSec = 48000 * 8;
    hr = IAudioClient_Initialize(l->client, AUDCLNT_SHAREMODE_SHARED,
                                 AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                                 AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                                 2000000, 0, &fmt, NULL); // 200 ms buffer, polled every 5 ms
    if (FAILED(hr)) goto fail;
    hr = IAudioClient_GetService(l->client, &LY_IID_IAudioCaptureClient, (void **)&l->capture);
    if (FAILED(hr)) goto fail;
    hr = IAudioClient_Start(l->client);
    if (FAILED(hr)) goto fail;
    l->thread = CreateThread(NULL, 0, capture_thread, l, CREATE_SUSPENDED, &l->thread_id);
    if (!l->thread) { hr = HRESULT_FROM_WIN32(GetLastError()); IAudioClient_Stop(l->client); goto fail; }
    ResumeThread(l->thread);
    IMMDevice_Release(device);
    IMMDeviceEnumerator_Release(enumerator);
    ly_com_leave(com);
    if (hr_out) *hr_out = 0;
    return l;

fail:
    if (device) IMMDevice_Release(device);
    if (enumerator) IMMDeviceEnumerator_Release(enumerator);
    if (l) free_loopback(l);
    ly_com_leave(com);
    if (hr_out) *hr_out = (int32_t)(FAILED(hr) ? hr : E_FAIL);
    return NULL;
}

void lyra_loopback_set_mute_target(lyra_loopback *l, int32_t mute) {
    if (l) ly_muter_set_enabled(l->muter, mute);
}

int32_t lyra_loopback_muted_sessions(lyra_loopback *l) {
    return l ? ly_muter_count(l->muter) : 0;
}

void lyra_loopback_stop(lyra_loopback *l) {
    if (!l) return;
    if (l->thread_id != 0 && GetCurrentThreadId() == l->thread_id) {
        // From inside the capture or event callback: the thread frees the object once the callback returned.
        InterlockedExchange(&l->free_on_exit, 1);
        InterlockedExchange(&l->stop_requested, 1);
        SetEvent(l->stop_event);
        return;
    }
    InterlockedExchange(&l->stop_requested, 1);
    SetEvent(l->stop_event);
    if (l->thread) {
        WaitForSingleObject(l->thread, INFINITE);
        CloseHandle(l->thread);
        l->thread = NULL;
    }
    free_loopback(l);
}

uint64_t lyra_loopback_frames(lyra_loopback *l) {
    return l ? (uint64_t)InterlockedCompareExchange64(&l->frames, 0, 0) : 0;
}
uint64_t lyra_loopback_discontinuities(lyra_loopback *l) {
    return l ? (uint64_t)InterlockedCompareExchange64(&l->discontinuities, 0, 0) : 0;
}
uint64_t lyra_loopback_packets(lyra_loopback *l) {
    return l ? (uint64_t)InterlockedCompareExchange64(&l->packets, 0, 0) : 0;
}
uint32_t lyra_loopback_max_packet_frames(lyra_loopback *l) {
    return l ? (uint32_t)InterlockedCompareExchange(&l->max_packet, 0, 0) : 0;
}
uint64_t lyra_loopback_silent_packets(lyra_loopback *l) {
    return l ? (uint64_t)InterlockedCompareExchange(&l->silent_packets, 0, 0) : 0;
}
