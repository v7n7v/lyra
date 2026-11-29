#include "CLyraWinMIDI.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmsystem.h>
#include <stdlib.h>

struct LyraMIDIInput {
    HMIDIIN handle;
    LyraMIDIShortMessageCallback callback;
    void *context;
    volatile LONG closing;
};

uint32_t lyra_midi_in_count(void) { return (uint32_t)midiInGetNumDevs(); }

int lyra_midi_in_name(uint32_t index, char *out, size_t capacity) {
    if (!out || capacity == 0) return -1;
    out[0] = 0;
    MIDIINCAPSW caps;
    if (midiInGetDevCapsW(index, &caps, sizeof(caps)) != MMSYSERR_NOERROR) return -1;
    int n = WideCharToMultiByte(CP_UTF8, 0, caps.szPname, -1, out, (int)capacity, NULL, NULL);
    if (n <= 0) {
        out[0] = 0;
        return -1;
    }
    return 0;
}

static void CALLBACK midiInProc(HMIDIIN handle, UINT message, DWORD_PTR instance, DWORD_PTR param1, DWORD_PTR param2) {
    (void)handle;
    (void)param2;
    if (message != MIM_DATA) return;
    struct LyraMIDIInput *input = (struct LyraMIDIInput *)instance;
    if (!input || input->closing || !input->callback) return;
    DWORD packed = (DWORD)param1;
    input->callback(input->context, (uint8_t)(packed & 0xFF), (uint8_t)((packed >> 8) & 0xFF),
                    (uint8_t)((packed >> 16) & 0xFF));
}

LyraMIDIInput *lyra_midi_in_open(uint32_t index, LyraMIDIShortMessageCallback callback, void *context, int *mmResult) {
    struct LyraMIDIInput *input = (struct LyraMIDIInput *)calloc(1, sizeof(struct LyraMIDIInput));
    if (!input) {
        if (mmResult) *mmResult = MMSYSERR_NOMEM;
        return NULL;
    }
    input->callback = callback;
    input->context = context;
    MMRESULT rc = midiInOpen(&input->handle, index, (DWORD_PTR)midiInProc, (DWORD_PTR)input, CALLBACK_FUNCTION);
    if (rc == MMSYSERR_NOERROR) rc = midiInStart(input->handle);
    if (rc != MMSYSERR_NOERROR) {
        if (input->handle) midiInClose(input->handle);
        free(input);
        if (mmResult) *mmResult = (int)rc;
        return NULL;
    }
    if (mmResult) *mmResult = 0;
    return input;
}

void lyra_midi_in_close(LyraMIDIInput *input) {
    if (!input) return;
    InterlockedExchange(&input->closing, 1);
    midiInStop(input->handle);
    midiInReset(input->handle);
    midiInClose(input->handle);
    free(input);
}
