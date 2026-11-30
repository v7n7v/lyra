// Media Foundation decoding (Source Reader) and tag reading. See lyra_winaudio.h for the contract.
#include "lyra_internal.h"
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <shobjidl.h>
#include <shlobj.h>
#include <propvarutil.h>
#include <string.h>
#include <stdlib.h>

// MARK: - Media Foundation lifetime

// Media Foundation is started lazily on first use and then stays started for the life of the process:
// MFStartup / MFShutdown per decoder open is real work (and a shutdown racing another thread's open is
// a hazard), while an idle started MF costs nothing. The OS tears it down at process exit.
static SRWLOCK g_mf_lock = SRWLOCK_INIT;
static int g_mf_started = 0;

HRESULT ly_mf_acquire(void) {
    HRESULT hr = S_OK;
    AcquireSRWLockExclusive(&g_mf_lock);
    if (!g_mf_started) {
        hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
        if (SUCCEEDED(hr)) g_mf_started = 1;
    }
    ReleaseSRWLockExclusive(&g_mf_lock);
    return hr;
}

void ly_mf_release(void) {} // intentionally empty: see above

// MARK: - Decoder

struct lyra_decoder {
    IMFSourceReader *reader;
    uint32_t target_rate;
    uint32_t source_rate;
    uint32_t source_channels;
    int64_t duration;
    int64_t exact_frames;  // declared length at target_rate (gapless metadata), -1 when unknown
    int64_t skip_remaining;   // priming frames still to drop from the front (target_rate)
    int64_t limit_remaining;  // frames still allowed out (after the skip); -1 = no limit
    int64_t pulled;           // frames the reader produced so far (target_rate), for gap detection
    float *pending;        // decoded interleaved stereo frames that did not fit the caller's buffer
    int64_t pending_pos;   // frames already handed out
    int64_t pending_count; // frames held
    int64_t pending_cap;   // capacity in frames
    int eos;
    HRESULT sticky_error; // a stream error that ends decoding for good (e.g. a gap too large to fill)
    int32_t resampler_quality; // -1 when no tunable resampler was found in the reader's chain
    int32_t transform_count;
    int com;               // ly_com_enter result for the opening thread (informational)
};

static HRESULT set_float_stereo_type(IMFSourceReader *reader, uint32_t rate) {
    IMFMediaType *type = NULL;
    HRESULT hr = MFCreateMediaType(&type);
    if (FAILED(hr)) return hr;
    IMFMediaType_SetGUID(type, &LY_MF_MT_MAJOR_TYPE, &LY_MFMediaType_Audio);
    IMFMediaType_SetGUID(type, &LY_MF_MT_SUBTYPE, &LY_MFAudioFormat_Float);
    IMFMediaType_SetUINT32(type, &LY_MF_MT_AUDIO_NUM_CHANNELS, 2);
    IMFMediaType_SetUINT32(type, &LY_MF_MT_AUDIO_SAMPLES_PER_SECOND, rate);
    IMFMediaType_SetUINT32(type, &LY_MF_MT_AUDIO_BITS_PER_SAMPLE, 32);
    IMFMediaType_SetUINT32(type, &LY_MF_MT_AUDIO_BLOCK_ALIGNMENT, 8);
    IMFMediaType_SetUINT32(type, &LY_MF_MT_AUDIO_AVG_BYTES_PER_SECOND, rate * 8);
    IMFMediaType_SetUINT32(type, &LY_MF_MT_ALL_SAMPLES_INDEPENDENT, 1);
    hr = IMFSourceReader_SetCurrentMediaType(reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, NULL, type);
    IMFMediaType_Release(type);
    return hr;
}

// The Source Reader inserts its own Audio Resampler (and, for compressed sources, a decoder MFT).
// Walk the transforms on the audio stream and raise the resampler's filter quality. The override
// LYRA_RESAMPLER_QUALITY=<n> picks another value; 0 leaves the Windows default untouched.
static void tune_resampler(lyra_decoder *d) {
    d->resampler_quality = -1;
    int32_t quality = 60;
    char env[16];
    if (GetEnvironmentVariableA("LYRA_RESAMPLER_QUALITY", env, sizeof(env)) > 0) quality = atoi(env);
    IMFSourceReaderEx *ex = NULL;
    if (FAILED(IMFSourceReader_QueryInterface(d->reader, &LY_IID_IMFSourceReaderEx, (void **)&ex))) return;
    for (DWORD i = 0; i < 16; i++) {
        GUID category;
        IMFTransform *xf = NULL;
        if (FAILED(IMFSourceReaderEx_GetTransformForStream(ex, MF_SOURCE_READER_FIRST_AUDIO_STREAM, i, &category, &xf))) break;
        d->transform_count++;
        IPropertyStore *props = NULL;
        if (SUCCEEDED(IMFTransform_QueryInterface(xf, &LY_IID_IPropertyStore, (void **)&props))) {
            PROPVARIANT pv;
            PropVariantInit(&pv);
            if (SUCCEEDED(IPropertyStore_GetValue(props, &LY_MFPKEY_WMRESAMP_FILTERQUALITY, &pv)) && pv.vt == VT_I4) {
                d->resampler_quality = pv.lVal; // the Windows default
                if (quality > 0) {
                    PROPVARIANT set;
                    PropVariantInit(&set);
                    set.vt = VT_I4;
                    set.lVal = quality;
                    if (SUCCEEDED(IPropertyStore_SetValue(props, &LY_MFPKEY_WMRESAMP_FILTERQUALITY, &set))) {
                        IPropertyStore_Commit(props);
                        PROPVARIANT now;
                        PropVariantInit(&now);
                        if (SUCCEEDED(IPropertyStore_GetValue(props, &LY_MFPKEY_WMRESAMP_FILTERQUALITY, &now)) && now.vt == VT_I4)
                            d->resampler_quality = now.lVal;
                        PropVariantClear(&now);
                    }
                }
            }
            PropVariantClear(&pv);
            IPropertyStore_Release(props);
        }
        IMFTransform_Release(xf);
    }
    IMFSourceReaderEx_Release(ex);
}

int32_t lyra_decoder_resampler_info(lyra_decoder *d, int32_t *transform_count) {
    if (transform_count) *transform_count = d ? d->transform_count : 0;
    return d ? d->resampler_quality : -1;
}

// A Source Reader on `path`. Paths with the extended-length prefix (used beyond MAX_PATH) are not
// understood as URLs by every Media Foundation source, so those fall back to a file byte stream (which
// remembers the file name, what format detection keys on).
static HRESULT create_reader(const wchar_t *path, IMFSourceReader **reader) {
    HRESULT hr = MFCreateSourceReaderFromURL(path, NULL, reader);
    if (FAILED(hr) && wcsncmp(path, L"\\\\?\\", 4) == 0) {
        IMFByteStream *bytes = NULL;
        HRESULT hr2 = MFCreateFile(MF_ACCESSMODE_READ, MF_OPENMODE_FAIL_IF_NOT_EXIST, MF_FILEFLAGS_NONE, path, &bytes);
        if (SUCCEEDED(hr2)) {
            hr2 = MFCreateSourceReaderFromByteStream(bytes, NULL, reader);
            IMFByteStream_Release(bytes);
        }
        if (SUCCEEDED(hr2)) hr = S_OK;
    }
    return hr;
}

// Reads the container's declared priming / padding (see lyra_gapless.c) and turns it into frames at the
// decoder's output rate: a skip at the front and an exact total length.
//
// A declaration is only trusted when the stream it describes (priming + length + padding) agrees with the
// duration Media Foundation reports for the file, to a few percent: a stale or hand-edited tag would
// otherwise cut real audio. The counts are in samples at the *decoder's* rate, which can differ from the
// container's timescale (HE-AAC: the mdhd timescale is the core rate while the decoder outputs double), so
// the rate that makes the declaration fit the duration is the one used to scale it. A declaration that fits
// no plausible rate is ignored (the file decodes untrimmed).
static int gapless_fits(const ly_gapless *g, int64_t duration, uint32_t rate) {
    if (rate == 0) return 0;
    if (g->total_frames < 0) return 1; // nothing to cross-check (an MP3 with only the silent Info frame)
    if (g->skip_frames > g->total_frames) return 0;
    double expected = (double)duration * (double)rate / 1e7;
    double tolerance = expected * 0.03;
    if (tolerance < 2304.0) tolerance = 2304.0; // two MP3 / AAC frames: container durations are frame-granular
    double total = (double)g->total_frames;
    if (g->total_is_lower_bound) return total <= expected + tolerance && total >= expected - tolerance - 4096.0;
    return total >= expected - tolerance && total <= expected + tolerance;
}

static void apply_gapless(lyra_decoder *d, const wchar_t *path) {
    ly_gapless g;
    if (!ly_read_gapless(path, &g) || g.rate == 0 || d->target_rate == 0) return;
    if (d->duration > 0) {
        const uint32_t candidates[4] = { g.rate, d->source_rate, g.rate * 2, g.rate / 2 };
        uint32_t chosen = 0;
        for (int i = 0; i < 4 && !chosen; i++)
            if (gapless_fits(&g, d->duration, candidates[i])) chosen = candidates[i];
        if (!chosen) return; // contradicts the file: decode it untrimmed
        g.rate = chosen;
    }
    double scale = (double)d->target_rate / (double)g.rate;
    d->skip_remaining = (int64_t)((double)g.skip_frames * scale + 0.5);
    if (g.length_frames >= 0) {
        d->exact_frames = (int64_t)((double)g.length_frames * scale + 0.5);
        d->limit_remaining = d->exact_frames;
        d->duration = (int64_t)((double)g.length_frames * 1e7 / (double)g.rate + 0.5);
    }
}

static lyra_decoder *open_internal(const wchar_t *path, uint32_t target_rate, int32_t *hr_out) {
    if (hr_out) *hr_out = S_OK;
    if (!path) {
        if (hr_out) *hr_out = E_INVALIDARG;
        return NULL;
    }
    int com = ly_com_enter();
    HRESULT hr = ly_mf_acquire();
    if (FAILED(hr)) {
        ly_com_leave(com);
        if (hr_out) *hr_out = hr;
        return NULL;
    }
    lyra_decoder *d = (lyra_decoder *)calloc(1, sizeof(lyra_decoder));
    if (!d) {
        ly_mf_release();
        ly_com_leave(com);
        if (hr_out) *hr_out = E_OUTOFMEMORY;
        return NULL;
    }
    d->target_rate = target_rate;
    d->exact_frames = -1;
    d->limit_remaining = -1;
    hr = create_reader(path, &d->reader);
    if (FAILED(hr)) {
        // No AIFF handler in Media Foundation: retry through an in-memory WAV conversion.
        IMFSourceReader *aiff_reader = NULL;
        HRESULT aiff_hr = ly_open_aiff_reader(path, &aiff_reader);
        if (SUCCEEDED(aiff_hr)) {
            d->reader = aiff_reader;
            hr = S_OK;
        } else if (aiff_hr == MF_E_UNSUPPORTED_FORMAT) {
            hr = aiff_hr; // an AIFC compression we do not decode (ima4): say so rather than a generic open error
        }
    }
    if (SUCCEEDED(hr)) {
        IMFSourceReader_SetStreamSelection(d->reader, MF_SOURCE_READER_ALL_STREAMS, FALSE);
        hr = IMFSourceReader_SetStreamSelection(d->reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, TRUE);
    }
    if (SUCCEEDED(hr)) {
        IMFMediaType *native = NULL;
        if (SUCCEEDED(IMFSourceReader_GetNativeMediaType(d->reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, &native))) {
            UINT32 v = 0;
            if (SUCCEEDED(IMFMediaType_GetUINT32(native, &LY_MF_MT_AUDIO_SAMPLES_PER_SECOND, &v))) d->source_rate = v;
            if (SUCCEEDED(IMFMediaType_GetUINT32(native, &LY_MF_MT_AUDIO_NUM_CHANNELS, &v))) d->source_channels = v;
            IMFMediaType_Release(native);
        }
        PROPVARIANT pv;
        PropVariantInit(&pv);
        if (SUCCEEDED(IMFSourceReader_GetPresentationAttribute(d->reader, MF_SOURCE_READER_MEDIASOURCE,
                                                                &LY_MF_PD_DURATION, &pv)) && pv.vt == VT_UI8)
            d->duration = (int64_t)pv.uhVal.QuadPart;
        PropVariantClear(&pv);
        if (target_rate == 0) { // native-rate open
            target_rate = d->source_rate > 0 ? d->source_rate : 48000;
            d->target_rate = target_rate;
        }
        apply_gapless(d, path);
        hr = set_float_stereo_type(d->reader, target_rate);
        if (SUCCEEDED(hr)) tune_resampler(d);
    }
    if (FAILED(hr)) {
        if (hr_out) *hr_out = hr;
        lyra_decoder_close(d);
        ly_com_leave(com);
        return NULL;
    }
    ly_com_leave(com);
    return d;
}

lyra_decoder *lyra_decoder_open(const wchar_t *path, uint32_t target_rate, int32_t *hr_out) {
    if (target_rate == 0) {
        if (hr_out) *hr_out = E_INVALIDARG;
        return NULL;
    }
    return open_internal(path, target_rate, hr_out);
}

lyra_decoder *lyra_decoder_open_native_rate(const wchar_t *path, int32_t *hr_out) {
    return open_internal(path, 0, hr_out);
}

int64_t lyra_decoder_exact_frames(lyra_decoder *d) { return d ? d->exact_frames : -1; }

void lyra_decoder_source_info(lyra_decoder *d, uint32_t *source_rate, uint32_t *source_channels,
                              int64_t *duration_100ns) {
    if (source_rate) *source_rate = d ? d->source_rate : 0;
    if (source_channels) *source_channels = d ? d->source_channels : 0;
    if (duration_100ns) *duration_100ns = d ? d->duration : 0;
}

static int pending_reserve(lyra_decoder *d, int64_t frames) {
    if (frames <= d->pending_cap) return 1;
    float *p = (float *)realloc(d->pending, (size_t)frames * 2 * sizeof(float));
    if (!p) return 0;
    d->pending = p;
    d->pending_cap = frames;
    return 1;
}

// Checks that the reader still delivers interleaved stereo float at the target rate; if not, sets that
// type again. *matched is 1 when the type was already right.
static HRESULT verify_output_type(lyra_decoder *d, int *matched) {
    *matched = 0;
    IMFMediaType *type = NULL;
    HRESULT hr = IMFSourceReader_GetCurrentMediaType(d->reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, &type);
    if (SUCCEEDED(hr)) {
        GUID subtype;
        UINT32 channels = 0, rate = 0;
        if (SUCCEEDED(IMFMediaType_GetGUID(type, &LY_MF_MT_SUBTYPE, &subtype)) &&
            SUCCEEDED(IMFMediaType_GetUINT32(type, &LY_MF_MT_AUDIO_NUM_CHANNELS, &channels)) &&
            SUCCEEDED(IMFMediaType_GetUINT32(type, &LY_MF_MT_AUDIO_SAMPLES_PER_SECOND, &rate)) &&
            memcmp(&subtype, &LY_MFAudioFormat_Float, sizeof(GUID)) == 0 && channels == 2 && rate == d->target_rate)
            *matched = 1;
        IMFMediaType_Release(type);
    }
    if (*matched) return S_OK;
    return set_float_stereo_type(d->reader, d->target_rate);
}

// The longest hole a STREAMTICK gap may be filled with (seconds of silence); anything longer is a bogus
// timestamp or a broken file and ends the read with an error instead.
#define LY_MAX_GAP_SECONDS 5

// Hands `frames` interleaved stereo frames (`data`, 8 bytes each) of reader output to the caller: the
// gapless skip and length limit apply here, so decoded audio and gap filler are trimmed identically. What
// does not fit `out` (room for `max_frames - *written`) is parked in `pending`.
static HRESULT emit_frames(lyra_decoder *d, const BYTE *data, int64_t frames, float *out, int64_t max_frames, int64_t *written) {
    d->pulled += frames;
    int64_t drop = frames < d->skip_remaining ? frames : d->skip_remaining;
    d->skip_remaining -= drop;
    data += drop * 8;
    frames -= drop;
    if (d->limit_remaining >= 0) {
        if (frames >= d->limit_remaining) { frames = d->limit_remaining; d->eos = 1; }
        d->limit_remaining -= frames;
    }
    int64_t direct = frames < max_frames - *written ? frames : max_frames - *written;
    memcpy(out + *written * 2, data, (size_t)direct * 8);
    *written += direct;
    if (frames > direct) {
        int64_t rest = frames - direct;
        if (!pending_reserve(d, rest)) return E_OUTOFMEMORY;
        memcpy(d->pending, data + direct * 8, (size_t)rest * 8);
        d->pending_count = rest;
        d->pending_pos = 0;
    }
    return S_OK;
}

int64_t lyra_decoder_read(lyra_decoder *d, float *out, int64_t max_frames) {
    if (!d || !out || max_frames < 0) return (int64_t)E_INVALIDARG;
    int com = ly_com_enter();
    int64_t written = 0;
    HRESULT error = S_OK;
    while (written < max_frames) {
        if (d->pending_pos < d->pending_count) {
            int64_t n = d->pending_count - d->pending_pos;
            if (n > max_frames - written) n = max_frames - written;
            memcpy(out + written * 2, d->pending + d->pending_pos * 2, (size_t)n * 2 * sizeof(float));
            d->pending_pos += n;
            written += n;
            continue;
        }
        d->pending_pos = d->pending_count = 0;
        if (d->sticky_error) { error = d->sticky_error; break; }
        if (d->eos) break;
        DWORD flags = 0;
        LONGLONG timestamp = 0;
        IMFSample *sample = NULL;
        HRESULT hr = IMFSourceReader_ReadSample(d->reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, NULL, &flags, &timestamp, &sample);
        if (FAILED(hr)) { error = hr; break; }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) d->eos = 1;
        if (flags & MF_SOURCE_READERF_ERROR) { error = E_FAIL; if (sample) IMFSample_Release(sample); break; }
        if (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) {
            // The reader's output type changed mid-stream (a decoder re-initialised). If it is no longer
            // stereo float at the target rate, put it back; samples delivered under an unknown type are dropped.
            int matched = 0;
            hr = verify_output_type(d, &matched);
            if (FAILED(hr)) { error = hr; if (sample) IMFSample_Release(sample); break; }
            if (!matched) {
                if (sample) { IMFSample_Release(sample); sample = NULL; }
                continue;
            }
        }
        if ((flags & MF_SOURCE_READERF_STREAMTICK) && !sample) {
            // A gap in the stream: `timestamp` is where data resumes. Keep the timeline aligned by emitting
            // silence for the hole, through the same trim accounting as decoded audio.
            int64_t expected = (int64_t)((double)d->pulled * 1e7 / (double)d->target_rate);
            int64_t hole = (int64_t)((double)(timestamp - expected) * (double)d->target_rate / 1e7);
            if (hole > (int64_t)d->target_rate * LY_MAX_GAP_SECONDS) {
                error = MF_E_INVALID_TIMESTAMP;
                d->sticky_error = error; // fail at this point on every read, whatever the buffer boundaries
                d->eos = 1;
                break;
            }
            if (hole > 0) {
                BYTE *silence = (BYTE *)calloc((size_t)hole, 8);
                if (!silence) { error = E_OUTOFMEMORY; break; }
                HRESULT filled = emit_frames(d, silence, hole, out, max_frames, &written);
                free(silence);
                if (FAILED(filled)) { error = filled; break; }
            }
            continue;
        }
        if (!sample) continue;
        IMFMediaBuffer *buffer = NULL;
        hr = IMFSample_ConvertToContiguousBuffer(sample, &buffer);
        if (SUCCEEDED(hr)) {
            BYTE *data = NULL;
            DWORD length = 0;
            hr = IMFMediaBuffer_Lock(buffer, &data, NULL, &length);
            if (SUCCEEDED(hr)) {
                // Drops the priming at the front and stops at the declared length (gapless trimming).
                error = emit_frames(d, data, (int64_t)(length / 8), out, max_frames, &written);
                IMFMediaBuffer_Unlock(buffer);
            } else {
                error = hr;
            }
            IMFMediaBuffer_Release(buffer);
        } else {
            error = hr;
        }
        IMFSample_Release(sample);
        if (FAILED(error)) break;
    }
    ly_com_leave(com);
    if (written == 0 && FAILED(error)) return (int64_t)error;
    return written;
}

void lyra_decoder_close(lyra_decoder *d) {
    if (!d) return;
    if (d->reader) IMFSourceReader_Release(d->reader);
    free(d->pending);
    free(d);
    ly_mf_release();
}

// MARK: - Tags

// Appends `src` (UTF-16) to the growing wide string `*buffer`, preceded by ", " when non-empty.
static int append_joined(wchar_t **buffer, size_t *length, const wchar_t *src) {
    size_t add = wcslen(src);
    size_t sep = *length > 0 ? 2 : 0;
    wchar_t *grown = (wchar_t *)realloc(*buffer, (*length + sep + add + 1) * sizeof(wchar_t));
    if (!grown) return 0;
    *buffer = grown;
    if (sep) { grown[*length] = L','; grown[*length + 1] = L' '; }
    memcpy(grown + *length + sep, src, add * sizeof(wchar_t));
    *length += sep + add;
    grown[*length] = 0;
    return 1;
}

static void variant_to_utf8(const PROPVARIANT *pv, char *dst, int32_t capacity) {
    if (!dst || capacity <= 0) return;
    dst[0] = 0;
    wchar_t *joined = NULL;
    size_t length = 0;
    if (pv->vt == VT_LPWSTR && pv->pwszVal) {
        append_joined(&joined, &length, pv->pwszVal);
    } else if (pv->vt == (VT_VECTOR | VT_LPWSTR)) {
        for (ULONG i = 0; i < pv->calpwstr.cElems; i++) {
            const wchar_t *s = pv->calpwstr.pElems[i];
            if (s && s[0]) append_joined(&joined, &length, s);
        }
    } else if (pv->vt == VT_BSTR && pv->bstrVal) {
        append_joined(&joined, &length, pv->bstrVal);
    }
    if (joined) {
        ly_utf8_copy(joined, dst, capacity);
        free(joined);
    }
}

static int32_t read_tag_set(const wchar_t *path, char *title_utf8, int32_t title_capacity,
                           char *artist_utf8, int32_t artist_capacity,
                           char *genre_utf8, int32_t genre_capacity) {
    if (title_utf8 && title_capacity > 0) title_utf8[0] = 0;
    if (artist_utf8 && artist_capacity > 0) artist_utf8[0] = 0;
    if (genre_utf8 && genre_capacity > 0) genre_utf8[0] = 0;
    if (!path) return (int32_t)E_INVALIDARG;
    int com = ly_com_enter();
    IPropertyStore *store = NULL;
    // Shell parsing names want backslashes (callers often hand over forward-slash paths).
    size_t path_len = wcslen(path);
    wchar_t *normalized = (wchar_t *)malloc((path_len + 1) * sizeof(wchar_t));
    if (!normalized) { ly_com_leave(com); return (int32_t)E_OUTOFMEMORY; }
    for (size_t i = 0; i <= path_len; i++) normalized[i] = path[i] == L'/' ? L'\\' : path[i];
    // LYRA_TAGS_FORCE_MEDIA_SOURCE=1 skips the shell and goes straight to the media-source fallback below
    // (to exercise it on ordinary paths).
    char force[8];
    int force_source = GetEnvironmentVariableA("LYRA_TAGS_FORCE_MEDIA_SOURCE", force, sizeof(force)) > 0 && force[0] == '1';
    HRESULT hr = force_source ? E_NOTIMPL
        : SHGetPropertyStoreFromParsingName(normalized, NULL, GPS_DEFAULT, &LY_IID_IPropertyStore, (void **)&store);
    IMFSourceReader *reader = NULL; // keeps the media source (and so the fallback's property store) alive
    if (FAILED(hr) && (force_source || wcsncmp(normalized, L"\\\\?\\", 4) == 0) && SUCCEEDED(ly_mf_acquire())) {
        // The shell cannot parse extended-length (beyond MAX_PATH) names; the media source's own property
        // handler can read the same tags from a file opened by handle. The store reads through the source,
        // which the reader shuts down when it is released, so the reader must outlive the reads below.
        if (SUCCEEDED(create_reader(normalized, &reader))) {
            IPropertyStore *via_source = NULL;
            if (SUCCEEDED(IMFSourceReader_GetServiceForStream(reader, MF_SOURCE_READER_MEDIASOURCE, &LY_MF_PROPERTY_HANDLER_SERVICE,
                                                              &LY_IID_IPropertyStore, (void **)&via_source)) && via_source) {
                store = via_source;
                hr = S_OK;
            }
        }
    }
    free(normalized);
    if (SUCCEEDED(hr)) {
        PROPVARIANT pv;
        PropVariantInit(&pv);
        if (title_utf8 && SUCCEEDED(IPropertyStore_GetValue(store, &LY_PKEY_Title, &pv))) variant_to_utf8(&pv, title_utf8, title_capacity);
        PropVariantClear(&pv);
        PropVariantInit(&pv);
        if (artist_utf8 && SUCCEEDED(IPropertyStore_GetValue(store, &LY_PKEY_Music_Artist, &pv))) variant_to_utf8(&pv, artist_utf8, artist_capacity);
        PropVariantClear(&pv);
        PropVariantInit(&pv);
        if (genre_utf8 && SUCCEEDED(IPropertyStore_GetValue(store, &LY_PKEY_Music_Genre, &pv))) variant_to_utf8(&pv, genre_utf8, genre_capacity);
        PropVariantClear(&pv);
        IPropertyStore_Release(store);
    }
    if (reader) IMFSourceReader_Release(reader);
    ly_com_leave(com);
    return FAILED(hr) ? (int32_t)hr : 0;
}

int32_t lyra_read_tags(const wchar_t *path, char *title_utf8, int32_t title_capacity,
                       char *artist_utf8, int32_t artist_capacity) {
    return read_tag_set(path, title_utf8, title_capacity, artist_utf8, artist_capacity, NULL, 0);
}

int32_t lyra_read_genre(const wchar_t *path, char *genre_utf8, int32_t genre_capacity) {
    return read_tag_set(path, NULL, 0, NULL, 0, genre_utf8, genre_capacity);
}
