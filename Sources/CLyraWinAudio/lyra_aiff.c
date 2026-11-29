// AIFF / AIFC (uncompressed) support. Media Foundation has no AIFF byte-stream handler, so the file
// is rewritten as an in-memory little-endian WAV that the Source Reader can open from a byte stream.
#include "lyra_internal.h"
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <math.h>
#include <string.h>
#include <stdlib.h>

static uint32_t be32(const uint8_t *p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3]; }
static uint16_t be16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }

static void put16(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void put32(uint8_t *p, uint32_t v) { put16(p, v); put16(p + 2, v >> 16); }

static double extended80(const uint8_t *p) {
    int exponent = ((p[0] & 0x7F) << 8) | p[1];
    uint64_t mantissa = ((uint64_t)be32(p + 2) << 32) | be32(p + 6);
    if (exponent == 0 && mantissa == 0) return 0.0;
    double v = ldexp((double)mantissa, exponent - 16383 - 63);
    return (p[0] & 0x80) ? -v : v;
}

static HRESULT read_whole_file(const wchar_t *path, uint8_t **data, size_t *size) {
    HANDLE f = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) return HRESULT_FROM_WIN32(GetLastError());
    LARGE_INTEGER len;
    if (!GetFileSizeEx(f, &len) || len.QuadPart < 12 || len.QuadPart > 0x7FFFFFF0LL) {
        CloseHandle(f);
        return E_FAIL;
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)len.QuadPart);
    if (!buf) { CloseHandle(f); return E_OUTOFMEMORY; }
    size_t done = 0;
    while (done < (size_t)len.QuadPart) {
        DWORD got = 0;
        if (!ReadFile(f, buf + done, (DWORD)((size_t)len.QuadPart - done), &got, NULL) || got == 0) break;
        done += got;
    }
    CloseHandle(f);
    *data = buf;
    *size = done;
    return S_OK;
}

// Converts an uncompressed AIFF/AIFC image to a WAV image. Returns MF_E_UNSUPPORTED_FORMAT-style
// failures for anything else (compressed AIFC, odd sample sizes).
static HRESULT aiff_to_wav(const uint8_t *in, size_t n, uint8_t **wav_out, size_t *wav_len) {
    if (n < 12 || memcmp(in, "FORM", 4) != 0) return E_FAIL;
    int aifc = memcmp(in + 8, "AIFC", 4) == 0;
    if (!aifc && memcmp(in + 8, "AIFF", 4) != 0) return E_FAIL;

    uint32_t channels = 0, frames = 0, bits = 0;
    double rate = 0;
    char comp[4] = { 'N', 'O', 'N', 'E' };
    const uint8_t *ssnd = NULL;
    size_t ssnd_len = 0;
    int have_comm = 0;
    size_t pos = 12;
    while (pos + 8 <= n) {
        uint32_t size = be32(in + pos + 4);
        const uint8_t *body = in + pos + 8;
        size_t avail = n - (pos + 8);
        size_t usable = size < avail ? size : avail;
        if (memcmp(in + pos, "COMM", 4) == 0 && usable >= 18) {
            channels = be16(body);
            frames = be32(body + 2);
            bits = be16(body + 6);
            rate = extended80(body + 8);
            if (aifc && usable >= 22) memcpy(comp, body + 18, 4);
            have_comm = 1;
        } else if (memcmp(in + pos, "SSND", 4) == 0 && usable >= 8) {
            uint32_t offset = be32(body);
            if (8 + (size_t)offset <= usable) {
                ssnd = body + 8 + offset;
                ssnd_len = usable - 8 - offset;
            }
        }
        pos += 8 + (size_t)size + (size & 1);
    }
    if (!have_comm || !ssnd || channels == 0 || channels > 8 || rate < 1 || rate > 1e6) return E_FAIL;

    int is_float = 0, swap = 1;
    if (!aifc || memcmp(comp, "NONE", 4) == 0 || memcmp(comp, "twos", 4) == 0) {
        // big-endian integer PCM
    } else if (memcmp(comp, "sowt", 4) == 0) {
        swap = 0;
    } else if (memcmp(comp, "fl32", 4) == 0 || memcmp(comp, "FL32", 4) == 0) {
        is_float = 1;
        if (bits != 32) return E_FAIL;
    } else {
        return MF_E_UNSUPPORTED_FORMAT;
    }
    if (bits < 1 || bits > 32) return E_FAIL;
    uint32_t cb = (bits + 7) / 8; // container bytes per sample
    uint32_t frame_bytes = cb * channels;
    size_t data_len = ssnd_len;
    if ((size_t)frames * frame_bytes < data_len) data_len = (size_t)frames * frame_bytes;
    data_len -= data_len % frame_bytes;

    int extensible = channels > 2;
    size_t header = extensible ? 68 : 44;
    uint8_t *w = (uint8_t *)malloc(header + data_len);
    if (!w) return E_OUTOFMEMORY;
    memcpy(w, "RIFF", 4); put32(w + 4, (uint32_t)(header - 8 + data_len)); memcpy(w + 8, "WAVE", 4);
    memcpy(w + 12, "fmt ", 4);
    put32(w + 16, extensible ? 40 : 16);
    put16(w + 20, extensible ? 0xFFFE : (is_float ? 3 : 1));
    put16(w + 22, channels);
    put32(w + 24, (uint32_t)(rate + 0.5));
    put32(w + 28, (uint32_t)(rate + 0.5) * frame_bytes);
    put16(w + 32, frame_bytes);
    put16(w + 34, cb * 8);
    if (extensible) {
        static const uint32_t masks[9] = { 0, 4, 3, 7, 0x33, 0x37, 0x3F, 0x13F, 0x63F };
        put16(w + 36, 22);
        put16(w + 38, cb * 8);
        put32(w + 40, masks[channels]);
        GUID sub = is_float ? LY_SUBTYPE_IEEE_FLOAT : LY_SUBTYPE_PCM;
        memcpy(w + 44, &sub, 16);
    }
    memcpy(w + header - 8, "data", 4);
    put32(w + header - 4, (uint32_t)data_len);
    uint8_t *dst = w + header;
    if (cb == 1) {
        for (size_t i = 0; i < data_len; i++) dst[i] = (uint8_t)(ssnd[i] + 128); // signed -> unsigned
    } else if (swap) {
        for (size_t i = 0; i + cb <= data_len; i += cb)
            for (uint32_t b = 0; b < cb; b++) dst[i + b] = ssnd[i + cb - 1 - b];
    } else {
        memcpy(dst, ssnd, data_len);
    }
    *wav_out = w;
    *wav_len = header + data_len;
    return S_OK;
}

// Opens a Source Reader on an AIFF/AIFC file via an in-memory WAV. Returns a failure HRESULT when
// the file is not an uncompressed AIFF (the caller keeps its original error then).
HRESULT ly_open_aiff_reader(const wchar_t *path, IMFSourceReader **reader) {
    uint8_t *file = NULL, *wav = NULL;
    size_t file_len = 0, wav_len = 0;
    HRESULT hr = read_whole_file(path, &file, &file_len);
    if (FAILED(hr)) return hr;
    hr = aiff_to_wav(file, file_len, &wav, &wav_len);
    free(file);
    if (FAILED(hr)) return hr;

    HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, wav_len);
    if (!mem) { free(wav); return E_OUTOFMEMORY; }
    void *locked = GlobalLock(mem);
    memcpy(locked, wav, wav_len);
    GlobalUnlock(mem);
    free(wav);
    IStream *stream = NULL;
    hr = CreateStreamOnHGlobal(mem, TRUE, &stream); // the stream owns and frees the memory
    if (FAILED(hr)) { GlobalFree(mem); return hr; }
    IMFByteStream *bytes = NULL;
    hr = MFCreateMFByteStreamOnStream(stream, &bytes);
    IStream_Release(stream);
    if (FAILED(hr)) return hr;
    hr = MFCreateSourceReaderFromByteStream(bytes, NULL, reader);
    IMFByteStream_Release(bytes);
    return hr;
}
