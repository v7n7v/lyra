// Lyra for Windows, streaming helper: the deck-audio plumbing around the WebView2 page.
//
//  - in-page capture: the page script (DeckAudioTap.swift) writes the deck's audio into a WebView2 shared
//    buffer; `lyra_deckaudio_*` drains it (every ~5 ms, own thread), resamples to 48 kHz when the page's
//    AudioContext would not give 48 kHz, and republishes it in the named shared-memory ring the app reads
//    (`Local\Lyra-DeckAudio-<A|B>-<appPID>`, current user only). The layout lives in
//    Windows/Sources/CLyraWinAudio/include/lyra_deckaudio_shm.h (the one place), which this header deliberately does
//    not include so the Swift module stays self-contained.
//  - DRM services have no in-page tap and play directly (outside Lyra's mixer); the old second-endpoint mute
//    route is gone, only `lyra_route_recover*` (restoring an endpoint a crashed older build left muted) remains.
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

// MARK: - Crash recovery for an endpoint an older build muted

// At helper start: restores an endpoint a crashed older helper of this deck left muted (marker file in
// %LOCALAPPDATA%\Lyra). Only ever unmutes. Serialised by a named mutex.
void lyra_route_recover(char deck);
// The same for both decks; the app calls it at startup too.
void lyra_route_recover_all(void);

#ifdef __cplusplus
}
#endif
