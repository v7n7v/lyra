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

// MARK: - Output stream

// Called on the stream's MMCSS "Pro Audio" thread for every device period. Fill `frames` frames of
// interleaved stereo float32 at the stream's sample rate into `interleaved_stereo`. Must not block.
typedef void (*lyra_render_fn)(void *context, float *interleaved_stereo, uint32_t frames);

// Called (from the stream thread) when the stream stops on its own.
enum {
    LYRA_OUTPUT_EVENT_DEVICE_LOST = 1, // AUDCLNT_E_DEVICE_INVALIDATED or the endpoint went away
    LYRA_OUTPUT_EVENT_FAILED = 2       // any other unrecoverable stream error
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
int32_t lyra_output_start(lyra_output *output);   // 0 or a negative HRESULT
void lyra_output_stop(lyra_output *output);       // joins the stream thread; idempotent
void lyra_output_destroy(lyra_output *output);    // stops first; NULL is ignored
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

// MARK: - Decoding

typedef struct lyra_decoder lyra_decoder;

// Opens `path` (UTF-16) with Media Foundation and configures it to deliver interleaved stereo
// float32 at `target_rate`, resampling and up/down-mixing as needed (mono is duplicated to both
// channels). Returns NULL on failure with the HRESULT in *hr_out.
lyra_decoder *lyra_decoder_open(const wchar_t *path, uint32_t target_rate, int32_t *hr_out);
// The source's native rate and channel count, and its duration in 100 ns units (0 if unknown).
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

#ifdef __cplusplus
}
#endif
