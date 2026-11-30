// TEST-ONLY: Sink Writer encoding and tag writing for the decoder tests. See lyra_testsupport.h.
#include "lyra_ts_internal.h"
#include "lyra_testsupport.h"
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#include <shobjidl.h>
#include <shlobj.h>
#include <propvarutil.h>
#include <string.h>
#include <stdlib.h>

LY_GUID(LY_IID_IMFTransform, 0xBF94C121, 0x5B05, 0x4E6F, 0x80, 0x00, 0xBA, 0x59, 0x89, 0x61, 0x41, 0x4D);

static HRESULT make_pcm_type(IMFMediaType **out, uint32_t rate) {
    IMFMediaType *t = NULL;
    HRESULT hr = MFCreateMediaType(&t);
    if (FAILED(hr)) return hr;
    IMFMediaType_SetGUID(t, &LY_MF_MT_MAJOR_TYPE, &LY_MFMediaType_Audio);
    IMFMediaType_SetGUID(t, &LY_MF_MT_SUBTYPE, &LY_MFAudioFormat_PCM);
    IMFMediaType_SetUINT32(t, &LY_MF_MT_AUDIO_NUM_CHANNELS, 2);
    IMFMediaType_SetUINT32(t, &LY_MF_MT_AUDIO_SAMPLES_PER_SECOND, rate);
    IMFMediaType_SetUINT32(t, &LY_MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    IMFMediaType_SetUINT32(t, &LY_MF_MT_AUDIO_BLOCK_ALIGNMENT, 4);
    IMFMediaType_SetUINT32(t, &LY_MF_MT_AUDIO_AVG_BYTES_PER_SECOND, rate * 4);
    IMFMediaType_SetUINT32(t, &LY_MF_MT_ALL_SAMPLES_INDEPENDENT, 1);
    *out = t;
    return S_OK;
}

// Asks the installed encoder for `subtype` which stereo output types it offers at `rate` and clones
// the first one (the encoders reject hand-built types that miss their private attributes).
static HRESULT pick_encoder_type(const GUID *subtype, uint32_t rate, IMFMediaType *pcm, IMFMediaType **out) {
    MFT_REGISTER_TYPE_INFO info;
    info.guidMajorType = LY_MFMediaType_Audio;
    info.guidSubtype = *subtype;
    IMFActivate **activates = NULL;
    UINT32 count = 0;
    HRESULT hr = MFTEnumEx(MFT_CATEGORY_AUDIO_ENCODER, MFT_ENUM_FLAG_ALL, NULL, &info, &activates, &count);
    if (FAILED(hr)) return hr;
    hr = MF_E_TOPO_CODEC_NOT_FOUND;
    for (UINT32 i = 0; i < count && hr != S_OK; i++) {
        IMFTransform *xf = NULL;
        if (FAILED(IMFActivate_ActivateObject(activates[i], &LY_IID_IMFTransform, (void **)&xf))) continue;
        IMFTransform_SetInputType(xf, 0, pcm, 0); // the offered output types depend on the input
        for (DWORD k = 0; k < 256; k++) {
            IMFMediaType *t = NULL;
            if (FAILED(IMFTransform_GetOutputAvailableType(xf, 0, k, &t))) break;
            UINT32 ch = 0, sr = 0, avg = 0;
            IMFMediaType_GetUINT32(t, &LY_MF_MT_AUDIO_NUM_CHANNELS, &ch);
            IMFMediaType_GetUINT32(t, &LY_MF_MT_AUDIO_SAMPLES_PER_SECOND, &sr);
            IMFMediaType_GetUINT32(t, &LY_MF_MT_AUDIO_AVG_BYTES_PER_SECOND, &avg);
            // Stereo at the source rate; prefer ~128 kbit/s when the encoder states a bitrate.
            if (ch == 2 && sr == rate && (avg == 16000 || avg == 0 || k >= 255)) {
                IMFMediaType *copy = NULL;
                if (SUCCEEDED(MFCreateMediaType(&copy)) && SUCCEEDED(IMFMediaType_CopyAllItems(t, (IMFAttributes *)copy))) {
                    *out = copy;
                    hr = S_OK;
                } else if (copy) {
                    IMFMediaType_Release(copy);
                }
                IMFMediaType_Release(t);
                break;
            }
            IMFMediaType_Release(t);
        }
        IMFTransform_Release(xf);
    }
    for (UINT32 i = 0; i < count; i++) IMFActivate_Release(activates[i]);
    CoTaskMemFree(activates);
    return hr;
}

int32_t lyra_test_encode(const wchar_t *wav_in, const wchar_t *out, int32_t codec) {
    if (!wav_in || !out) return (int32_t)E_INVALIDARG;
    int com = ly_com_enter();
    HRESULT hr = ly_mf_acquire();
    if (FAILED(hr)) { ly_com_leave(com); return (int32_t)hr; }

    IMFSourceReader *reader = NULL;
    IMFSinkWriter *writer = NULL;
    IMFMediaType *pcm_type = NULL, *out_type = NULL, *native = NULL;
    hr = MFCreateSourceReaderFromURL(wav_in, NULL, &reader);
    UINT32 rate = 44100;
    if (SUCCEEDED(hr) && SUCCEEDED(IMFSourceReader_GetNativeMediaType(reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, &native))) {
        IMFMediaType_GetUINT32(native, &LY_MF_MT_AUDIO_SAMPLES_PER_SECOND, &rate);
        IMFMediaType_Release(native);
    }
    // Feed the encoder 16-bit stereo PCM at the source rate.
    if (SUCCEEDED(hr)) hr = make_pcm_type(&pcm_type, rate);
    if (SUCCEEDED(hr)) hr = IMFSourceReader_SetCurrentMediaType(reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, NULL, pcm_type);
    if (SUCCEEDED(hr)) {
        switch (codec) {
        case LYRA_TEST_CODEC_AAC: hr = pick_encoder_type(&LY_MFAudioFormat_AAC, rate, pcm_type, &out_type); break;
        case LYRA_TEST_CODEC_MP3:
            hr = pick_encoder_type(&LY_MFAudioFormat_MP3, rate, pcm_type, &out_type);
            break;
        case LYRA_TEST_CODEC_FLAC:
            hr = MFCreateMediaType(&out_type);
            if (SUCCEEDED(hr)) {
                IMFMediaType_SetGUID(out_type, &LY_MF_MT_MAJOR_TYPE, &LY_MFMediaType_Audio);
                IMFMediaType_SetGUID(out_type, &LY_MF_MT_SUBTYPE, &LY_MFAudioFormat_FLAC);
                IMFMediaType_SetUINT32(out_type, &LY_MF_MT_AUDIO_NUM_CHANNELS, 2);
                IMFMediaType_SetUINT32(out_type, &LY_MF_MT_AUDIO_SAMPLES_PER_SECOND, rate);
                IMFMediaType_SetUINT32(out_type, &LY_MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
                IMFMediaType_SetUINT32(out_type, &LY_MF_MT_AUDIO_BLOCK_ALIGNMENT, 4);
                IMFMediaType_SetUINT32(out_type, &LY_MF_MT_AUDIO_AVG_BYTES_PER_SECOND, rate * 4);
            }
            break;
        default: hr = E_INVALIDARG;
        }
    }
    DWORD stream_index = 0;
    if (SUCCEEDED(hr)) hr = MFCreateSinkWriterFromURL(out, NULL, NULL, &writer);
    if (SUCCEEDED(hr)) hr = IMFSinkWriter_AddStream(writer, out_type, &stream_index);
    if (SUCCEEDED(hr)) hr = IMFSinkWriter_SetInputMediaType(writer, stream_index, pcm_type, NULL);
    if (SUCCEEDED(hr)) hr = IMFSinkWriter_BeginWriting(writer);
    int began = SUCCEEDED(hr);
    while (SUCCEEDED(hr)) {
        DWORD flags = 0;
        IMFSample *sample = NULL;
        hr = IMFSourceReader_ReadSample(reader, MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, NULL, &flags, NULL, &sample);
        if (FAILED(hr)) break;
        if (sample) {
            hr = IMFSinkWriter_WriteSample(writer, stream_index, sample);
            IMFSample_Release(sample);
            if (FAILED(hr)) break;
        }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
    }
    if (began) {
        HRESULT fin = IMFSinkWriter_Finalize(writer);
        if (SUCCEEDED(hr)) hr = fin;
    }
    if (writer) IMFSinkWriter_Release(writer);
    if (out_type) IMFMediaType_Release(out_type);
    if (pcm_type) IMFMediaType_Release(pcm_type);
    if (reader) IMFSourceReader_Release(reader);
    ly_mf_release();
    ly_com_leave(com);
    return FAILED(hr) ? (int32_t)hr : 0;
}

static wchar_t *widen(const char *s) {
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
    if (n <= 0) return NULL;
    wchar_t *w = (wchar_t *)malloc((size_t)n * sizeof(wchar_t));
    if (w) MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n);
    return w;
}

static LPWSTR com_string(const wchar_t *src) {
    size_t n = (wcslen(src) + 1) * sizeof(wchar_t);
    LPWSTR p = (LPWSTR)CoTaskMemAlloc(n);
    if (p) memcpy(p, src, n);
    return p;
}

int32_t lyra_test_write_tags(const wchar_t *path, const char *title_utf8, const char *artist_utf8) {
    if (!path) return (int32_t)E_INVALIDARG;
    int com = ly_com_enter();
    size_t len = wcslen(path);
    wchar_t *normalized = (wchar_t *)malloc((len + 1) * sizeof(wchar_t));
    for (size_t i = 0; i <= len; i++) normalized[i] = path[i] == L'/' ? L'\\' : path[i];
    IPropertyStore *store = NULL;
    HRESULT hr = SHGetPropertyStoreFromParsingName(normalized, NULL, GPS_READWRITE, &LY_IID_IPropertyStore, (void **)&store);
    free(normalized);
    if (SUCCEEDED(hr)) {
        wchar_t *title = title_utf8 ? widen(title_utf8) : NULL;
        wchar_t *artist = artist_utf8 ? widen(artist_utf8) : NULL;
        if (title) {
            PROPVARIANT pv;
            PropVariantInit(&pv);
            pv.vt = VT_LPWSTR;
            pv.pwszVal = com_string(title);
            hr = pv.pwszVal ? IPropertyStore_SetValue(store, &LY_PKEY_Title, &pv) : E_OUTOFMEMORY;
            PropVariantClear(&pv);
        }
        if (SUCCEEDED(hr) && artist) {
            PROPVARIANT pv;
            PropVariantInit(&pv);
            pv.vt = VT_VECTOR | VT_LPWSTR;
            pv.calpwstr.cElems = 1;
            pv.calpwstr.pElems = (LPWSTR *)CoTaskMemAlloc(sizeof(LPWSTR));
            if (pv.calpwstr.pElems) pv.calpwstr.pElems[0] = com_string(artist);
            hr = (pv.calpwstr.pElems && pv.calpwstr.pElems[0]) ? IPropertyStore_SetValue(store, &LY_PKEY_Music_Artist, &pv) : E_OUTOFMEMORY;
            PropVariantClear(&pv);
        }
        if (SUCCEEDED(hr)) hr = IPropertyStore_Commit(store);
        free(title);
        free(artist);
        IPropertyStore_Release(store);
    }
    ly_com_leave(com);
    return FAILED(hr) ? (int32_t)hr : 0;
}

int32_t lyra_test_write_genre(const wchar_t *path, const char *genres_utf8) {
    if (!path || !genres_utf8) return (int32_t)E_INVALIDARG;
    int com = ly_com_enter();
    size_t len = wcslen(path);
    wchar_t *normalized = (wchar_t *)malloc((len + 1) * sizeof(wchar_t));
    if (!normalized) { ly_com_leave(com); return (int32_t)E_OUTOFMEMORY; }
    for (size_t i = 0; i <= len; i++) normalized[i] = path[i] == L'/' ? L'\\' : path[i];
    IPropertyStore *store = NULL;
    HRESULT hr = SHGetPropertyStoreFromParsingName(normalized, NULL, GPS_READWRITE, &LY_IID_IPropertyStore, (void **)&store);
    free(normalized);
    if (SUCCEEDED(hr)) {
        wchar_t *wide_all = widen(genres_utf8);
        ULONG count = 0;
        for (const wchar_t *p = wide_all; p && *p; ) { count++; const wchar_t *nl = wcschr(p, L'\n'); if (!nl) break; p = nl + 1; }
        PROPVARIANT pv;
        PropVariantInit(&pv);
        pv.vt = VT_VECTOR | VT_LPWSTR;
        pv.calpwstr.cElems = 0;
        pv.calpwstr.pElems = count ? (LPWSTR *)CoTaskMemAlloc(count * sizeof(LPWSTR)) : NULL;
        if (!wide_all || !count || !pv.calpwstr.pElems) {
            hr = E_OUTOFMEMORY;
        } else {
            wchar_t *cursor = wide_all;
            while (cursor && pv.calpwstr.cElems < count) {
                wchar_t *nl = wcschr(cursor, L'\n');
                if (nl) *nl = 0;
                pv.calpwstr.pElems[pv.calpwstr.cElems] = com_string(cursor);
                if (!pv.calpwstr.pElems[pv.calpwstr.cElems]) { hr = E_OUTOFMEMORY; break; }
                pv.calpwstr.cElems++;
                cursor = nl ? nl + 1 : NULL;
            }
            if (SUCCEEDED(hr)) hr = IPropertyStore_SetValue(store, &LY_PKEY_Music_Genre, &pv);
            if (SUCCEEDED(hr)) hr = IPropertyStore_Commit(store);
        }
        PropVariantClear(&pv);
        free(wide_all);
        IPropertyStore_Release(store);
    }
    ly_com_leave(com);
    return FAILED(hr) ? (int32_t)hr : 0;
}
