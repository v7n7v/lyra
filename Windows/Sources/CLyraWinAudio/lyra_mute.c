// Muting a process tree's own audio sessions (ISimpleAudioVolume::SetMute), opt-in diagnostics.
//
// The idea was the Mac tap's `mutedWhenTapped`: silence the target while it is captured. Measured: process
// loopback taps AFTER the session volume, so muting the sessions silences the capture too (see lyra_winaudio.h
// and WinLoopbackTests), which is why this is off by default. A worker thread (never an audio thread) re-scans
// every LY_MUTE_SCAN_MS to catch sessions created later and restores every session it muted when the muter
// stops. Sessions that were already muted by the user are left alone and not restored.
#include "lyra_internal.h"
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <audiopolicy.h>
#include <tlhelp32.h>
#include <stdlib.h>
#include <string.h>

LY_GUID(LY_IID_IAudioSessionManager2, 0x77AA99A0, 0x1BD6, 0x484F, 0x8B, 0xC7, 0x2C, 0x65, 0x4C, 0x9A, 0x9B, 0x6F);
LY_GUID(LY_IID_IAudioSessionControl2, 0xBFB7FF88, 0x7239, 0x4FC9, 0x8F, 0xA2, 0x07, 0xC9, 0x50, 0xBE, 0x9C, 0x6D);
LY_GUID(LY_IID_ISimpleAudioVolume, 0x87CE5498, 0x68D6, 0x44E5, 0x92, 0x15, 0x6D, 0xA4, 0x7E, 0xF8, 0x83, 0xD8);

#define LY_MUTE_SCAN_MS 40
#define LY_MAX_PIDS 1024
#define LY_MAX_MUTED 64

typedef struct {
    WCHAR id[256];
    ISimpleAudioVolume *volume;
} ly_muted;

struct ly_muter {
    DWORD pid;
    int tree;
    HANDLE stop_event;
    HANDLE thread;
    HANDLE first_done;
    volatile LONG enabled;
    volatile LONG muted_sessions;
};

static DWORD64 proc_creation(DWORD pid) {
    DWORD64 t = 0;
    HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (h) {
        FILETIME c, e, k, u;
        if (GetProcessTimes(h, &c, &e, &k, &u)) t = ((DWORD64)c.dwHighDateTime << 32) | c.dwLowDateTime;
        CloseHandle(h);
    }
    return t;
}

// Fills `out` with the root and (when `tree`) its descendants. A parent link is trusted only when the child
// was created after the parent (Windows reuses PIDs and never updates a recorded parent).
static int collect_tree(DWORD root, int tree, DWORD *out, int capacity) {
    int n = 0;
    out[n++] = root;
    if (!tree) return n;
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) return n;
    enum { kMax = 4096 };
    DWORD *pid = (DWORD *)malloc(sizeof(DWORD) * 2 * kMax);
    if (!pid) { CloseHandle(snap); return n; }
    DWORD *ppid = pid + kMax;
    int count = 0;
    PROCESSENTRY32W e;
    e.dwSize = sizeof(e);
    for (BOOL ok = Process32FirstW(snap, &e); ok && count < kMax; ok = Process32NextW(snap, &e)) {
        pid[count] = e.th32ProcessID; ppid[count] = e.th32ParentProcessID; count++;
    }
    CloseHandle(snap);
    for (int grew = 1; grew && n < capacity;) {
        grew = 0;
        for (int i = 0; i < count && n < capacity; i++) {
            int in_set = 0, parent_in = 0;
            for (int j = 0; j < n; j++) { if (out[j] == pid[i]) in_set = 1; if (out[j] == ppid[i]) parent_in = 1; }
            if (in_set || !parent_in || pid[i] == ppid[i]) continue;
            DWORD64 child_t = proc_creation(pid[i]), parent_t = proc_creation(ppid[i]);
            if (child_t == 0 || parent_t == 0 || child_t < parent_t) continue;
            out[n++] = pid[i];
            grew = 1;
        }
    }
    free(pid);
    return n;
}

static int muted_has(const ly_muted *list, int count, const WCHAR *id) {
    for (int i = 0; i < count; i++) if (wcscmp(list[i].id, id) == 0) return 1;
    return 0;
}

// One pass over every active render endpoint's sessions.
static void mute_pass(struct ly_muter *m, ly_muted *muted, int *muted_count) {
    DWORD pids[LY_MAX_PIDS];
    int npids = collect_tree(m->pid, m->tree, pids, LY_MAX_PIDS);
    IMMDeviceEnumerator *enumerator = NULL;
    IMMDeviceCollection *devices = NULL;
    UINT ndev = 0;
    if (FAILED(CoCreateInstance(&LY_CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &LY_IID_IMMDeviceEnumerator,
                                (void **)&enumerator))) return;
    if (SUCCEEDED(IMMDeviceEnumerator_EnumAudioEndpoints(enumerator, eRender, DEVICE_STATE_ACTIVE, &devices)))
        IMMDeviceCollection_GetCount(devices, &ndev);
    for (UINT d = 0; d < ndev; d++) {
        IMMDevice *device = NULL;
        IAudioSessionManager2 *manager = NULL;
        IAudioSessionEnumerator *sessions = NULL;
        int nsessions = 0;
        if (FAILED(IMMDeviceCollection_Item(devices, d, &device))) continue;
        if (SUCCEEDED(IMMDevice_Activate(device, &LY_IID_IAudioSessionManager2, CLSCTX_ALL, NULL, (void **)&manager)) &&
            SUCCEEDED(IAudioSessionManager2_GetSessionEnumerator(manager, &sessions)) &&
            SUCCEEDED(IAudioSessionEnumerator_GetCount(sessions, &nsessions))) {
            for (int s = 0; s < nsessions; s++) {
                IAudioSessionControl *control = NULL;
                IAudioSessionControl2 *control2 = NULL;
                ISimpleAudioVolume *volume = NULL;
                if (FAILED(IAudioSessionEnumerator_GetSession(sessions, s, &control))) continue;
                if (SUCCEEDED(IAudioSessionControl_QueryInterface(control, &LY_IID_IAudioSessionControl2, (void **)&control2))) {
                    DWORD spid = 0;
                    AudioSessionState state = AudioSessionStateInactive;
                    int ours = 0;
                    if (SUCCEEDED(IAudioSessionControl2_GetProcessId(control2, &spid)))
                        for (int i = 0; i < npids; i++) if (pids[i] == spid) ours = 1;
                    IAudioSessionControl_GetState(control, &state);
                    if (ours && state != AudioSessionStateExpired &&
                        SUCCEEDED(IAudioSessionControl_QueryInterface(control, &LY_IID_ISimpleAudioVolume, (void **)&volume))) {
                        LPWSTR instance = NULL;
                        BOOL is_muted = FALSE;
                        if (SUCCEEDED(IAudioSessionControl2_GetSessionInstanceIdentifier(control2, &instance)) && instance) {
                            if (!muted_has(muted, *muted_count, instance) && *muted_count < LY_MAX_MUTED &&
                                SUCCEEDED(ISimpleAudioVolume_GetMute(volume, &is_muted)) && !is_muted &&
                                SUCCEEDED(ISimpleAudioVolume_SetMute(volume, TRUE, NULL))) {
                                wcsncpy(muted[*muted_count].id, instance, 255);
                                muted[*muted_count].id[255] = 0;
                                muted[*muted_count].volume = volume;
                                volume = NULL; // owned by the list now
                                (*muted_count)++;
                                InterlockedExchange(&m->muted_sessions, *muted_count);
                            }
                            CoTaskMemFree(instance);
                        }
                        if (volume) ISimpleAudioVolume_Release(volume);
                    }
                    IAudioSessionControl2_Release(control2);
                }
                IAudioSessionControl_Release(control);
            }
        }
        if (sessions) IAudioSessionEnumerator_Release(sessions);
        if (manager) IAudioSessionManager2_Release(manager);
        IMMDevice_Release(device);
    }
    if (devices) IMMDeviceCollection_Release(devices);
    IMMDeviceEnumerator_Release(enumerator);
}

static void unmute_all(struct ly_muter *m, ly_muted *muted, int *count) {
    for (int i = 0; i < *count; i++) {
        ISimpleAudioVolume_SetMute(muted[i].volume, FALSE, NULL); // fails harmlessly for a session that ended
        ISimpleAudioVolume_Release(muted[i].volume);
    }
    *count = 0;
    InterlockedExchange(&m->muted_sessions, 0);
}

static DWORD WINAPI mute_thread(LPVOID param) {
    struct ly_muter *m = (struct ly_muter *)param;
    int com = ly_com_enter();
    ly_muted *muted = (ly_muted *)calloc(LY_MAX_MUTED, sizeof(ly_muted));
    int count = 0;
    int was_enabled = 0;
    if (muted) {
        for (;;) {
            int enabled = InterlockedCompareExchange(&m->enabled, 0, 0);
            if (enabled) mute_pass(m, muted, &count);
            else if (was_enabled) unmute_all(m, muted, &count);
            was_enabled = enabled;
            SetEvent(m->first_done);
            if (WaitForSingleObject(m->stop_event, LY_MUTE_SCAN_MS) == WAIT_OBJECT_0) break;
        }
        unmute_all(m, muted, &count);
        free(muted);
    }
    ly_com_leave(com);
    return 0;
}

// Starts the muter. The worker thread (a scan every 40 ms) exists only while muting is wanted: with `enabled` 0 (the
// default: process loopback cannot use it, see lyra_winaudio.h) no thread is created at all; the first
// ly_muter_set_enabled(1) starts it.
static int start_thread(ly_muter *m) {
    if (m->thread) return 1;
    ResetEvent(m->stop_event);
    ResetEvent(m->first_done);
    m->thread = CreateThread(NULL, 0, mute_thread, m, 0, NULL);
    if (!m->thread) return 0;
    // The target is muted before the capture starts (the first pass has run) so nothing leaks to the speakers.
    WaitForSingleObject(m->first_done, 3000);
    return 1;
}

ly_muter *ly_muter_start(uint32_t pid, int tree, int enabled) {
    ly_muter *m = (ly_muter *)calloc(1, sizeof(*m));
    if (!m) return NULL;
    m->pid = pid;
    m->tree = tree;
    m->enabled = enabled ? 1 : 0;
    m->stop_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    m->first_done = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!m->stop_event || !m->first_done || (enabled && !start_thread(m))) {
        if (m->stop_event) CloseHandle(m->stop_event);
        if (m->first_done) CloseHandle(m->first_done);
        free(m);
        return NULL;
    }
    return m;
}

void ly_muter_set_enabled(ly_muter *m, int enabled) {
    if (!m) return;
    InterlockedExchange(&m->enabled, enabled ? 1 : 0);
    if (enabled) start_thread(m);   // the thread is created lazily, on the first request to mute
}

int ly_muter_count(ly_muter *m) {
    return m ? (int)InterlockedCompareExchange(&m->muted_sessions, 0, 0) : 0;
}

void ly_muter_stop(ly_muter *m) {
    if (!m) return;
    if (m->thread) {
        SetEvent(m->stop_event);
        WaitForSingleObject(m->thread, INFINITE); // restores every session it muted
        CloseHandle(m->thread);
    }
    CloseHandle(m->stop_event);
    CloseHandle(m->first_done);
    free(m);
}

// Diagnostics: the default render endpoint's master mute.
#include <endpointvolume.h>
LY_GUID(LY_IID_IAudioEndpointVolume, 0x5CDF2C82, 0x841E, 0x4546, 0x97, 0x22, 0x0C, 0xF7, 0x40, 0x78, 0x22, 0x9A);
int32_t lyra_endpoint_set_mute(int32_t mute) {
    int com = ly_com_enter();
    IMMDeviceEnumerator *en = NULL; IMMDevice *dev = NULL; IAudioEndpointVolume *vol = NULL;
    BOOL prev = FALSE;
    CoCreateInstance(&LY_CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &LY_IID_IMMDeviceEnumerator, (void **)&en);
    IMMDeviceEnumerator_GetDefaultAudioEndpoint(en, eRender, eConsole, &dev);
    IMMDevice_Activate(dev, &LY_IID_IAudioEndpointVolume, CLSCTX_ALL, NULL, (void **)&vol);
    IAudioEndpointVolume_GetMute(vol, &prev);
    IAudioEndpointVolume_SetMute(vol, mute < 0 ? prev : (BOOL)mute, NULL);
    IAudioEndpointVolume_Release(vol); IMMDevice_Release(dev); IMMDeviceEnumerator_Release(en);
    ly_com_leave(com);
    return prev;
}

// Process ids that own an audio session (not expired) on any active render endpoint, distinct, up to `capacity`.
// Used to find where a streaming helper's audio really renders (a WebView2 helper's audio service process).
int32_t lyra_audio_session_pids(uint32_t *out, int32_t capacity) {
    int32_t n = 0;
    if (!out || capacity <= 0) return 0;
    int com = ly_com_enter();
    IMMDeviceEnumerator *enumerator = NULL;
    IMMDeviceCollection *devices = NULL;
    UINT ndev = 0;
    if (FAILED(CoCreateInstance(&LY_CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &LY_IID_IMMDeviceEnumerator,
                                (void **)&enumerator))) { ly_com_leave(com); return 0; }
    if (SUCCEEDED(IMMDeviceEnumerator_EnumAudioEndpoints(enumerator, eRender, DEVICE_STATE_ACTIVE, &devices)))
        IMMDeviceCollection_GetCount(devices, &ndev);
    for (UINT d = 0; d < ndev; d++) {
        IMMDevice *device = NULL;
        IAudioSessionManager2 *manager = NULL;
        IAudioSessionEnumerator *sessions = NULL;
        int nsessions = 0;
        if (FAILED(IMMDeviceCollection_Item(devices, d, &device))) continue;
        if (SUCCEEDED(IMMDevice_Activate(device, &LY_IID_IAudioSessionManager2, CLSCTX_ALL, NULL, (void **)&manager)) &&
            SUCCEEDED(IAudioSessionManager2_GetSessionEnumerator(manager, &sessions)) &&
            SUCCEEDED(IAudioSessionEnumerator_GetCount(sessions, &nsessions))) {
            for (int s = 0; s < nsessions; s++) {
                IAudioSessionControl *control = NULL;
                IAudioSessionControl2 *control2 = NULL;
                if (FAILED(IAudioSessionEnumerator_GetSession(sessions, s, &control))) continue;
                if (SUCCEEDED(IAudioSessionControl_QueryInterface(control, &LY_IID_IAudioSessionControl2, (void **)&control2))) {
                    DWORD spid = 0;
                    AudioSessionState state = AudioSessionStateInactive;
                    IAudioSessionControl_GetState(control, &state);
                    if (state != AudioSessionStateExpired && SUCCEEDED(IAudioSessionControl2_GetProcessId(control2, &spid)) && spid != 0) {
                        int seen = 0;
                        for (int32_t i = 0; i < n; i++) if (out[i] == spid) seen = 1;
                        if (!seen && n < capacity) out[n++] = spid;
                    }
                    IAudioSessionControl2_Release(control2);
                }
                IAudioSessionControl_Release(control);
            }
        }
        if (sessions) IAudioSessionEnumerator_Release(sessions);
        if (manager) IAudioSessionManager2_Release(manager);
        IMMDevice_Release(device);
    }
    if (devices) IMMDeviceCollection_Release(devices);
    IMMDeviceEnumerator_Release(enumerator);
    ly_com_leave(com);
    return n;
}
