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
    int32_t channels;      // the endpoint's shared-mode mix format (0 if it could not be read)
    int32_t sample_rate;
} lyra_device_entry;

// PKEY_AudioEngine_DeviceFormat: the endpoint's shared-mode (mix) format as a WAVEFORMATEX blob.
static const PROPERTYKEY LY_PKEY_AudioEngine_DeviceFormat =
    { { 0xF19F064D, 0x082C, 0x4E27, { 0xBC, 0x73, 0x68, 0x82, 0xA1, 0xBB, 0x8E, 0x4C } }, 0 };

static void read_device_format(IMMDevice *device, IPropertyStore *store, lyra_device_entry *e) {
    if (store) {
        PROPVARIANT pv;
        PropVariantInit(&pv);
        if (SUCCEEDED(IPropertyStore_GetValue(store, &LY_PKEY_AudioEngine_DeviceFormat, &pv)) && pv.vt == VT_BLOB &&
            pv.blob.cbSize >= sizeof(WAVEFORMATEX) && pv.blob.pBlobData) {
            const WAVEFORMATEX *wf = (const WAVEFORMATEX *)pv.blob.pBlobData;
            e->channels = wf->nChannels;
            e->sample_rate = (int32_t)wf->nSamplesPerSec;
        }
        PropVariantClear(&pv);
    }
    if (e->channels > 0 && e->sample_rate > 0) return;
    // No property: ask the audio client for its mix format.
    IAudioClient *client = NULL;
    if (SUCCEEDED(IMMDevice_Activate(device, &LY_IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&client))) {
        WAVEFORMATEX *mix = NULL;
        if (SUCCEEDED(IAudioClient_GetMixFormat(client, &mix)) && mix) {
            e->channels = mix->nChannels;
            e->sample_rate = (int32_t)mix->nSamplesPerSec;
            CoTaskMemFree(mix);
        }
        IAudioClient_Release(client);
    }
}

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
                    if (FAILED(IMMDevice_OpenPropertyStore(device, STGM_READ, &store))) store = NULL;
                    if (store) {
                        PROPVARIANT pv;
                        PropVariantInit(&pv);
                        if (SUCCEEDED(IPropertyStore_GetValue(store, &LY_PKEY_Device_FriendlyName, &pv)) && pv.vt == VT_LPWSTR)
                            ly_utf8_copy(pv.pwszVal, e->name, LYRA_NAME_BYTES);
                        PropVariantClear(&pv);
                    }
                    read_device_format(device, store, e);
                    if (store) IPropertyStore_Release(store);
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

int32_t lyra_device_format(int32_t index, int32_t *channels, int32_t *sample_rate) {
    int32_t result = -1;
    AcquireSRWLockShared(&g_devices_lock);
    if (index >= 0 && index < g_device_count) {
        const lyra_device_entry *e = &g_devices[index];
        if (channels) *channels = e->channels;
        if (sample_rate) *sample_rate = e->sample_rate;
        result = (e->channels > 0 && e->sample_rate > 0) ? 0 : -2;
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
    volatile DWORD thread_id;   // published before the thread runs (it is created suspended)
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
    volatile LONG free_on_exit; // lyra_output_destroy was called on the stream thread: it frees everything on exit
    int follows_default;        // created with no device ID: follows the system default (see the notification client)
    int registered;             // on the follower list
    wchar_t *endpoint_id;       // the endpoint this stream was opened on (to ignore a change to the same one)
    volatile LONG event_active; // default-device event callbacks in flight on this stream (guards destroy)
    volatile LONG closing;      // lyra_output_destroy has begun: no new event callbacks are started
    lyra_output *next_follower;
    HRESULT start_hr;
    HRESULT exit_hr;           // why the loop ended on its own (S_OK for a requested stop)
};

// MARK: - Default device following

// A stream opened with no device ID is bound to the endpoint that was the default at open time. One
// process-wide IMMNotificationClient (a hand-written COM object: C has no ATL) watches for the default
// console render endpoint changing and raises LYRA_OUTPUT_EVENT_DEFAULT_CHANGED on every such stream.
// The callback runs on a COM notification thread, never on an audio thread.
//
// Locking: g_notify_mutex serialises the register / unregister transitions of the OS callback (and is
// never taken from a notification callback, because UnregisterEndpointNotificationCallback waits for
// callbacks in flight). g_notify_list_lock guards the follower list only for the instant of walking it:
// the dispatcher takes a per-stream "event_active" count under the shared lock, drops the lock, and only
// then calls the event callbacks. lyra_output_destroy removes the stream under the exclusive lock (so no
// new count can be taken) and then waits for event_active to drain, which keeps the callback's context
// alive for as long as a callback runs. A destroy issued from inside such a callback (the COM
// notification thread) cannot wait for itself and must not unregister the OS callback from within a
// callback: it stops the stream and hands the unregister / free to a worker thread.

LY_GUID(LY_IID_IUnknown, 0x00000000, 0x0000, 0x0000, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46);
LY_GUID(LY_IID_IMMNotificationClient, 0x7991EEC9, 0x7E89, 0x4D85, 0x83, 0x90, 0x6C, 0x70, 0x3C, 0xEC, 0x60, 0xC0);

static SRWLOCK g_notify_mutex = SRWLOCK_INIT;
static SRWLOCK g_notify_list_lock = SRWLOCK_INIT;
static lyra_output *g_followers = NULL;
static IMMDeviceEnumerator *g_notify_enumerator = NULL;
static int g_notify_registered = 0;
static _Thread_local int t_in_notify = 0; // this thread is inside a default-device dispatch

// `new_id` is the endpoint that became the default (NULL: unknown / none -- every follower is told).
static void notify_dispatch_default_changed(const wchar_t *new_id) {
    AcquireSRWLockShared(&g_notify_list_lock);
    size_t count = 0;
    for (lyra_output *o = g_followers; o; o = o->next_follower) count++;
    lyra_output **snapshot = count ? (lyra_output **)malloc(count * sizeof(lyra_output *)) : NULL;
    size_t n = 0;
    if (snapshot) {
        for (lyra_output *o = g_followers; o && n < count; o = o->next_follower) {
            if (InterlockedCompareExchange(&o->closing, 0, 0)) continue;
            // A stream already on the new default has nothing to move to (e.g. the second notification of
            // a burst, after it was reopened).
            if (new_id && o->endpoint_id && wcscmp(o->endpoint_id, new_id) == 0) continue;
            InterlockedIncrement(&o->event_active);
            snapshot[n++] = o;
        }
    }
    ReleaseSRWLockShared(&g_notify_list_lock);
    if (!snapshot) return;
    int outer = t_in_notify;
    t_in_notify = 1;
    for (size_t i = 0; i < n; i++) {
        lyra_output *o = snapshot[i];
        lyra_event_fn event = o->event;
        void *context = o->context;
        if (event && !InterlockedCompareExchange(&o->closing, 0, 0)) event(context, LYRA_OUTPUT_EVENT_DEFAULT_CHANGED);
        InterlockedDecrement(&o->event_active); // the last touch: destroy may free `o` from here on
    }
    t_in_notify = outer;
    free(snapshot);
}

static HRESULT STDMETHODCALLTYPE nc_QueryInterface(IMMNotificationClient *self, REFIID riid, void **out) {
    if (!out) return E_POINTER;
    if (IsEqualGUID(riid, &LY_IID_IUnknown) || IsEqualGUID(riid, &LY_IID_IMMNotificationClient)) {
        *out = self;
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE nc_AddRef(IMMNotificationClient *self) { (void)self; return 1; }   // static object
static ULONG STDMETHODCALLTYPE nc_Release(IMMNotificationClient *self) { (void)self; return 1; }
static HRESULT STDMETHODCALLTYPE nc_OnDeviceStateChanged(IMMNotificationClient *self, LPCWSTR id, DWORD state) {
    (void)self; (void)id; (void)state; return S_OK;
}
static HRESULT STDMETHODCALLTYPE nc_OnDeviceAdded(IMMNotificationClient *self, LPCWSTR id) { (void)self; (void)id; return S_OK; }
static HRESULT STDMETHODCALLTYPE nc_OnDeviceRemoved(IMMNotificationClient *self, LPCWSTR id) { (void)self; (void)id; return S_OK; }
static HRESULT STDMETHODCALLTYPE nc_OnDefaultDeviceChanged(IMMNotificationClient *self, EDataFlow flow, ERole role, LPCWSTR id) {
    (void)self;
    if (flow == eRender && role == eConsole) notify_dispatch_default_changed(id);
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE nc_OnPropertyValueChanged(IMMNotificationClient *self, LPCWSTR id, const PROPERTYKEY key) {
    (void)self; (void)id; (void)key; return S_OK;
}

static IMMNotificationClientVtbl g_notify_vtbl = {
    nc_QueryInterface, nc_AddRef, nc_Release, nc_OnDeviceStateChanged, nc_OnDeviceAdded,
    nc_OnDeviceRemoved, nc_OnDefaultDeviceChanged, nc_OnPropertyValueChanged
};
static IMMNotificationClient g_notify_client = { &g_notify_vtbl };

// Adds `o` to the follower list and registers the OS callback if it is the first. COM is initialised by the caller.
static void notify_register(lyra_output *o) {
    AcquireSRWLockExclusive(&g_notify_mutex);
    AcquireSRWLockExclusive(&g_notify_list_lock);
    o->next_follower = g_followers;
    g_followers = o;
    o->registered = 1;
    ReleaseSRWLockExclusive(&g_notify_list_lock);
    if (!g_notify_registered) {
        IMMDeviceEnumerator *enumerator = NULL;
        if (SUCCEEDED(create_enumerator(&enumerator))) {
            if (SUCCEEDED(IMMDeviceEnumerator_RegisterEndpointNotificationCallback(enumerator, &g_notify_client))) {
                g_notify_enumerator = enumerator;
                g_notify_registered = 1;
            } else {
                IMMDeviceEnumerator_Release(enumerator);
            }
        }
    }
    ReleaseSRWLockExclusive(&g_notify_mutex);
}

// Removes `o`, waits for the event callbacks in flight on it, and unregisters the OS callback with the
// last stream. Never call it from inside an event callback (see lyra_output_destroy).
static void notify_unregister(lyra_output *o) {
    if (!o->registered) return;
    int com = ly_com_enter();
    AcquireSRWLockExclusive(&g_notify_list_lock);
    for (lyra_output **link = &g_followers; *link; link = &(*link)->next_follower) {
        if (*link == o) { *link = o->next_follower; break; }
    }
    o->next_follower = NULL;
    o->registered = 0;
    ReleaseSRWLockExclusive(&g_notify_list_lock);
    // No new callback can start (the list no longer holds `o`); let the running ones finish.
    while (InterlockedCompareExchange(&o->event_active, 0, 0) > 0) Sleep(1);
    AcquireSRWLockExclusive(&g_notify_mutex);
    AcquireSRWLockShared(&g_notify_list_lock);
    int empty = g_followers == NULL;
    ReleaseSRWLockShared(&g_notify_list_lock);
    if (empty && g_notify_registered) {
        IMMDeviceEnumerator_UnregisterEndpointNotificationCallback(g_notify_enumerator, &g_notify_client);
        IMMDeviceEnumerator_Release(g_notify_enumerator);
        g_notify_enumerator = NULL;
        g_notify_registered = 0;
    }
    ReleaseSRWLockExclusive(&g_notify_mutex);
    ly_com_leave(com);
}

void lyra_output_simulate_default_changed(void) { notify_dispatch_default_changed(NULL); }

void lyra_output_simulate_default_changed_to(const char *device_id_utf8) {
    if (!device_id_utf8 || !device_id_utf8[0]) { notify_dispatch_default_changed(NULL); return; }
    int n = MultiByteToWideChar(CP_UTF8, 0, device_id_utf8, -1, NULL, 0);
    wchar_t *wide = n > 0 ? (wchar_t *)malloc((size_t)n * sizeof(wchar_t)) : NULL;
    if (!wide) return;
    MultiByteToWideChar(CP_UTF8, 0, device_id_utf8, -1, wide, n);
    notify_dispatch_default_changed(wide);
    free(wide);
}

int32_t lyra_output_default_followers(void) {
    int32_t n = 0;
    AcquireSRWLockShared(&g_notify_list_lock);
    for (lyra_output *o = g_followers; o; o = o->next_follower) n++;
    ReleaseSRWLockShared(&g_notify_list_lock);
    return n;
}

int32_t lyra_output_default_notifications_registered(void) {
    AcquireSRWLockShared(&g_notify_mutex);
    int32_t r = g_notify_registered;
    ReleaseSRWLockShared(&g_notify_mutex);
    return r;
}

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
        o->follows_default = !(device_id_utf8 && device_id_utf8[0]);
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
    if (SUCCEEDED(hr)) {
        LPWSTR id = NULL;
        if (SUCCEEDED(IMMDevice_GetId(o->device, &id)) && id) {
            o->endpoint_id = _wcsdup(id);
            CoTaskMemFree(id);
        }
        hr = activate_client(o);
    }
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
    if (o->follows_default) notify_register(o);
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

static void free_output(lyra_output *o) {
    release_stream_objects(o);
    if (o->device) IMMDevice_Release(o->device);
    if (o->buffer_event) CloseHandle(o->buffer_event);
    if (o->stop_event) CloseHandle(o->stop_event);
    if (o->started_event) CloseHandle(o->started_event);
    free(o->scratch);
    free(o->endpoint_id);
    free(o);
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
            // Both handles can be signalled at once (WaitForMultipleObjects reports the lowest index, the
            // buffer event): never call the render callback again once a stop was requested, because the
            // callback's owner may have destroyed the stream from inside the callback.
            if (InterlockedCompareExchange(&o->stop_requested, 0, 0)) break;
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
    if (InterlockedCompareExchange(&o->free_on_exit, 0, 0)) {
        // lyra_output_destroy ran on this thread (from inside a callback): nobody else will free the
        // object, and this thread's own handle was never joined.
        if (o->thread) CloseHandle(o->thread);
        o->thread = NULL;
        // A lyra_output_start on another thread may still be returning (destroy ran in the very first,
        // pre-fill callback): its control_lock section is over once we can take the lock.
        AcquireSRWLockExclusive(&o->control_lock);
        ReleaseSRWLockExclusive(&o->control_lock);
        free_output(o);
    }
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
    // start joins a finished thread and waits for the new one: it can never run on the stream thread.
    if (o->thread_id != 0 && GetCurrentThreadId() == o->thread_id) return (int32_t)E_ILLEGAL_METHOD_CALL;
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
    // Created suspended so thread_id is published before the thread can run (and call back into
    // lyra_output_stop / lyra_output_destroy, which compare against it).
    o->thread = CreateThread(NULL, 0, stream_thread, o, CREATE_SUSPENDED, &tid);
    o->thread_id = tid;
    HRESULT hr;
    if (!o->thread) {
        hr = HRESULT_FROM_WIN32(GetLastError());
        o->thread_id = 0;
    } else if (ResumeThread(o->thread) == (DWORD)-1) {
        hr = HRESULT_FROM_WIN32(GetLastError());
        TerminateThread(o->thread, 0); // never ran: nothing to join
        CloseHandle(o->thread);
        o->thread = NULL;
        o->thread_id = 0;
    } else {
        WaitForSingleObject(o->started_event, INFINITE);
        hr = o->start_hr;
        if (InterlockedCompareExchange(&o->free_on_exit, 0, 0)) {
            // lyra_output_destroy ran in the pre-fill render callback: the stream thread owns the object
            // (and its own thread handle) from here and frees it once we release control_lock. Do not join
            // or close the handle, and do not touch `o` after the unlock.
            ly_com_leave(com);
            ReleaseSRWLockExclusive(&o->control_lock);
            return (int32_t)hr;
        }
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

// Worker for a destroy that was issued from inside a default-device event callback: by now the callback
// has returned (or is about to; notify_unregister waits for it), so the unregister and the free are safe.
static DWORD WINAPI deferred_destroy(LPVOID param) {
    lyra_output *o = (lyra_output *)param;
    notify_unregister(o);
    free_output(o);
    return 0;
}

void lyra_output_destroy(lyra_output *o) {
    if (!o) return;
    InterlockedExchange(&o->closing, 1); // no new event callbacks from here on
    if (t_in_notify) {
        // Called from inside a DEFAULT_CHANGED callback, on the COM notification thread. The callback cannot
        // wait for itself to finish, and unregistering the OS callback from inside a callback is forbidden:
        // silence the stream now (joins its thread, so no render / event callback runs after we return) and
        // let a worker take it off the follower list and free it.
        lyra_output_stop(o);
        if (!QueueUserWorkItem(deferred_destroy, o, WT_EXECUTELONGFUNCTION)) {
            HANDLE worker = CreateThread(NULL, 0, deferred_destroy, o, 0, NULL);
            if (worker) CloseHandle(worker);
            // else: leak the stream rather than deadlock the notification thread
        }
        return;
    }
    notify_unregister(o); // waits for an in-flight default-device notification to finish with `o`
    if (o->thread_id != 0 && GetCurrentThreadId() == o->thread_id) {
        // Called from inside the render or event callback: the object cannot be freed under the running
        // callback. Ask the loop to end; the stream thread frees everything once the callback returned.
        InterlockedExchange(&o->free_on_exit, 1);
        InterlockedExchange(&o->stop_requested, 1);
        SetEvent(o->stop_event);
        return;
    }
    lyra_output_stop(o);
    free_output(o);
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
