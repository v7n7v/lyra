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

// G.711 expansion (the Sun reference tables' arithmetic): 8-bit companded -> 16-bit linear.
static int16_t ulaw_to_pcm(uint8_t u) {
    u = (uint8_t)~u;
    int t = ((u & 0x0F) << 3) + 0x84;
    t <<= (u & 0x70) >> 4;
    return (int16_t)((u & 0x80) ? (0x84 - t) : (t - 0x84));
}

static int16_t alaw_to_pcm(uint8_t a) {
    a ^= 0x55;
    int t = (a & 0x0F) << 4;
    int seg = (a & 0x70) >> 4;
    if (seg == 0) t += 8;
    else if (seg == 1) t += 0x108;
    else { t += 0x108; t <<= seg - 1; }
    return (int16_t)((a & 0x80) ? t : -t);
}

// Converts an AIFF/AIFC image to a WAV image: integer PCM (any width, either byte order), float 32 / 64
// (converted to float32) and G.711 mu-law / A-law (expanded to 16-bit). Returns MF_E_UNSUPPORTED_FORMAT
// for any other AIFC compression (ima4 is not supported) and E_FAIL for malformed files.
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

    // Input encodings: big-endian integer PCM (NONE / twos), little-endian (sowt), float 32 / 64, G.711.
    enum { PCM_BE, PCM_LE, FLOAT32, FLOAT64, ULAW, ALAW } mode = PCM_BE;
    if (!aifc || memcmp(comp, "NONE", 4) == 0 || memcmp(comp, "twos", 4) == 0) {
        mode = PCM_BE;
    } else if (memcmp(comp, "sowt", 4) == 0) {
        mode = PCM_LE;
    } else if (memcmp(comp, "fl32", 4) == 0 || memcmp(comp, "FL32", 4) == 0) {
        mode = FLOAT32;
        if (bits != 32) return E_FAIL;
    } else if (memcmp(comp, "fl64", 4) == 0 || memcmp(comp, "FL64", 4) == 0) {
        mode = FLOAT64;
        if (bits != 64) return E_FAIL;
    } else if (memcmp(comp, "ulaw", 4) == 0 || memcmp(comp, "ULAW", 4) == 0) {
        mode = ULAW;
    } else if (memcmp(comp, "alaw", 4) == 0 || memcmp(comp, "ALAW", 4) == 0) {
        mode = ALAW;
    } else {
        // ima4 (Apple IMA ADPCM) and anything else: recognised as AIFC but not decodable here.
        return MF_E_UNSUPPORTED_FORMAT;
    }
    if (mode != FLOAT64 && (bits < 1 || bits > 32)) return E_FAIL;
    if (mode == FLOAT64 && bits != 64) return E_FAIL;
    uint32_t in_cb = (mode == ULAW || mode == ALAW) ? 1 : (bits + 7) / 8; // container bytes per input sample
    uint32_t in_frame = in_cb * channels;
    size_t in_len = ssnd_len;
    if ((size_t)frames * in_frame < in_len) in_len = (size_t)frames * in_frame;
    in_len -= in_len % in_frame;
    size_t samples = in_len / in_cb;

    // Output: float32 for the float modes, 16-bit PCM for G.711, otherwise the same integer width.
    int is_float = (mode == FLOAT32 || mode == FLOAT64);
    uint32_t cb = is_float ? 4 : (mode == ULAW || mode == ALAW) ? 2 : in_cb;
    uint32_t frame_bytes = cb * channels;
    size_t data_len = samples * cb;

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
    switch (mode) {
    case PCM_BE:
        if (cb == 1) {
            for (size_t i = 0; i < data_len; i++) dst[i] = (uint8_t)(ssnd[i] + 128); // signed -> unsigned
        } else {
            for (size_t i = 0; i + cb <= data_len; i += cb)
                for (uint32_t b = 0; b < cb; b++) dst[i + b] = ssnd[i + cb - 1 - b];
        }
        break;
    case PCM_LE:
        if (cb == 1) for (size_t i = 0; i < data_len; i++) dst[i] = (uint8_t)(ssnd[i] + 128);
        else memcpy(dst, ssnd, data_len);
        break;
    case FLOAT32:
        for (size_t i = 0; i < samples; i++)
            for (uint32_t b = 0; b < 4; b++) dst[i * 4 + b] = ssnd[i * 4 + 3 - b];
        break;
    case FLOAT64:
        for (size_t i = 0; i < samples; i++) {
            uint64_t raw = ((uint64_t)be32(ssnd + i * 8) << 32) | be32(ssnd + i * 8 + 4);
            double d;
            memcpy(&d, &raw, 8);
            float f = (float)d;
            memcpy(dst + i * 4, &f, 4);
        }
        break;
    case ULAW:
    case ALAW:
        for (size_t i = 0; i < samples; i++) {
            int16_t v = mode == ULAW ? ulaw_to_pcm(ssnd[i]) : alaw_to_pcm(ssnd[i]);
            put16(dst + i * 2, (uint16_t)v);
        }
        break;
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
