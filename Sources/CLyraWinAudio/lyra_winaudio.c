// Placeholder implementation: every entry point fails with E_NOTIMPL until the WASAPI and Media
// Foundation layer lands. Lets the Swift side build and link against the header in the meantime.
#include "lyra_winaudio.h"

#define LYRA_E_NOTIMPL ((int32_t)0x80004001)

int32_t lyra_device_count(void) { return LYRA_E_NOTIMPL; }
int32_t lyra_device_info(int32_t index, char *id_utf8, int32_t id_capacity,
                         char *name_utf8, int32_t name_capacity, int32_t *is_default) {
    (void)index; (void)id_utf8; (void)id_capacity; (void)name_utf8; (void)name_capacity; (void)is_default;
    return -1;
}

lyra_output *lyra_output_create(const char *device_id_utf8, uint32_t sample_rate,
                                uint32_t period_frames_hint, lyra_render_fn render,
                                lyra_event_fn event, void *context, int32_t *hr_out) {
    (void)device_id_utf8; (void)sample_rate; (void)period_frames_hint; (void)render; (void)event; (void)context;
    if (hr_out) *hr_out = LYRA_E_NOTIMPL;
    return 0;
}
int32_t lyra_output_start(lyra_output *output) { (void)output; return LYRA_E_NOTIMPL; }
void lyra_output_stop(lyra_output *output) { (void)output; }
void lyra_output_destroy(lyra_output *output) { (void)output; }
uint32_t lyra_output_period_frames(lyra_output *output) { (void)output; return 0; }
uint32_t lyra_output_buffer_frames(lyra_output *output) { (void)output; return 0; }
uint64_t lyra_output_underrun_count(lyra_output *output) { (void)output; return 0; }
uint64_t lyra_output_rendered_frames(lyra_output *output) { (void)output; return 0; }

lyra_decoder *lyra_decoder_open(const wchar_t *path, uint32_t target_rate, int32_t *hr_out) {
    (void)path; (void)target_rate;
    if (hr_out) *hr_out = LYRA_E_NOTIMPL;
    return 0;
}
void lyra_decoder_source_info(lyra_decoder *decoder, uint32_t *source_rate,
                              uint32_t *source_channels, int64_t *duration_100ns) {
    (void)decoder;
    if (source_rate) *source_rate = 0;
    if (source_channels) *source_channels = 0;
    if (duration_100ns) *duration_100ns = 0;
}
int64_t lyra_decoder_read(lyra_decoder *decoder, float *out, int64_t max_frames) {
    (void)decoder; (void)out; (void)max_frames;
    return LYRA_E_NOTIMPL;
}
void lyra_decoder_close(lyra_decoder *decoder) { (void)decoder; }

int32_t lyra_read_tags(const wchar_t *path, char *title_utf8, int32_t title_capacity,
                       char *artist_utf8, int32_t artist_capacity) {
    (void)path;
    if (title_utf8 && title_capacity > 0) title_utf8[0] = 0;
    if (artist_utf8 && artist_capacity > 0) artist_utf8[0] = 0;
    return LYRA_E_NOTIMPL;
}
