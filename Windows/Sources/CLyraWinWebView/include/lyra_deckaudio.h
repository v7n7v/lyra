// Lyra for Windows, streaming helper: the deck-audio plumbing around the WebView2 page.
//
//  - in-page capture: the page script (DeckAudioTap.swift) writes the deck's audio into a WebView2 shared
//    buffer; `lyra_deckaudio_*` drains it (every ~5 ms, own thread), resamples to 48 kHz when the page's
//    AudioContext would not give 48 kHz, and republishes it in the named shared-memory ring the app reads
//    (`Local\Lyra-DeckAudio-<A|B>-<appPID>`, current user only). The layout lives in
//    Sources/CLyraWinAudio/include/lyra_deckaudio_shm.h (the one place), which this header deliberately does
//    not include so the Swift module stays self-contained.
//  - direct audio (DRM services): `lyra_route_*` finds a second render endpoint that is not Lyra's, and mutes
//    it for as long as the deck's direct audio is routed there (restored on stop, and after a crash).
//
// Windows only; the Mac never builds it.
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LyraDeckAudio LyraDeckAudio;

// MARK: - Cross-process ring (helper side)

// Creates the deck's named mapping (`deck` is 'A' or 'B') and starts the drain thread. NULL on failure with the
// Win32 error in *error_out.
LyraDeckAudio *lyra_deckaudio_create(char deck, uint32_t app_pid, int32_t *error_out);
// Stops the thread and closes the mapping (the app's reader keeps its own view until it notices).
void lyra_deckaudio_destroy(LyraDeckAudio *audio);

// The deck is playing (the app only calls a quiet stream stale while this is set).
void lyra_deckaudio_set_playing(LyraDeckAudio *audio, int32_t playing);
// Direct audio was routed to a muted second endpoint (informational flag in the ring's header).
void lyra_deckaudio_set_direct_routed(LyraDeckAudio *audio, int32_t routed);

typedef struct {
    int32_t page_attached;       // the page took the shared buffer
    uint32_t page_mode;          // LYRA_DECKAUDIO_MODE_* the page reports (0 none, 1 in-page, 2 DRM, 3 unavailable)
    uint32_t page_detail;        // why the page is not tapping (LYRA_DECKAUDIO_DETAIL_*)
    uint32_t page_sample_rate;   // the page AudioContext's rate (0 until known)
    uint32_t tap_sources;        // media elements currently tapped
    uint64_t frames_in;          // frames read from the page ring
    uint64_t frames_out;         // frames written to the app ring (after resampling)
    uint64_t overruns;           // the page lapped the drain thread
    uint64_t blocks;             // worklet blocks the page delivered
} LyraDeckAudioInfo;
void lyra_deckaudio_info(LyraDeckAudio *audio, LyraDeckAudioInfo *out);

// The mapping's name, e.g. "Local\Lyra-DeckAudio-A-1234".
const char *lyra_deckaudio_mapping_name_of(LyraDeckAudio *audio);

// The ring layout as a JSON object for the page script: {"hdr":128,"cap":..,"off":{..},"mode":{..},"detail":{..}}.
// Static storage.
const char *lyra_deckaudio_layout_json(void);

// MARK: - Page side (called by the WebView host)

// Size of the WebView2 shared buffer the page ring needs.
uint64_t lyra_deckaudio_page_bytes(void);
// Hands the drain thread the shared buffer (initialising its header); NULL / 0 detaches (waits until the thread
// has let go of the memory).
void lyra_deckaudio_attach_page(LyraDeckAudio *audio, void *buffer, uint64_t bytes);
// The page document changed: forget what the old document said (mode none, attach cleared, epoch bumped).
void lyra_deckaudio_page_reset(LyraDeckAudio *audio);

// MARK: - Direct audio on a second endpoint (DRM services)

// Writes the id (UTF-8 endpoint id) of the default console render endpoint. Returns the length or 0.
int32_t lyra_route_default_id(char *id, int32_t capacity);
// Picks an active render endpoint that is neither `master_id` (NULL / "" = the default console endpoint) nor
// `cue_id` (NULL / "" = none). Returns 1 and fills id / name (UTF-8), 0 when there is none, negative on error.
int32_t lyra_route_pick_secondary(const char *master_id, const char *cue_id, char *id, int32_t id_capacity,
                                  char *name, int32_t name_capacity);
// Number of active render endpoints (diagnostics).
int32_t lyra_route_endpoint_count(void);

typedef struct LyraEndpointMute LyraEndpointMute;
// Mutes `endpoint_id` (IAudioEndpointVolume), remembering what it was. Refuses (NULL) for the master or cue
// endpoint (or the default one when `master_id` is empty) and when the endpoint cannot be opened. A recovery
// marker is written first, so a crash cannot leave the endpoint muted for ever (see lyra_route_recover).
LyraEndpointMute *lyra_endpoint_mute_begin(char deck, const char *endpoint_id, const char *master_id,
                                           const char *cue_id);
// Restores the endpoint (unless another deck's marker still holds it muted) and deletes the marker.
void lyra_endpoint_mute_end(LyraEndpointMute *mute);
// At helper start: restores an endpoint a crashed helper of this deck left muted.
void lyra_route_recover(char deck);

#ifdef __cplusplus
}
#endif
