// TEST-ONLY helpers for the Windows audio layer's tests: encode a WAV to a compressed format with
// the Media Foundation Sink Writer and write tags with the shell property store. Not used by the app.
#pragma once

#include <stdint.h>
#include <wchar.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { LYRA_TEST_CODEC_AAC = 0, LYRA_TEST_CODEC_MP3 = 1, LYRA_TEST_CODEC_FLAC = 2 };

// Encodes `wav_in` (any file Media Foundation can read) to `out` (.m4a / .mp3 / .flac to match the
// codec). Returns 0, or a negative HRESULT (e.g. MF_E_TOPO_CODEC_NOT_FOUND when the encoder is missing).
int32_t lyra_test_encode(const wchar_t *wav_in, const wchar_t *out, int32_t codec);

// Writes title and artist (UTF-8) into the file's tags through the shell property store.
int32_t lyra_test_write_tags(const wchar_t *path, const char *title_utf8, const char *artist_utf8);

// Writes the genre tag (UTF-8; several genres separated by newlines become a multi-valued tag) the same way.
int32_t lyra_test_write_genre(const wchar_t *path, const char *genres_utf8);

#ifdef __cplusplus
}
#endif
