// Windows audio output: WASAPI shared-mode, event-driven rendering with a dedicated MMCSS thread,
// plus render-endpoint enumeration. See lyra_winaudio.h for the contract.
#include "lyra_internal.h"
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <avrt.h>
#include <string.h>
#include <stdlib.h>

#define LYRA_MAX_DEVICES 64
#define LYRA_ID_BYTES 512
#define LYRA_NAME_BYTES 256

#define LY_E_DEVICE_INVALIDATED ((HRESULT)0x88890004L)
#define LY_E_RESOURCES_INVALIDATED ((HRESULT)0x88890026L)
#define LY_E_ENDPOINT_CREATE_FAILED ((HRESULT)0x88890008L)

// MARK: - Shared helpers

static INIT_ONCE g_mta_once = INIT_ONCE_STATIC_INIT;

static BOOL CALLBACK keep_mta_alive(PINIT_ONCE once, PVOID param, PVOID *ctx) {
    (void)once; (void)param; (void)ctx;
    CO_MTA_USAGE_COOKIE cookie;
    CoIncrementMTAUsage(&cookie); // never released: the MTA lives as long as the process
    return TRUE;
}

int ly_com_enter(void) {
    InitOnceExecuteOnce(&g_mta_once, keep_mta_alive, NULL, NULL);
    HRESULT hr = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    return SUCCEEDED(hr) ? 1 : 0; // S_FALSE is balanced too; RPC_E_CHANGED_MODE is not
}

void ly_com_leave(int entered) {
    if (entered) CoUninitialize();
}

void ly_utf8_copy(const wchar_t *wide, char *dst, int32_t capacity) {
    if (!dst || capacity <= 0) return;
    dst[0] = 0;
    if (!wide) return;
    int needed = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
    if (needed <= 0) return;
    if (needed <= capacity) {
        WideCharToMultiByte(CP_UTF8, 0, wide, -1, dst, capacity, NULL, NULL);
        return;
    }
    char *tmp = (char *)malloc((size_t)needed);
    if (!tmp) return;
    WideCharToMultiByte(CP_UTF8, 0, wide, -1, tmp, needed, NULL, NULL);
    int n = capacity - 1;
    while (n > 0 && (((unsigned char)tmp[n]) & 0xC0) == 0x80) n--; // don't cut a multi-byte sequence
    memcpy(dst, tmp, (size_t)n);
    dst[n] = 0;
    free(tmp);
}

static HRESULT create_enumerator(IMMDeviceEnumerator **out) {
    return CoCreateInstance(&LY_CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL,
                            &LY_IID_IMMDeviceEnumerator, (void **)out);
}

// MARK: - Device enumeration

typedef struct {
    char id[LYRA_ID_BYTES];
    char name[LYRA_NAME_BYTES];
    int32_t is_default;
} lyra_device_entry;

static SRWLOCK g_devices_lock = SRWLOCK_INIT;
static lyra_device_entry g_devices[LYRA_MAX_DEVICES];
static int32_t g_device_count = 0;

int32_t lyra_device_count(void) {
    int com = ly_com_enter();
    IMMDeviceEnumerator *enumerator = NULL;
    IMMDeviceCollection *collection = NULL;
    IMMDevice *default_device = NULL;
    LPWSTR default_id = NULL;
    HRESULT hr = create_enumerator(&enumerator);
    UINT count = 0;
    if (SUCCEEDED(hr)) hr = IMMDeviceEnumerator_EnumAudioEndpoints(enumerator, eRender, DEVICE_STATE_ACTIVE, &collection);
    if (SUCCEEDED(hr)) hr = IMMDeviceCollection_GetCount(collection, &count);
    if (SUCCEEDED(hr)) {
        if (SUCCEEDED(IMMDeviceEnumerator_GetDefaultAudioEndpoint(enumerator, eRender, eConsole, &default_device)))
            IMMDevice_GetId(default_device, &default_id);
        lyra_device_entry *fresh = (lyra_device_entry *)calloc(LYRA_MAX_DEVICES, sizeof(lyra_device_entry));
        int32_t n = 0;
        if (!fresh) {
            hr = E_OUTOFMEMORY;
        } else {
            for (UINT i = 0; i < count && n < LYRA_MAX_DEVICES; i++) {
                IMMDevice *device = NULL;
                if (FAILED(IMMDeviceCollection_Item(collection, i, &device))) continue;
                LPWSTR id = NULL;
                if (SUCCEEDED(IMMDevice_GetId(device, &id)) && id) {
                    lyra_device_entry *e = &fresh[n];
                    ly_utf8_copy(id, e->id, LYRA_ID_BYTES);
                    e->is_default = (default_id && wcscmp(id, default_id) == 0) ? 1 : 0;
                    IPropertyStore *store = NULL;
                    if (SUCCEEDED(IMMDevice_OpenPropertyStore(device, STGM_READ, &store))) {
                        PROPVARIANT pv;
                        PropVariantInit(&pv);
                        if (SUCCEEDED(IPropertyStore_GetValue(store, &LY_PKEY_Device_FriendlyName, &pv)) && pv.vt == VT_LPWSTR)
                            ly_utf8_copy(pv.pwszVal, e->name, LYRA_NAME_BYTES);
                        PropVariantClear(&pv);
                        IPropertyStore_Release(store);
                    }
                    CoTaskMemFree(id);
                    n++;
                }
                IMMDevice_Release(device);
            }
            AcquireSRWLockExclusive(&g_devices_lock);
            memcpy(g_devices, fresh, sizeof(lyra_device_entry) * LYRA_MAX_DEVICES);
            g_device_count = n;
            ReleaseSRWLockExclusive(&g_devices_lock);
            free(fresh);
            count = (UINT)n;
        }
    }
    if (default_id) CoTaskMemFree(default_id);
    if (default_device) IMMDevice_Release(default_device);
    if (collection) IMMDeviceCollection_Release(collection);
    if (enumerator) IMMDeviceEnumerator_Release(enumerator);
    ly_com_leave(com);
    return FAILED(hr) ? (int32_t)hr : (int32_t)count;
}

static void copy_truncated(const char *src, char *dst, int32_t capacity) {
    if (!dst || capacity <= 0) return;
    size_t n = strlen(src);
    if (n > (size_t)(capacity - 1)) {
        n = (size_t)(capacity - 1);
        while (n > 0 && (((unsigned char)src[n]) & 0xC0) == 0x80) n--;
    }
    memcpy(dst, src, n);
    dst[n] = 0;
}

int32_t lyra_device_info(int32_t index, char *id_utf8, int32_t id_capacity,
                         char *name_utf8, int32_t name_capacity, int32_t *is_default) {
    int32_t result = -1;
    AcquireSRWLockShared(&g_devices_lock);
    if (index >= 0 && index < g_device_count) {
        const lyra_device_entry *e = &g_devices[index];
        copy_truncated(e->id, id_utf8, id_capacity);
        copy_truncated(e->name, name_utf8, name_capacity);
        if (is_default) *is_default = e->is_default;
        result = 0;
    }
    ReleaseSRWLockShared(&g_devices_lock);
    return result;
}

// MARK: - Output stream

struct lyra_output {
    IMMDevice *device;
    IAudioClient *client;
    IAudioRenderClient *render_client;
    HANDLE buffer_event;   // signalled by the endpoint every period
    HANDLE stop_event;     // manual-reset, signalled by lyra_output_stop
    HANDLE started_event;  // signalled by the stream thread once Start succeeded or failed
    HANDLE thread;
    volatile DWORD thread_id;
    SRWLOCK control_lock;  // serialises start / stop

    uint32_t sample_rate;
    uint32_t period_frames;
    uint32_t buffer_frames;
    uint32_t mix_channels;  // channels in the endpoint's stream format
    int direct;             // 1: the endpoint buffer is stereo float, render straight into it
    float *scratch;         // stereo scratch (buffer_frames * 2) when !direct
    int used_client3;

    lyra_render_fn render;
    lyra_event_fn event;
    void *context;

    volatile LONG64 underruns;
    volatile LONG64 rendered;
    volatile LONG running;     // 1 while the stream thread is in its loop
    volatile LONG stop_requested;
    HRESULT start_hr;
    HRESULT exit_hr;           // why the loop ended on its own (S_OK for a requested stop)
};

static int is_float32(const WAVEFORMATEX *wf) {
    if (wf->wBitsPerSample != 32) return 0;
    if (wf->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) return 1;
    if (wf->wFormatTag == WAVE_FORMAT_EXTENSIBLE && wf->cbSize >= 22)
        return memcmp(&((const WAVEFORMATEXTENSIBLE *)wf)->SubFormat, &LY_SUBTYPE_IEEE_FLOAT, sizeof(GUID)) == 0;
    return 0;
}

static void release_stream_objects(lyra_output *o) {
    if (o->render_client) { IAudioRenderClient_Release(o->render_client); o->render_client = NULL; }
    if (o->client) { IAudioClient_Release(o->client); o->client = NULL; }
}

static HRESULT activate_client(lyra_output *o) {
    release_stream_objects(o);
    return IMMDevice_Activate(o->device, &LY_IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&o->client);
}

// Tries the IAudioClient3 low-latency shared stream. Needs the mix format to be float32 at the
// requested rate; the render callback still gets stereo, the layer maps it onto the mix channels.
static HRESULT init_client3(lyra_output *o, uint32_t hint) {
    WAVEFORMATEX *mix = NULL;
    IAudioClient3 *c3 = NULL;
    HRESULT hr = IAudioClient_GetMixFormat(o->client, &mix);
    if (FAILED(hr)) return hr;
    if (!is_float32(mix) || mix->nSamplesPerSec != o->sample_rate || mix->nChannels < 1) {
        CoTaskMemFree(mix);
        return E_NOTIMPL;
    }
    hr = IAudioClient_QueryInterface(o->client, &LY_IID_IAudioClient3, (void **)&c3);
    if (SUCCEEDED(hr)) {
        UINT32 def = 0, fund = 0, minp = 0, maxp = 0;
        hr = IAudioClient3_GetSharedModeEnginePeriod(c3, mix, &def, &fund, &minp, &maxp);
        if (SUCCEEDED(hr)) {
            UINT32 period = def;
            if (hint > 0 && fund > 0) {
                if (hint <= minp) period = minp;
                else if (hint >= maxp) period = maxp;
                else {
                    UINT32 steps = (hint - minp + fund / 2) / fund;
                    period = minp + steps * fund;
                    if (period > maxp) period = maxp;
                }
            } else if (hint > 0) {
                period = hint < minp ? minp : (hint > maxp ? maxp : hint);
            }
            hr = IAudioClient3_InitializeSharedAudioStream(c3, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, period, mix, NULL);
            if (SUCCEEDED(hr)) {
                UINT32 actual = period;
                WAVEFORMATEX *cur = NULL;
                UINT32 cur_period = 0;
                if (SUCCEEDED(IAudioClient3_GetCurrentSharedModeEnginePeriod(c3, &cur, &cur_period)) && cur_period > 0)
                    actual = cur_period;
                if (cur) CoTaskMemFree(cur);
                o->period_frames = actual;
                o->mix_channels = mix->nChannels;
                o->direct = (mix->nChannels == 2);
                o->used_client3 = 1;
            }
        }
        IAudioClient3_Release(c3);
    }
    CoTaskMemFree(mix);
    return hr;
}

// Fallback: IAudioClient with our own stereo float format; the audio engine converts to the mix
// format (rate and channel layout) behind the scenes.
static HRESULT init_fallback(lyra_output *o, uint32_t hint) {
    WAVEFORMATEXTENSIBLE wf;
    memset(&wf, 0, sizeof(wf));
    wf.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
    wf.Format.nChannels = 2;
    wf.Format.nSamplesPerSec = o->sample_rate;
    wf.Format.wBitsPerSample = 32;
    wf.Format.nBlockAlign = 8;
    wf.Format.nAvgBytesPerSec = o->sample_rate * 8;
    wf.Format.cbSize = 22;
    wf.Samples.wValidBitsPerSample = 32;
    wf.dwChannelMask = SPEAKER_FRONT_LEFT | SPEAKER_FRONT_RIGHT;
    wf.SubFormat = LY_SUBTYPE_IEEE_FLOAT;
    uint32_t frames = hint > 0 ? hint : o->sample_rate / 100;
    if (frames < o->sample_rate / 100) frames = o->sample_rate / 100; // 10 ms minimum
    REFERENCE_TIME duration = (REFERENCE_TIME)(((double)frames * 10000000.0) / (double)o->sample_rate + 0.5);
    HRESULT hr = IAudioClient_Initialize(o->client, AUDCLNT_SHAREMODE_SHARED,
                                         AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                                         AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                                         duration, 0, &wf.Format, NULL);
    if (FAILED(hr)) return hr;
    REFERENCE_TIME def = 0, minimum = 0;
    uint32_t period = frames;
    if (SUCCEEDED(IAudioClient_GetDevicePeriod(o->client, &def, &minimum)) && def > 0)
        period = (uint32_t)(((double)def * (double)o->sample_rate) / 10000000.0 + 0.5);
    o->period_frames = period;
    o->mix_channels = 2;
    o->direct = 1;
    return S_OK;
}

lyra_output *lyra_output_create(const char *device_id_utf8, uint32_t sample_rate,
                                uint32_t period_frames_hint, lyra_render_fn render,
                                lyra_event_fn event, void *context, int32_t *hr_out) {
    if (hr_out) *hr_out = S_OK;
    if (sample_rate == 0) {
        if (hr_out) *hr_out = E_INVALIDARG;
        return NULL;
    }
    int com = ly_com_enter();
    lyra_output *o = (lyra_output *)calloc(1, sizeof(lyra_output));
    IMMDeviceEnumerator *enumerator = NULL;
    HRESULT hr = o ? S_OK : E_OUTOFMEMORY;
    if (o) {
        InitializeSRWLock(&o->control_lock);
        o->sample_rate = sample_rate;
        o->render = render;
        o->event = event;
        o->context = context;
        o->buffer_event = CreateEventW(NULL, FALSE, FALSE, NULL);
        o->stop_event = CreateEventW(NULL, TRUE, FALSE, NULL);
        o->started_event = CreateEventW(NULL, FALSE, FALSE, NULL);
        if (!o->buffer_event || !o->stop_event || !o->started_event) hr = HRESULT_FROM_WIN32(GetLastError());
    }
    if (SUCCEEDED(hr)) hr = create_enumerator(&enumerator);
    if (SUCCEEDED(hr)) {
        if (device_id_utf8 && device_id_utf8[0]) {
            int n = MultiByteToWideChar(CP_UTF8, 0, device_id_utf8, -1, NULL, 0);
            wchar_t *wide = n > 0 ? (wchar_t *)malloc((size_t)n * sizeof(wchar_t)) : NULL;
            if (!wide) hr = E_INVALIDARG;
            else {
                MultiByteToWideChar(CP_UTF8, 0, device_id_utf8, -1, wide, n);
                hr = IMMDeviceEnumerator_GetDevice(enumerator, wide, &o->device);
                free(wide);
            }
        } else {
            hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(enumerator, eRender, eConsole, &o->device);
        }
    }
    if (SUCCEEDED(hr)) hr = activate_client(o);
    if (SUCCEEDED(hr)) {
        // LYRA_WASAPI_FORCE_LEGACY=1 skips IAudioClient3 (to exercise the fallback path).
        char force[8];
        int legacy = GetEnvironmentVariableA("LYRA_WASAPI_FORCE_LEGACY", force, sizeof(force)) > 0 && force[0] == '1';
        HRESULT hr3 = legacy ? E_NOTIMPL : init_client3(o, period_frames_hint);
        if (FAILED(hr3)) {
            // A failed Initialize leaves the client unusable, so start over on a fresh one.
            hr = activate_client(o);
            if (SUCCEEDED(hr)) hr = init_fallback(o, period_frames_hint);
        }
    }
    if (SUCCEEDED(hr)) hr = IAudioClient_GetBufferSize(o->client, &o->buffer_frames);
    if (SUCCEEDED(hr)) hr = IAudioClient_SetEventHandle(o->client, o->buffer_event);
    if (SUCCEEDED(hr)) hr = IAudioClient_GetService(o->client, &LY_IID_IAudioRenderClient, (void **)&o->render_client);
    if (SUCCEEDED(hr) && !o->direct) {
        o->scratch = (float *)calloc((size_t)o->buffer_frames * 2, sizeof(float));
        if (!o->scratch) hr = E_OUTOFMEMORY;
    }
    if (enumerator) IMMDeviceEnumerator_Release(enumerator);
    if (FAILED(hr)) {
        if (hr_out) *hr_out = hr;
        lyra_output_destroy(o);
        ly_com_leave(com);
        return NULL;
    }
    ly_com_leave(com);
    return o;
}

static HRESULT fill_frames(lyra_output *o, UINT32 frames) {
    BYTE *data = NULL;
    HRESULT hr = IAudioRenderClient_GetBuffer(o->render_client, frames, &data);
    if (FAILED(hr)) return hr;
    DWORD flags = 0;
    if (!o->render) {
        flags = AUDCLNT_BUFFERFLAGS_SILENT;
    } else if (o->direct) {
        o->render(o->context, (float *)data, frames);
    } else {
        o->render(o->context, o->scratch, frames);
        float *dst = (float *)data;
        uint32_t ch = o->mix_channels;
        const float *src = o->scratch;
        if (ch == 1) {
            for (UINT32 i = 0; i < frames; i++) dst[i] = 0.5f * (src[2 * i] + src[2 * i + 1]);
        } else {
            for (UINT32 i = 0; i < frames; i++) {
                float *d = dst + (size_t)i * ch;
                d[0] = src[2 * i];
                d[1] = src[2 * i + 1];
                for (uint32_t c = 2; c < ch; c++) d[c] = 0.0f;
            }
        }
    }
    hr = IAudioRenderClient_ReleaseBuffer(o->render_client, frames, flags);
    if (SUCCEEDED(hr)) InterlockedExchangeAdd64(&o->rendered, (LONG64)frames);
    return hr;
}

static DWORD WINAPI stream_thread(LPVOID param) {
    lyra_output *o = (lyra_output *)param;
    int com = ly_com_enter();
    DWORD task_index = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &task_index);
    HRESULT hr = fill_frames(o, o->buffer_frames); // pre-fill the whole endpoint buffer
    int started = 0;
    if (SUCCEEDED(hr)) {
        hr = IAudioClient_Start(o->client);
        started = SUCCEEDED(hr);
    }
    o->start_hr = hr;
    if (started) InterlockedExchange(&o->running, 1);
    SetEvent(o->started_event);

    HRESULT loop_hr = S_OK;
    if (started) {
        HANDLE handles[2] = { o->buffer_event, o->stop_event };
        int first_wake = 1;
        for (;;) {
            DWORD w = WaitForMultipleObjects(2, handles, FALSE, 200);
            if (w == WAIT_OBJECT_0 + 1) break;
            if (w == WAIT_FAILED) { loop_hr = HRESULT_FROM_WIN32(GetLastError()); break; }
            UINT32 padding = 0;
            hr = IAudioClient_GetCurrentPadding(o->client, &padding);
            if (FAILED(hr)) { loop_hr = hr; break; }
            // The buffer ran dry before we woke (the first wake-up after Start is not counted).
            if (padding == 0 && !first_wake) InterlockedIncrement64(&o->underruns);
            first_wake = 0;
            UINT32 avail = o->buffer_frames > padding ? o->buffer_frames - padding : 0;
            if (avail == 0) continue;
            hr = fill_frames(o, avail);
            if (FAILED(hr)) { loop_hr = hr; break; }
        }
        IAudioClient_Stop(o->client);
        InterlockedExchange(&o->running, 0);
    }
    o->exit_hr = loop_hr;
    int notify = FAILED(loop_hr) && !InterlockedCompareExchange(&o->stop_requested, 0, 0);
    if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    if (notify && o->event) {
        o->event(o->context, (loop_hr == LY_E_DEVICE_INVALIDATED || loop_hr == LY_E_RESOURCES_INVALIDATED ||
                              loop_hr == LY_E_ENDPOINT_CREATE_FAILED)
                                 ? LYRA_OUTPUT_EVENT_DEVICE_LOST : LYRA_OUTPUT_EVENT_FAILED);
    }
    ly_com_leave(com);
    return 0;
}

// Joins the stream thread (if any). Caller holds control_lock.
static void join_thread_locked(lyra_output *o) {
    if (!o->thread) return;
    SetEvent(o->stop_event);
    WaitForSingleObject(o->thread, INFINITE);
    CloseHandle(o->thread);
    o->thread = NULL;
    o->thread_id = 0;
    if (o->client) IAudioClient_Reset(o->client); // flush so a later start begins clean
}

int32_t lyra_output_start(lyra_output *o) {
    if (!o) return (int32_t)E_POINTER;
    AcquireSRWLockExclusive(&o->control_lock);
    if (o->thread) {
        if (InterlockedCompareExchange(&o->running, 0, 0)) {
            ReleaseSRWLockExclusive(&o->control_lock);
            return 0;
        }
        join_thread_locked(o); // the previous run ended on its own
    }
    int com = ly_com_enter();
    InterlockedExchange64(&o->underruns, 0);
    InterlockedExchange64(&o->rendered, 0);
    InterlockedExchange(&o->stop_requested, 0);
    ResetEvent(o->stop_event);
    ResetEvent(o->started_event);
    ResetEvent(o->buffer_event);
    IAudioClient_Reset(o->client);
    o->start_hr = S_OK;
    DWORD tid = 0;
    o->thread = CreateThread(NULL, 0, stream_thread, o, 0, &tid);
    o->thread_id = tid;
    HRESULT hr;
    if (!o->thread) {
        hr = HRESULT_FROM_WIN32(GetLastError());
    } else {
        WaitForSingleObject(o->started_event, INFINITE);
        hr = o->start_hr;
        if (FAILED(hr)) join_thread_locked(o);
    }
    ly_com_leave(com);
    ReleaseSRWLockExclusive(&o->control_lock);
    return (int32_t)hr;
}

void lyra_output_stop(lyra_output *o) {
    if (!o) return;
    // Called from the event callback on the stream thread: just request the stop, it cannot join itself.
    if (o->thread_id != 0 && GetCurrentThreadId() == o->thread_id) {
        InterlockedExchange(&o->stop_requested, 1);
        SetEvent(o->stop_event);
        return;
    }
    AcquireSRWLockExclusive(&o->control_lock);
    InterlockedExchange(&o->stop_requested, 1);
    join_thread_locked(o);
    ReleaseSRWLockExclusive(&o->control_lock);
}

void lyra_output_destroy(lyra_output *o) {
    if (!o) return;
    lyra_output_stop(o);
    release_stream_objects(o);
    if (o->device) IMMDevice_Release(o->device);
    if (o->buffer_event) CloseHandle(o->buffer_event);
    if (o->stop_event) CloseHandle(o->stop_event);
    if (o->started_event) CloseHandle(o->started_event);
    free(o->scratch);
    free(o);
}

uint32_t lyra_output_period_frames(lyra_output *o) { return o ? o->period_frames : 0; }
uint32_t lyra_output_buffer_frames(lyra_output *o) { return o ? o->buffer_frames : 0; }
int32_t lyra_output_uses_low_latency_path(lyra_output *o) { return o ? o->used_client3 : 0; }
uint32_t lyra_output_endpoint_channels(lyra_output *o) { return o ? o->mix_channels : 0; }
uint64_t lyra_output_underrun_count(lyra_output *o) {
    return o ? (uint64_t)InterlockedCompareExchange64(&o->underruns, 0, 0) : 0;
}
uint64_t lyra_output_rendered_frames(lyra_output *o) {
    return o ? (uint64_t)InterlockedCompareExchange64(&o->rendered, 0, 0) : 0;
}
