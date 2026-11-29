// Windows: the deck-audio ring shared between the streaming helper and the app (and, with the same layout,
// between the helper's page script and the helper). The ONE place the layout is defined: the helper's C++
// target includes this header by path, the app's C reader (lyra_deckaudio_reader.c) includes it, and the page
// script gets its offsets from lyra_deckaudio_layout_json() (built from the macros below).
//
// What it carries: the audio of a deck's media element, captured INSIDE the page (createMediaElementSource ->
// AudioWorklet), so the element plays nowhere else. The page writes a ring in a WebView2 shared buffer, the
// helper drains it into a named file mapping `Local\Lyra-DeckAudio-<A|B>-<appPID>` (current user only) and
// the app reads that ring and feeds the deck's tap ring (ProcessTapCapture+Windows).
//
// Single producer / single consumer. Indices are frame counters that wrap at 2^32 (24 h at 48 kHz), compared
// with modular arithmetic; capacity is a power of two. The producer writes the samples, then publishes
// write_index with release semantics; the consumer loads it with acquire semantics, copies, and re-checks it
// (a lap during the copy means the data may be torn: discard and resync).
//
// Header (little-endian, 128 bytes, then `capacity_frames * 2` floats, interleaved L R):
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LYRA_DECKAUDIO_MAGIC 0x4144594Cu        // 'LYDA'
#define LYRA_DECKAUDIO_VERSION 1u
#define LYRA_DECKAUDIO_CHANNELS 2u
#define LYRA_DECKAUDIO_HEADER_BYTES 128u
#define LYRA_DECKAUDIO_SAMPLE_RATE 48000u       // the rate of the cross-process ring (the helper resamples)
#define LYRA_DECKAUDIO_SHM_FRAMES 65536u        // cross-process ring: 1.36 s
#define LYRA_DECKAUDIO_PAGE_FRAMES 32768u       // page -> helper ring: 0.68 s (rides out a busy page's main thread)

// `mode`: who is producing the deck's audio.
#define LYRA_DECKAUDIO_MODE_NONE 0u             // nothing tapped yet (page loading / no media element has played)
#define LYRA_DECKAUDIO_MODE_INPAGE 1u           // in-page capture is live: the frames are the deck's audio, the page is silent
#define LYRA_DECKAUDIO_MODE_DRM 2u              // protected media (EME): the element plays normally, use process loopback
#define LYRA_DECKAUDIO_MODE_UNAVAILABLE 3u      // the page cannot be tapped (no CORS, no AudioWorklet, tap switched off): same as DRM

// `flags` (helper -> app).
#define LYRA_DECKAUDIO_FLAG_PLAYING 1u          // the helper reports the deck as playing
#define LYRA_DECKAUDIO_FLAG_DIRECT_ROUTED 2u    // direct audio was moved to a second endpoint and that endpoint is muted

typedef struct {
    uint32_t magic;           //  0
    uint32_t version;         //  4
    uint32_t channels;        //  8  always 2
    uint32_t capacity_frames; // 12  power of two
    uint32_t sample_rate;     // 16  rate of the frames in THIS ring (page ring: the AudioContext's; shm ring: 48000)
    uint32_t mode;            // 20  LYRA_DECKAUDIO_MODE_*
    uint32_t epoch;           // 24  bumped when the stream restarts (consumer resyncs)
    uint32_t flags;           // 28  LYRA_DECKAUDIO_FLAG_*
    uint32_t write_index;     // 32  frames ever written (wraps at 2^32)
    uint32_t heartbeat;       // 36  bumped by the producer on every cycle, frames or not (liveness)
    uint32_t dropped;         // 40  blocks / frames the producer discarded
    uint32_t source_rate;     // 44  the AudioContext's rate before the helper resampled to 48000
    uint32_t writer_pid;      // 48  process id of the producer
    uint32_t attach;          // 52  page ring: the page has taken the buffer (host clears it before posting)
    uint32_t detail;          // 56  mode detail (page: why DRM / UNAVAILABLE, see LYRA_DECKAUDIO_DETAIL_*)
    uint32_t tap_blocks;      // 60  page ring: blocks the worklet delivered (diagnostics)
    uint32_t tap_sources;     // 64  page ring: media elements currently tapped
    uint32_t reserved[15];    // 68..127
} lyra_deckaudio_header;

#define LYRA_DECKAUDIO_DETAIL_NONE 0u
#define LYRA_DECKAUDIO_DETAIL_MEDIAKEYS 1u      // the element has MediaKeys (EME)
#define LYRA_DECKAUDIO_DETAIL_SILENT_TAP 2u     // the tap produced digital silence while the element played
#define LYRA_DECKAUDIO_DETAIL_CROSS_ORIGIN 3u   // cross-origin media without CORS (a media element source would be silent)
#define LYRA_DECKAUDIO_DETAIL_NO_WORKLET 4u     // neither AudioWorklet nor ScriptProcessor could be created
#define LYRA_DECKAUDIO_DETAIL_TAP_OFF 5u        // tap switched off for this page (an earlier silent tap)

#define LYRA_DECKAUDIO_STATIC_ASSERT(cond, name) typedef char lyra_deckaudio_assert_##name[(cond) ? 1 : -1]
LYRA_DECKAUDIO_STATIC_ASSERT(sizeof(lyra_deckaudio_header) == LYRA_DECKAUDIO_HEADER_BYTES, header_size);
LYRA_DECKAUDIO_STATIC_ASSERT(offsetof(lyra_deckaudio_header, write_index) == 32, write_index_offset);
LYRA_DECKAUDIO_STATIC_ASSERT(offsetof(lyra_deckaudio_header, tap_sources) == 64, tap_sources_offset);

#define LYRA_DECKAUDIO_SHM_BYTES(frames) ((size_t)LYRA_DECKAUDIO_HEADER_BYTES + (size_t)(frames) * 2u * sizeof(float))

// The file mapping's name for a deck: `Local\Lyra-DeckAudio-<A|B>-<appPID>`.
#define LYRA_DECKAUDIO_NAME_FORMAT "Local\\Lyra-DeckAudio-%c-%u"

// MARK: - Atomics (clang / gcc builtins, valid in C and C++)

static inline uint32_t lyra_deckaudio_load(const volatile uint32_t *p) { return __atomic_load_n(p, __ATOMIC_ACQUIRE); }
static inline void lyra_deckaudio_store(volatile uint32_t *p, uint32_t v) { __atomic_store_n(p, v, __ATOMIC_RELEASE); }
static inline uint32_t lyra_deckaudio_add(volatile uint32_t *p, uint32_t v) { return __atomic_fetch_add(p, v, __ATOMIC_ACQ_REL); }

static inline float *lyra_deckaudio_data(const lyra_deckaudio_header *h) {
    return (float *)((uint8_t *)h + LYRA_DECKAUDIO_HEADER_BYTES);
}

// A header is usable when the magic, version, channel count and (power-of-two) capacity are right and the
// mapping is at least that big. `bytes` is the size of the mapping.
//
// The capacity lives in memory the OTHER process can write (the page or the helper), so it is read ONCE here and
// the validated value is returned in *capacity_out: every later index computation must use that value (or a
// compile-time constant), never `h->capacity_frames` again (a producer could change it after validation and send
// the consumer outside the mapping).
static inline int lyra_deckaudio_header_validate(const lyra_deckaudio_header *h, size_t bytes, uint32_t *capacity_out) {
    if (bytes < LYRA_DECKAUDIO_HEADER_BYTES) return 0;
    uint32_t cap = lyra_deckaudio_load(&h->capacity_frames);
    int ok = lyra_deckaudio_load(&h->magic) == LYRA_DECKAUDIO_MAGIC &&
             lyra_deckaudio_load(&h->version) == LYRA_DECKAUDIO_VERSION &&
             lyra_deckaudio_load(&h->channels) == LYRA_DECKAUDIO_CHANNELS &&
             cap >= 256u && cap <= (1u << 24) && (cap & (cap - 1u)) == 0u &&
             bytes >= LYRA_DECKAUDIO_SHM_BYTES(cap);
    if (capacity_out) *capacity_out = ok ? cap : 0;
    return ok;
}

static inline int lyra_deckaudio_header_valid(const lyra_deckaudio_header *h, size_t bytes) {
    return lyra_deckaudio_header_validate(h, bytes, NULL);
}

// Initialises a freshly mapped (zeroed) ring: capacity `frames` (power of two), sample rate, producer pid.
static inline void lyra_deckaudio_header_init(lyra_deckaudio_header *h, uint32_t frames, uint32_t sample_rate,
                                              uint32_t writer_pid) {
    memset(h, 0, LYRA_DECKAUDIO_HEADER_BYTES);
    h->version = LYRA_DECKAUDIO_VERSION;
    h->channels = LYRA_DECKAUDIO_CHANNELS;
    h->capacity_frames = frames;
    h->sample_rate = sample_rate;
    h->source_rate = sample_rate;
    h->writer_pid = writer_pid;
    lyra_deckaudio_store(&h->magic, LYRA_DECKAUDIO_MAGIC); // last: a reader that sees the magic sees the rest
}

// Producer: appends `frames` interleaved stereo frames (an over-long block keeps only its tail) and publishes
// the new write index. `cap` is the ring's capacity (a trusted value: the producer's own constant, or the one
// lyra_deckaudio_header_validate returned). Returns the frames written.
static inline uint32_t lyra_deckaudio_write(lyra_deckaudio_header *h, uint32_t cap, const float *interleaved, uint32_t frames) {
    if (cap < 256u || (cap & (cap - 1u)) != 0u) return 0;
    if (frames > cap) { interleaved += (size_t)(frames - cap) * 2u; frames = cap; }
    uint32_t w = lyra_deckaudio_load(&h->write_index);
    float *data = lyra_deckaudio_data(h);
    uint32_t pos = w & (cap - 1u);
    uint32_t first = frames < cap - pos ? frames : cap - pos;
    memcpy(data + (size_t)pos * 2u, interleaved, (size_t)first * 2u * sizeof(float));
    if (frames > first) memcpy(data, interleaved + (size_t)first * 2u, (size_t)(frames - first) * 2u * sizeof(float));
    lyra_deckaudio_store(&h->write_index, w + frames);
    return frames;
}

// Consumer: copies up to `max_frames` frames starting at *read_index into `out` and advances *read_index.
// Returns the frames copied. *overrun is set to 1 when the producer lapped the consumer (the read index is
// then resynchronised to the newest data and the returned count is 0). `cap` is the capacity validated ONCE
// (lyra_deckaudio_header_validate) or a constant: it is never re-read from the (untrusted) ring header.
static inline uint32_t lyra_deckaudio_read(const lyra_deckaudio_header *h, uint32_t cap, uint32_t *read_index, float *out,
                                           uint32_t max_frames, int *overrun) {
    if (cap < 256u || (cap & (cap - 1u)) != 0u) { if (overrun) *overrun = 0; return 0; }
    uint32_t w = lyra_deckaudio_load(&h->write_index);
    uint32_t r = *read_index;
    uint32_t avail = w - r;
    if (overrun) *overrun = 0;
    if (avail == 0) return 0;
    if (avail > cap) { *read_index = w; if (overrun) *overrun = 1; return 0; }
    uint32_t n = avail < max_frames ? avail : max_frames;
    const float *data = lyra_deckaudio_data(h);
    uint32_t pos = r & (cap - 1u);
    uint32_t first = n < cap - pos ? n : cap - pos;
    memcpy(out, data + (size_t)pos * 2u, (size_t)first * 2u * sizeof(float));
    if (n > first) memcpy(out + (size_t)first * 2u, data, (size_t)(n - first) * 2u * sizeof(float));
    // The producer may have lapped us while we copied: the copy is then torn.
    uint32_t w2 = lyra_deckaudio_load(&h->write_index);
    if ((uint32_t)(w2 - r) > cap) { *read_index = w2; if (overrun) *overrun = 1; return 0; }
    *read_index = r + n;
    return n;
}

#ifdef __cplusplus
}
#endif
