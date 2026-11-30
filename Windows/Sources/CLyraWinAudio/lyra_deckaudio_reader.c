// App side of the deck-audio ring (see lyra_deckaudio_shm.h): finds the helper's named file mapping, copies new
// frames to a callback on a reader thread, and tracks the stream's health for the source supervisor in
// ProcessTapCapture+Windows. No allocation and no locks on the delivery path.
#include "lyra_internal.h"
#include "lyra_deckaudio_shm.h"
#include <avrt.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define LY_DA_CHUNK_FRAMES 2048
#define LY_DA_POLL_MS 4   // the helper writes ~10.7 ms blocks (in-page) and the tap ring keeps a ~20 ms backlog: 4 ms instead of 2 adds at most 2 ms of delivery delay
#define LY_DA_LOOKUP_MS 50
#define LY_DA_GAP_MS 250

#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
#define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

struct lyra_deckaudio_reader {
    wchar_t name[128];
    lyra_capture_fn callback;
    void *context;
    HANDLE thread;
    HANDLE stop_event;
    volatile LONG enabled;
    volatile LONG stop_requested;
    volatile LONG in_callback;           // 1 while the delivery callback runs (lyra_deckaudio_reader_quiesce)

    // Status, published by the thread, read by anyone (individual 32/64-bit loads; the snapshot is advisory).
    volatile LONG attached;
    volatile LONG mode, flags, epoch, source_rate, detail, writer_pid, tap_sources;
    volatile LONG64 last_advance_tick;   // GetTickCount64 of the last write-index change (0: never)
    volatile LONG64 streak_start_tick;   // start of the current uninterrupted advance
    volatile LONG64 frames_read;
    volatile LONG64 frames_delivered;
    volatile LONG64 overruns;
    volatile LONG64 attaches;

    float *chunk;                        // LY_DA_CHUNK_FRAMES * 2 floats (allocated at start)
};

static void publish_header(struct lyra_deckaudio_reader *r, const lyra_deckaudio_header *h) {
    InterlockedExchange(&r->mode, (LONG)lyra_deckaudio_load(&h->mode));
    InterlockedExchange(&r->flags, (LONG)lyra_deckaudio_load(&h->flags));
    InterlockedExchange(&r->epoch, (LONG)lyra_deckaudio_load(&h->epoch));
    InterlockedExchange(&r->source_rate, (LONG)lyra_deckaudio_load(&h->source_rate));
    InterlockedExchange(&r->detail, (LONG)lyra_deckaudio_load(&h->detail));
    InterlockedExchange(&r->writer_pid, (LONG)lyra_deckaudio_load(&h->writer_pid));
    InterlockedExchange(&r->tap_sources, (LONG)lyra_deckaudio_load(&h->tap_sources));
}

static HANDLE make_timer(void) {
    HANDLE timer = CreateWaitableTimerExW(NULL, NULL, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    if (!timer) timer = CreateWaitableTimerExW(NULL, NULL, 0, TIMER_ALL_ACCESS);
    if (timer) {
        LARGE_INTEGER due;
        due.QuadPart = -10000LL * LY_DA_POLL_MS;
        SetWaitableTimer(timer, &due, LY_DA_POLL_MS, NULL, NULL, FALSE);
    }
    return timer;
}

static DWORD WINAPI reader_thread(LPVOID param) {
    struct lyra_deckaudio_reader *r = (struct lyra_deckaudio_reader *)param;
    HANDLE timer = make_timer();
    HANDLE handles[2] = { r->stop_event, timer };
    DWORD task_index = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &task_index);

    HANDLE mapping = NULL;
    const lyra_deckaudio_header *header = NULL;
    uint32_t cap = 0;   // the ring capacity, validated once at attach (the mapped header is writable by the helper)
    uint32_t read_index = 0, last_write = 0, last_epoch = 0;
    int was_enabled = 0;
    ULONGLONG last_lookup = 0;

    for (;;) {
        DWORD w = timer ? WaitForMultipleObjects(2, handles, FALSE, 1000)
                        : WaitForSingleObject(r->stop_event, 1);
        if (w == WAIT_OBJECT_0 || InterlockedCompareExchange(&r->stop_requested, 0, 0)) break;
        ULONGLONG now = GetTickCount64();

        if (!header) {
            // Nothing to read yet (no helper, or it has not made its ring): look every 50 ms, sleeping in between
            // instead of waking on the poll timer for nothing.
            if (now - last_lookup < LY_DA_LOOKUP_MS) {
                if (WaitForSingleObject(r->stop_event, LY_DA_LOOKUP_MS - (DWORD)(now - last_lookup)) == WAIT_OBJECT_0) break;
                continue;
            }
            last_lookup = now;
            mapping = OpenFileMappingW(FILE_MAP_READ, FALSE, r->name);
            if (!mapping) continue;
            const lyra_deckaudio_header *view = (const lyra_deckaudio_header *)MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, 0);
            MEMORY_BASIC_INFORMATION info;
            size_t bytes = 0;
            if (view && VirtualQuery(view, &info, sizeof(info))) bytes = info.RegionSize;
            uint32_t validated = 0;
            if (!view || !lyra_deckaudio_header_validate(view, bytes, &validated)) {
                if (view) UnmapViewOfFile(view);
                CloseHandle(mapping);
                mapping = NULL;
                continue;
            }
            header = view;
            cap = validated;
            read_index = lyra_deckaudio_load(&header->write_index);
            last_write = read_index;
            last_epoch = lyra_deckaudio_load(&header->epoch);
            InterlockedExchange64(&r->last_advance_tick, 0);
            InterlockedExchange64(&r->streak_start_tick, 0);
            InterlockedIncrement64(&r->attaches);
            InterlockedExchange(&r->attached, 1);
        }

        publish_header(r, header);
        uint32_t epoch = lyra_deckaudio_load(&header->epoch);
        int enabled = InterlockedCompareExchange(&r->enabled, 0, 0) != 0;
        uint32_t write_index = lyra_deckaudio_load(&header->write_index);
        if (epoch != last_epoch) { // the stream restarted: start from its newest data
            last_epoch = epoch;
            read_index = write_index;
        }
        if (enabled && !was_enabled) read_index = write_index; // start delivery from the newest data
        was_enabled = enabled;

        if (write_index != last_write) {
            last_write = write_index;
            ULONGLONG previous = (ULONGLONG)InterlockedCompareExchange64(&r->last_advance_tick, 0, 0);
            if (previous == 0 || now - previous >= LY_DA_GAP_MS) InterlockedExchange64(&r->streak_start_tick, (LONG64)now);
            InterlockedExchange64(&r->last_advance_tick, (LONG64)now);
        }

        if (!enabled) {
            // Keep the position current and count what goes by.
            InterlockedAdd64(&r->frames_read, (LONG64)(uint32_t)(write_index - read_index));
            read_index = write_index;
            // An idle stream (nothing advancing for a second) is watched at 20 ms instead of every poll.
            ULONGLONG last_adv = (ULONGLONG)InterlockedCompareExchange64(&r->last_advance_tick, 0, 0);
            if (now - (last_adv ? last_adv : now - 2000) > 1000) {
                if (WaitForSingleObject(r->stop_event, 18) == WAIT_OBJECT_0) break;
            }
            continue;
        }
        for (;;) {
            int overrun = 0;
            uint32_t n = lyra_deckaudio_read(header, cap, &read_index, r->chunk, LY_DA_CHUNK_FRAMES, &overrun);
            if (overrun) InterlockedIncrement64(&r->overruns);
            if (n == 0) break;
            InterlockedAdd64(&r->frames_read, (LONG64)n);
            // The callback may be torn down by a disable between the check and the call; stop() joins this thread.
            if (InterlockedCompareExchange(&r->enabled, 0, 0) && r->callback) {
                InterlockedExchange(&r->in_callback, 1);
                if (InterlockedCompareExchange(&r->enabled, 0, 0)) r->callback(r->context, r->chunk, n);   // re-checked: quiesce may have begun
                InterlockedExchange(&r->in_callback, 0);
                InterlockedAdd64(&r->frames_delivered, (LONG64)n);
            }
            if (InterlockedCompareExchange(&r->stop_requested, 0, 0)) break;
        }
    }

    if (header) UnmapViewOfFile(header);
    if (mapping) CloseHandle(mapping);
    if (timer) CloseHandle(timer);
    if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    return 0;
}

void lyra_deckaudio_mapping_name(char deck, uint32_t app_pid, char *out, int32_t capacity) {
    if (!out || capacity <= 0) return;
    snprintf(out, (size_t)capacity, LYRA_DECKAUDIO_NAME_FORMAT, deck, app_pid);
}

lyra_deckaudio_reader *lyra_deckaudio_reader_start(const char *name_utf8, lyra_capture_fn cb, void *context) {
    if (!name_utf8 || !*name_utf8 || !cb) return NULL;
    struct lyra_deckaudio_reader *r = (struct lyra_deckaudio_reader *)calloc(1, sizeof(*r));
    if (!r) return NULL;
    if (MultiByteToWideChar(CP_UTF8, 0, name_utf8, -1, r->name, (int)(sizeof(r->name) / sizeof(r->name[0]))) <= 0) {
        free(r);
        return NULL;
    }
    r->callback = cb;
    r->context = context;
    r->chunk = (float *)calloc((size_t)LY_DA_CHUNK_FRAMES * 2u, sizeof(float));
    r->stop_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!r->chunk || !r->stop_event) goto fail;
    r->thread = CreateThread(NULL, 0, reader_thread, r, 0, NULL);
    if (!r->thread) goto fail;
    return r;
fail:
    if (r->stop_event) CloseHandle(r->stop_event);
    free(r->chunk);
    free(r);
    return NULL;
}

void lyra_deckaudio_reader_set_enabled(lyra_deckaudio_reader *r, int32_t enabled) {
    if (r) InterlockedExchange(&r->enabled, enabled ? 1 : 0);
}

void lyra_deckaudio_reader_quiesce(lyra_deckaudio_reader *r) {
    if (!r) return;
    // After set_enabled(0): wait (bounded) for a delivery that was already under way to return, so the caller may then
    // start another producer on the same ring without two writers overlapping.
    for (int i = 0; i < 500 && InterlockedCompareExchange(&r->in_callback, 0, 0); i++) Sleep(1);
}

void lyra_deckaudio_reader_status(lyra_deckaudio_reader *r, lyra_deckaudio_status *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    out->ms_since_advance = UINT32_MAX;
    if (!r) return;
    out->attached = InterlockedCompareExchange(&r->attached, 0, 0);
    out->mode = (uint32_t)InterlockedCompareExchange(&r->mode, 0, 0);
    out->flags = (uint32_t)InterlockedCompareExchange(&r->flags, 0, 0);
    out->epoch = (uint32_t)InterlockedCompareExchange(&r->epoch, 0, 0);
    out->source_rate = (uint32_t)InterlockedCompareExchange(&r->source_rate, 0, 0);
    out->detail = (uint32_t)InterlockedCompareExchange(&r->detail, 0, 0);
    out->writer_pid = (uint32_t)InterlockedCompareExchange(&r->writer_pid, 0, 0);
    out->tap_sources = (uint32_t)InterlockedCompareExchange(&r->tap_sources, 0, 0);
    ULONGLONG now = GetTickCount64();
    ULONGLONG last = (ULONGLONG)InterlockedCompareExchange64(&r->last_advance_tick, 0, 0);
    if (last != 0) {
        ULONGLONG since = now - last;
        out->ms_since_advance = since > 0x7FFFFFFFull ? 0x7FFFFFFFu : (uint32_t)since;
        ULONGLONG streak = (ULONGLONG)InterlockedCompareExchange64(&r->streak_start_tick, 0, 0);
        out->advance_streak_ms = (since < LY_DA_GAP_MS && streak != 0 && last >= streak) ? (uint32_t)(last - streak) : 0;
    }
    out->frames_read = (uint64_t)InterlockedCompareExchange64(&r->frames_read, 0, 0);
    out->frames_delivered = (uint64_t)InterlockedCompareExchange64(&r->frames_delivered, 0, 0);
    out->overruns = (uint64_t)InterlockedCompareExchange64(&r->overruns, 0, 0);
    out->attaches = (uint64_t)InterlockedCompareExchange64(&r->attaches, 0, 0);
}

void lyra_deckaudio_reader_stop(lyra_deckaudio_reader *r) {
    if (!r) return;
    InterlockedExchange(&r->stop_requested, 1);
    InterlockedExchange(&r->enabled, 0);
    if (r->stop_event) SetEvent(r->stop_event);
    if (r->thread) {
        // Called from the callback itself would deadlock; callers never do that (documented).
        WaitForSingleObject(r->thread, INFINITE);
        CloseHandle(r->thread);
    }
    if (r->stop_event) CloseHandle(r->stop_event);
    free(r->chunk);
    free(r);
}
