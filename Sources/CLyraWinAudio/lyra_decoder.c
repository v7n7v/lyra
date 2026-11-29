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

static SRWLOCK g_mf_lock = SRWLOCK_INIT;
static int g_mf_refs = 0;

HRESULT ly_mf_acquire(void) {
    HRESULT hr = S_OK;
    AcquireSRWLockExclusive(&g_mf_lock);
    if (g_mf_refs == 0) hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (SUCCEEDED(hr)) g_mf_refs++;
    ReleaseSRWLockExclusive(&g_mf_lock);
    return hr;
}

void ly_mf_release(void) {
    AcquireSRWLockExclusive(&g_mf_lock);
    if (g_mf_refs > 0 && --g_mf_refs == 0) MFShutdown();
    ReleaseSRWLockExclusive(&g_mf_lock);
}

// MARK: - Decoder

struct lyra_decoder {
    IMFSourceReader *reader;
    uint32_t target_rate;
    uint32_t source_rate;
    uint32_t source_channels;
    int64_t duration;
    float *pending;        // decoded interleaved stereo frames that did not fit the caller's buffer
    int64_t pending_pos;   // frames already handed out
    int64_t pending_count; // frames held
    int64_t pending_cap;   // capacity in frames
    int eos;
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

lyra_decoder *lyra_decoder_open(const wchar_t *path, uint32_t target_rate, int32_t *hr_out) {
    if (hr_out) *hr_out = S_OK;
    if (!path || target_rate == 0) {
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
    hr = MFCreateSourceReaderFromURL(path, NULL, &d->reader);
    if (FAILED(hr)) {
        // No AIFF handler in Media Foundation: retry through an in-memory WAV conversion.
        IMFSourceReader *aiff_reader = NULL;
        if (SUCCEEDED(ly_open_aiff_reader(path, &aiff_reader))) {
            d->reader = aiff_reader;
            hr = S_OK;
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
        if (d->eos) break;
        DWORD flags = 0;
        IMFSample *sample = NULL;
        HRESULT hr = IMFSourceReader_ReadSample(d->reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, NULL, &flags, NULL, &sample);
        if (FAILED(hr)) { error = hr; break; }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) d->eos = 1;
        if (flags & MF_SOURCE_READERF_ERROR) { error = E_FAIL; if (sample) IMFSample_Release(sample); break; }
        if (!sample) continue;
        IMFMediaBuffer *buffer = NULL;
        hr = IMFSample_ConvertToContiguousBuffer(sample, &buffer);
        if (SUCCEEDED(hr)) {
            BYTE *data = NULL;
            DWORD length = 0;
            hr = IMFMediaBuffer_Lock(buffer, &data, NULL, &length);
            if (SUCCEEDED(hr)) {
                int64_t frames = (int64_t)(length / 8);
                int64_t direct = frames < max_frames - written ? frames : max_frames - written;
                memcpy(out + written * 2, data, (size_t)direct * 8);
                written += direct;
                if (frames > direct) {
                    int64_t rest = frames - direct;
                    if (pending_reserve(d, rest)) {
                        memcpy(d->pending, data + direct * 8, (size_t)rest * 8);
                        d->pending_count = rest;
                        d->pending_pos = 0;
                    } else {
                        error = E_OUTOFMEMORY;
                    }
                }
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

int32_t lyra_read_tags(const wchar_t *path, char *title_utf8, int32_t title_capacity,
                       char *artist_utf8, int32_t artist_capacity) {
    if (title_utf8 && title_capacity > 0) title_utf8[0] = 0;
    if (artist_utf8 && artist_capacity > 0) artist_utf8[0] = 0;
    if (!path) return (int32_t)E_INVALIDARG;
    int com = ly_com_enter();
    IPropertyStore *store = NULL;
    // Shell parsing names want backslashes (callers often hand over forward-slash paths).
    size_t path_len = wcslen(path);
    wchar_t *normalized = (wchar_t *)malloc((path_len + 1) * sizeof(wchar_t));
    if (!normalized) { ly_com_leave(com); return (int32_t)E_OUTOFMEMORY; }
    for (size_t i = 0; i <= path_len; i++) normalized[i] = path[i] == L'/' ? L'\\' : path[i];
    HRESULT hr = SHGetPropertyStoreFromParsingName(normalized, NULL, GPS_DEFAULT, &LY_IID_IPropertyStore, (void **)&store);
    free(normalized);
    if (SUCCEEDED(hr)) {
        PROPVARIANT pv;
        PropVariantInit(&pv);
        if (SUCCEEDED(IPropertyStore_GetValue(store, &LY_PKEY_Title, &pv))) variant_to_utf8(&pv, title_utf8, title_capacity);
        PropVariantClear(&pv);
        PropVariantInit(&pv);
        if (SUCCEEDED(IPropertyStore_GetValue(store, &LY_PKEY_Music_Artist, &pv))) variant_to_utf8(&pv, artist_utf8, artist_capacity);
        PropVariantClear(&pv);
        IPropertyStore_Release(store);
    }
    ly_com_leave(com);
    return FAILED(hr) ? (int32_t)hr : 0;
}
