// Lyra for Windows: the thin C layer over WASAPI (output) and Media Foundation (decoding).
// Swift's WinSDK module does not expose audioclient.h, mmdeviceapi.h or the Media Foundation
// headers, so the COM calls live here behind a plain C API. Windows only; the Mac never builds it.
#pragma once

#include <stdint.h>
#include <wchar.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - Output devices

// Takes a fresh snapshot of the active render endpoints and returns how many there are (or a
// negative HRESULT). lyra_device_info reads entry `index` of the latest snapshot: the endpoint ID
// and friendly name as NUL-terminated UTF-8 (truncated to the capacity), and whether it is the
// default console render endpoint. Returns 0 on success, -1 for a bad index.
int32_t lyra_device_count(void);
int32_t lyra_device_info(int32_t index, char *id_utf8, int32_t id_capacity,
                         char *name_utf8, int32_t name_capacity, int32_t *is_default);
// The shared-mode mix format of entry `index` of the latest snapshot (PKEY_AudioEngine_DeviceFormat,
// or the audio client's mix format when the property is missing). Returns 0, -1 for a bad index,
// -2 when the format could not be read (the outputs are left untouched then).
int32_t lyra_device_format(int32_t index, int32_t *channels, int32_t *sample_rate);

// MARK: - Output stream

// Called on the stream's MMCSS "Pro Audio" thread for every device period. Fill `frames` frames of
// interleaved stereo float32 at the stream's sample rate into `interleaved_stereo`. Must not block.
typedef void (*lyra_render_fn)(void *context, float *interleaved_stereo, uint32_t frames);

// Called when the stream stops on its own (DEVICE_LOST / FAILED, on the stream thread) or when the
// system default changes (DEFAULT_CHANGED, on a COM notification thread, never an audio thread).
// The callback may call lyra_output_stop and lyra_output_destroy -- destroy on the stream thread is
// deferred until the callback returned, and destroy from a DEFAULT_CHANGED callback stops the stream and
// leaves the unregister / free to a worker thread (the OS callback is never unregistered from inside a
// callback) -- but must never call lyra_output_start. lyra_output_destroy from any other thread waits for
// callbacks in flight on that stream, so the context passed to the callback stays valid while it runs.
// DEFAULT_CHANGED is not raised on a stream already open on the new default endpoint.
enum {
    LYRA_OUTPUT_EVENT_DEVICE_LOST = 1, // AUDCLNT_E_DEVICE_INVALIDATED or the endpoint went away
    LYRA_OUTPUT_EVENT_FAILED = 2,      // any other unrecoverable stream error
    // The default console render endpoint changed. Only streams created with a NULL device ID get
    // this; the stream itself keeps playing on the old endpoint until the owner reopens it.
    LYRA_OUTPUT_EVENT_DEFAULT_CHANGED = 3
};
typedef void (*lyra_event_fn)(void *context, int32_t event);

typedef struct lyra_output lyra_output;

// Opens a shared-mode, event-driven stream on `device_id_utf8` (NULL = the default console render
// endpoint). The stream always presents 2-channel float32 at `sample_rate` to the render callback;
// any conversion to the device mix format happens inside the layer. `period_frames_hint` asks for
// a device period (e.g. 480 = 10 ms at 48 kHz); the layer uses IAudioClient3 low-latency periods
// when the device allows them and the closest legal period otherwise. Returns NULL on failure with
// the HRESULT in *hr_out (if non-NULL). The stream starts stopped.
lyra_output *lyra_output_create(const char *device_id_utf8, uint32_t sample_rate,
                                uint32_t period_frames_hint, lyra_render_fn render,
                                lyra_event_fn event, void *context, int32_t *hr_out);
// 0 or a negative HRESULT. Never call it from the render or event callback (E_ILLEGAL_METHOD_CALL).
int32_t lyra_output_start(lyra_output *output);
void lyra_output_stop(lyra_output *output);       // joins the stream thread; idempotent
// Stops first; NULL is ignored. Safe to call on the stream thread (from inside a callback): the stream
// thread then frees the object itself once the callback returned, and never calls back again.
void lyra_output_destroy(lyra_output *output);
uint32_t lyra_output_period_frames(lyra_output *output);  // the period actually in use
uint32_t lyra_output_buffer_frames(lyra_output *output);  // the endpoint buffer size
// Periods in which the endpoint buffer had already run dry when the thread woke (audible gaps).
uint64_t lyra_output_underrun_count(lyra_output *output);
// Frames delivered to the render callback since start.
uint64_t lyra_output_rendered_frames(lyra_output *output);

// Diagnostics (additive to the contract): whether the low-latency IAudioClient3 path is in use and
// how many channels the endpoint's stream format has (the layer maps stereo onto them).
int32_t lyra_output_uses_low_latency_path(lyra_output *output);
uint32_t lyra_output_endpoint_channels(lyra_output *output);

// Diagnostics / test seams for default-device following: pretend the default endpoint changed (raises
// DEFAULT_CHANGED on every NULL-device stream, from the calling thread), how many streams are
// currently registered for it, and whether the OS notification client is registered right now
// (it is registered while at least one NULL-device stream exists, and unregistered with the last).
void lyra_output_simulate_default_changed(void);
// Same, as if `device_id_utf8` became the default: streams already open on that endpoint are not told.
void lyra_output_simulate_default_changed_to(const char *device_id_utf8);
int32_t lyra_output_default_followers(void);
int32_t lyra_output_default_notifications_registered(void);

// MARK: - Per-process loopback capture (Windows 10 2004+)

// Called on the capture's MMCSS thread with each packet of what the target process (tree) renders, as
// interleaved stereo float32 at 48 kHz (AUDCLNT_BUFFERFLAGS_SILENT packets arrive as zeros). Must not
// block; the pointer is valid only during the call.
typedef void (*lyra_capture_fn)(void *context, const float *interleaved_stereo, uint32_t frames);

typedef struct lyra_loopback lyra_loopback;

// Starts capturing process `pid` (plus its child processes when `include_tree` is nonzero). `ev` (may be
// NULL) gets LYRA_OUTPUT_EVENT_DEVICE_LOST / FAILED on the capture thread if the stream dies. Returns NULL
// on failure (invalid / exited PID, unsupported OS, ...) with the HRESULT in *hr_out.
lyra_loopback *lyra_loopback_start(uint32_t pid, int32_t include_tree, lyra_capture_fn cb, lyra_event_fn ev,
                                   void *ctx, int32_t *hr_out);
// Process loopback copies the target's audio; it does not silence the target. Measured (see WinLoopbackTests):
// muting the target's audio sessions (ISimpleAudioVolume mute or volume 0) silences the capture as well,
// because the loopback taps the stream AFTER the session volume, so it cannot serve as the Mac tap's
// `mutedWhenTapped`. Muting the endpoint itself leaves the capture untouched (the tap is ahead of the endpoint
// volume) but also silences everything else on that endpoint. Both are exposed as diagnostics only and are off
// by default:
//  - lyra_loopback_set_mute_target(l, 1) mutes the target tree's sessions (worker thread re-scans every 40 ms,
//    every muted session is restored on stop, user-muted sessions are left alone); the capture goes silent.
//  - lyra_loopback_muted_sessions reports how many sessions are muted right now.
//  - lyra_endpoint_set_mute(mute) sets the default render endpoint's master mute (-1: just read) and returns
//    the previous state.
void lyra_loopback_set_mute_target(lyra_loopback *loopback, int32_t mute);
int32_t lyra_loopback_muted_sessions(lyra_loopback *loopback);
int32_t lyra_endpoint_set_mute(int32_t mute);
// Process ids owning a (non-expired) audio session on any active render endpoint, distinct. A WebView2 helper's
// audio renders in one of its descendants, and a loopback rooted at the helper itself captured silence there
// (measured), while a loopback rooted at that descendant works: ProcessTapCapture uses this to pick the root.
int32_t lyra_audio_session_pids(uint32_t *out, int32_t capacity);
// Diagnostics / tests: a standard WASAPI loopback of the default render endpoint (what the speakers play),
// same callback format and counters; stop it with lyra_loopback_stop. NULL on failure with the HRESULT.
lyra_loopback *lyra_endpoint_loopback_start(lyra_capture_fn cb, void *ctx, int32_t *hr_out);
// Stops, joins the capture thread and frees the object (NULL is ignored); read the counters before. Safe
// from the capture / event callback itself: the thread then frees the object after the callback returned.
void lyra_loopback_stop(lyra_loopback *loopback);
uint64_t lyra_loopback_frames(lyra_loopback *loopback);           // frames delivered so far
uint64_t lyra_loopback_discontinuities(lyra_loopback *loopback);  // packets flagged DATA_DISCONTINUITY
// Diagnostics: packets drained, the largest packet in frames, and packets flagged SILENT.
uint64_t lyra_loopback_packets(lyra_loopback *loopback);
uint32_t lyra_loopback_max_packet_frames(lyra_loopback *loopback);
uint64_t lyra_loopback_silent_packets(lyra_loopback *loopback);

// MARK: - Decoding

typedef struct lyra_decoder lyra_decoder;

// Opens `path` (UTF-16) with Media Foundation and configures it to deliver interleaved stereo
// float32 at `target_rate`, resampling and up/down-mixing as needed (mono is duplicated to both
// channels). Returns NULL on failure with the HRESULT in *hr_out. Encoder priming and padding that
// the container declares (MP3 LAME/Xing tag, MP4 iTunSMPB or edit list) is trimmed, so the decoded
// length equals the original length (the CoreAudio convention).
lyra_decoder *lyra_decoder_open(const wchar_t *path, uint32_t target_rate, int32_t *hr_out);
// Same, with the output rate set to the file's own sample rate (nothing is resampled; 48000 when the
// rate is unknown). Lets callers learn the rate and decode with a single open.
lyra_decoder *lyra_decoder_open_native_rate(const wchar_t *path, int32_t *hr_out);
// Exact length in frames at the decoder's output rate when the container declares it (gapless
// metadata), -1 when only the (approximate) duration is known.
int64_t lyra_decoder_exact_frames(lyra_decoder *decoder);
// The source's native rate and channel count, and its duration in 100 ns units (0 if unknown; the
// declared length without priming / padding when the container states it).
void lyra_decoder_source_info(lyra_decoder *decoder, uint32_t *source_rate,
                              uint32_t *source_channels, int64_t *duration_100ns);
// Reads up to `max_frames` stereo frames into `out` (2 * max_frames floats). Returns the frames
// written, 0 at the end of the stream, or a negative HRESULT.
int64_t lyra_decoder_read(lyra_decoder *decoder, float *out, int64_t max_frames);
void lyra_decoder_close(lyra_decoder *decoder);
// Diagnostics: the filter quality (1-60) of the resampler the Source Reader inserted, or -1 if none
// was found, and how many transforms the reader chain holds. LYRA_RESAMPLER_QUALITY=<n> overrides
// the default of 60 (0 keeps the Windows default).
int32_t lyra_decoder_resampler_info(lyra_decoder *decoder, int32_t *transform_count);

// Reads the title and artist tags of `path` as NUL-terminated UTF-8 ("" when absent).
// Returns 0 on success or a negative HRESULT.
int32_t lyra_read_tags(const wchar_t *path, char *title_utf8, int32_t title_capacity,
                       char *artist_utf8, int32_t artist_capacity);

// Reads the genre tag of `path` as NUL-terminated UTF-8 (several genres joined with ", "; "" when absent), the same
// way and with the same long-path media-source fallback as `lyra_read_tags`. Returns 0 or a negative HRESULT.
int32_t lyra_read_genre(const wchar_t *path, char *genre_utf8, int32_t genre_capacity);

// MARK: - Deck audio ring reader (in-page capture, see lyra_deckaudio_shm.h)

// Reads the deck's named shared-memory ring that the streaming helper writes (`Local\Lyra-DeckAudio-<A|B>-<appPID>`,
// created by the helper, so it may not exist yet: the reader keeps looking). A thread copies new frames into
// `cb` as interleaved stereo float32 at 48 kHz while the reader is enabled, and tracks the stream's health
// either way. `cb` must not block; the pointer is valid only during the call.
typedef struct lyra_deckaudio_reader lyra_deckaudio_reader;

typedef struct {
    int32_t attached;              // the mapping exists and carries a valid ring
    uint32_t mode;                 // LYRA_DECKAUDIO_MODE_* the producer reports
    uint32_t flags;                // LYRA_DECKAUDIO_FLAG_*
    uint32_t epoch;
    uint32_t source_rate;          // the page's AudioContext rate before the helper resampled
    uint32_t detail;               // LYRA_DECKAUDIO_DETAIL_*
    uint32_t writer_pid;
    uint32_t ms_since_advance;     // time since the write index last moved (UINT32_MAX: it never has)
    uint32_t advance_streak_ms;    // how long it has been advancing without a gap of 250 ms or more
    uint32_t tap_sources;          // media elements the page currently taps
    uint64_t frames_read;          // frames delivered to the callback (or discarded while disabled)
    uint64_t frames_delivered;     // frames delivered to the callback
    uint64_t overruns;             // times the producer lapped the reader
    uint64_t attaches;             // times the mapping was (re)opened
} lyra_deckaudio_status;

// `name_utf8` is the mapping name, e.g. "Local\Lyra-DeckAudio-A-1234". Starts disabled. NULL on failure.
lyra_deckaudio_reader *lyra_deckaudio_reader_start(const char *name_utf8, lyra_capture_fn cb, void *context);
// While disabled the thread keeps its read position at the newest data and delivers nothing (the status keeps
// updating); enabling starts delivery from the newest data. Safe from any thread.
void lyra_deckaudio_reader_set_enabled(lyra_deckaudio_reader *reader, int32_t enabled);
// After set_enabled(0): waits (at most ~0.5 s) for a delivery already under way to return, so another producer may then
// write the same ring without overlapping this reader (the loopback fallback takes over the ring this way).
void lyra_deckaudio_reader_quiesce(lyra_deckaudio_reader *reader);
void lyra_deckaudio_reader_status(lyra_deckaudio_reader *reader, lyra_deckaudio_status *out);
// Stops and joins the thread (no callback runs afterwards) and frees the reader. NULL is ignored.
void lyra_deckaudio_reader_stop(lyra_deckaudio_reader *reader);
// The mapping name for a deck letter ('A' / 'B') and the app's process id.
void lyra_deckaudio_mapping_name(char deck, uint32_t app_pid, char *out, int32_t capacity);

#ifdef __cplusplus
}
#endif
