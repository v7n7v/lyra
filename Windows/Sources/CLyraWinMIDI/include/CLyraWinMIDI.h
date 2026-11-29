#ifndef CLYRAWINMIDI_H
#define CLYRAWINMIDI_H

// Thin WinMM MIDI-input layer (midiIn*): device enumeration and short-message input. The Swift side parses the
// messages and hops to the main actor; the callback here runs on a WinMM thread.

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LyraMIDIInput LyraMIDIInput;

/// Number of MIDI input devices (midiInGetNumDevs).
uint32_t lyra_midi_in_count(void);
/// UTF-8 product name of input `index` (WinMM truncates it to 31 characters). 0 on success.
int lyra_midi_in_name(uint32_t index, char *out, size_t capacity);

/// One short channel message: status byte and two data bytes (0 when absent), as WinMM delivers it (running status
/// already expanded).
typedef void (*LyraMIDIShortMessageCallback)(void *context, uint8_t status, uint8_t data1, uint8_t data2);

/// Opens input `index` and starts it. NULL on failure; *mmResult gets the MMRESULT code (0 = none).
LyraMIDIInput *lyra_midi_in_open(uint32_t index, LyraMIDIShortMessageCallback callback, void *context, int *mmResult);
/// Stops, resets and closes the device. After it returns the callback is never called again.
void lyra_midi_in_close(LyraMIDIInput *input);

#ifdef __cplusplus
}
#endif

#endif
