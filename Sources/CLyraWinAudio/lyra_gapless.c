// Encoder priming / padding metadata (gapless playback). Media Foundation decodes MP3 and AAC without
// trimming the encoder delay, so the decoded stream is longer than the original and starts with a
// few hundred to a couple of thousand samples of encoder warm-up. CoreAudio (the Mac engine) trims
// them using the container's own declaration; this file reads the same declarations:
//
//   MP3  the LAME / Xing "Info" tag in the first frame: encoder delay + padding + frame count. The
//        decoder's own delay (528 + 1 samples, a property of the MPEG decoders, not of the file) comes
//        on top of the front trim, and the original length is frames * samples-per-frame - delay -
//        padding. This is the LAME / FFmpeg convention. A Xing / Info frame without LAME fields still
//        costs one silent frame, which is skipped; an iTunSMPB in an ID3v2 COMM frame (iTunes-encoded
//        MP3s) supplies priming / padding / length when there is no LAME tag (the LAME tag wins).
//   MP4 the iTunSMPB iTunes tag (priming, padding, original length) and, without it, the first
//        non-empty entry of the audio track's edit list ('elst': media_time = priming, segment
//        duration = length).
//
// The decoder (lyra_decoder.c) only trusts a declaration that agrees with the duration Media Foundation
// reports for the file. Set LYRA_GAPLESS=0 to disable the trimming (diagnostics).
#include "lyra_internal.h"
#include <string.h>
#include <stdlib.h>

static int read_exact(HANDLE f, uint64_t offset, void *buf, DWORD len) {
    LARGE_INTEGER pos;
    pos.QuadPart = (LONGLONG)offset;
    if (!SetFilePointerEx(f, pos, NULL, FILE_BEGIN)) return 0;
    DWORD got = 0;
    return ReadFile(f, buf, len, &got, NULL) && got == len;
}

static uint32_t rb32(const uint8_t *p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3]; }
static uint64_t rb64(const uint8_t *p) { return ((uint64_t)rb32(p) << 32) | rb32(p + 4); }

// MARK: - MP3

static int parse_smpb(const uint8_t *text, size_t n, int64_t *priming, int64_t *padding, int64_t *length);

static uint64_t syncsafe32(const uint8_t *p) {
    return ((uint64_t)(p[0] & 0x7F) << 21) | ((uint64_t)(p[1] & 0x7F) << 14) | ((uint64_t)(p[2] & 0x7F) << 7) | (p[3] & 0x7F);
}

// Decodes ID3 text of `encoding` (0 Latin-1, 1 UTF-16 with BOM, 2 UTF-16BE, 3 UTF-8) to ASCII, dropping
// anything outside 7 bits (the iTunSMPB payload is hex digits and spaces). Stops after a terminator;
// `*consumed` is the number of input bytes used.
static size_t id3_ascii(const uint8_t *p, size_t n, int encoding, char *out, size_t cap, size_t *consumed) {
    size_t o = 0, i = 0;
    if (encoding == 1 || encoding == 2) {
        int little = 0;
        if (encoding == 1 && n >= 2) {
            if (p[0] == 0xFF && p[1] == 0xFE) { little = 1; i = 2; }
            else if (p[0] == 0xFE && p[1] == 0xFF) i = 2;
        }
        for (; i + 1 < n; i += 2) {
            unsigned c = little ? (unsigned)(p[i] | (p[i + 1] << 8)) : (unsigned)((p[i] << 8) | p[i + 1]);
            if (c == 0) { i += 2; break; }
            if (c < 128 && o + 1 < cap) out[o++] = (char)c;
        }
    } else {
        for (; i < n; i++) {
            if (p[i] == 0) { i++; break; }
            if (p[i] < 128 && o + 1 < cap) out[o++] = (char)p[i];
        }
    }
    out[o] = 0;
    if (consumed) *consumed = i > n ? n : i;
    return o;
}

// iTunes-encoded MP3s carry iTunSMPB in an ID3v2 COMM frame (description "iTunSMPB", text like the MP4 tag).
static int id3_smpb(HANDLE f, uint64_t file_size, const uint8_t *head, int64_t *priming, int64_t *padding, int64_t *length) {
    int version = head[3];
    if (version < 2 || version > 4) return 0;
    uint64_t pos = 10, end = 10 + syncsafe32(head + 6);
    if (end > file_size) end = file_size;
    if (version >= 3 && (head[5] & 0x40)) { // extended header: skip it
        uint8_t eh[4];
        if (!read_exact(f, pos, eh, 4)) return 0;
        pos += version == 4 ? syncsafe32(eh) : (uint64_t)rb32(eh) + 4;
    }
    size_t header_size = version == 2 ? 6 : 10;
    for (int guard = 0; pos + header_size <= end && guard < 1024; guard++) {
        uint8_t fh[10];
        if (!read_exact(f, pos, fh, (DWORD)header_size) || fh[0] == 0) return 0; // padding after the last frame
        uint64_t size = version == 2 ? (((uint64_t)fh[3] << 16) | ((uint64_t)fh[4] << 8) | fh[5])
                       : version == 4 ? syncsafe32(fh + 4) : rb32(fh + 4);
        if (pos + header_size + size > end) return 0;
        int comm = version == 2 ? memcmp(fh, "COM", 3) == 0 : memcmp(fh, "COMM", 4) == 0;
        if (comm && size >= 6 && size <= 4096) {
            uint8_t body[4096];
            if (read_exact(f, pos + header_size, body, (DWORD)size)) {
                char description[32], text[256];
                size_t used = 0;
                // body: encoding, language (3 bytes), short description, text
                id3_ascii(body + 4, (size_t)size - 4, body[0], description, sizeof(description), &used);
                if (strcmp(description, "iTunSMPB") == 0) {
                    size_t n = id3_ascii(body + 4 + used, (size_t)size - 4 - used, body[0], text, sizeof(text), NULL);
                    if (parse_smpb((const uint8_t *)text, n, priming, padding, length) && *priming >= 0 && *length > 0) return 1;
                }
            }
        }
        pos += header_size + size;
    }
    return 0;
}

// Decoding a file with Media Foundation (measured, see the tests):
//  - the MP3 decoder drops the first 528 samples of the stream (its own decoder delay), so a plain file
//    yields frames * spf - 528 samples;
//  - a Xing / Info frame is decoded as one frame of silence: a tagged file yields (frames + 1) * spf - 528,
//    and the audio proper starts spf samples later than in the plain file;
//  - by the LAME convention the first original sample is `delay + 529` samples into the decoded audio,
//    which in the plain file's output is delay + 1.
static int parse_mp3(HANDLE f, uint64_t file_size, ly_gapless *g) {
    uint64_t offset = 0;
    uint8_t head[10];
    if (file_size < 10 || !read_exact(f, 0, head, 10)) return 0;
    int64_t id_priming = 0, id_padding = 0, id_length = 0;
    int have_id3_smpb = 0;
    if (memcmp(head, "ID3", 3) == 0) {
        uint64_t tag = syncsafe32(head + 6);
        offset = 10 + tag + ((head[5] & 0x10) ? 10 : 0);
        have_id3_smpb = id3_smpb(f, file_size, head, &id_priming, &id_padding, &id_length);
    }
    if (offset >= file_size) return 0;
    uint8_t buf[2048];
    DWORD want = (DWORD)(file_size - offset < sizeof(buf) ? file_size - offset : sizeof(buf));
    if (want < 64 || !read_exact(f, offset, buf, want)) return 0;

    // The first valid Layer III frame header (zero padding between the ID3 tag and the audio is common).
    uint32_t i = 0;
    int version = 0;
    for (; i + 4 < want && i < 1024; i++) {
        if (buf[i] != 0xFF || (buf[i + 1] & 0xE0) != 0xE0) continue;
        int v = (buf[i + 1] >> 3) & 3, layer = (buf[i + 1] >> 1) & 3;
        int br = (buf[i + 2] >> 4) & 15, sr = (buf[i + 2] >> 2) & 3;
        if (v == 1 || layer != 1 || br == 15 || sr == 3) continue;
        version = v;
        break;
    }
    if (!version) return 0;
    int mono = ((buf[i + 3] >> 6) & 3) == 3;
    int mpeg1 = version == 3;
    int crc = (buf[i + 1] & 1) == 0;
    uint32_t side = mpeg1 ? (mono ? 17 : 32) : (mono ? 9 : 17);
    uint32_t tag_at = i + 4 + (crc ? 2 : 0) + side;
    int has_info = tag_at + 12 <= want && (memcmp(buf + tag_at, "Xing", 4) == 0 || memcmp(buf + tag_at, "Info", 4) == 0);
    if (!has_info && !have_id3_smpb) return 0;

    static const uint32_t rates[3] = { 44100, 48000, 32000 };
    uint32_t rate = rates[(buf[i + 2] >> 2) & 3];
    if (version == 2) rate /= 2;      // MPEG-2
    else if (version == 0) rate /= 4; // MPEG-2.5
    int64_t spf = mpeg1 ? 1152 : 576;
    int64_t info_frame = has_info ? spf : 0; // the Info frame's own silent frame in front of the audio

    int64_t frames = -1, delay = 0, padding = 0;
    int have_lame = 0;
    if (has_info) {
        uint32_t q = tag_at + 4;
        uint32_t flags = rb32(buf + q);
        q += 4;
        int ok = 1;
        if (flags & 1) { if (q + 4 > want) ok = 0; else { frames = rb32(buf + q); q += 4; } }
        if (flags & 2) q += 4;
        if (flags & 4) q += 100;
        if (flags & 8) q += 4;
        // LAME extension: 9-byte encoder string, then 12 bytes of tag fields, then delay / padding (12 bits each).
        // Only the LAME / Lavf / Lavc encoder strings carry trustworthy delay / padding (FFmpeg's rule); other
        // Xing extensions fall through to the ID3 iTunSMPB path.
        if (ok && q + 24 <= want && (memcmp(buf + q, "LAME", 4) == 0 || memcmp(buf + q, "Lavf", 4) == 0 ||
                                     memcmp(buf + q, "Lavc", 4) == 0)) {
            delay = ((int64_t)buf[q + 21] << 4) | (buf[q + 22] >> 4);
            padding = (((int64_t)buf[q + 22] & 15) << 8) | buf[q + 23];
            // (0, 0): the encoder did not record them
            have_lame = !(delay == 0 && padding == 0) && delay <= 4000 && padding <= 4000;
        }
    }

    g->rate = rate;
    g->length_frames = -1;
    g->total_frames = -1;
    g->total_is_lower_bound = 0;
    if (have_lame) {
        // In MF's output the first original sample is spf (the Info frame) + delay + 529 - 528 in.
        g->skip_frames = spf + delay + 529 - 528;
        if (frames > 0) {
            int64_t length = frames * spf - delay - padding;
            if (length > 0) g->length_frames = length;
            g->total_frames = frames * spf;
        }
    } else if (have_id3_smpb) {
        // iTunes counts priming from the start of the decoded stream; MF drops 528 of it already.
        int64_t skip = id_priming - 528;
        g->skip_frames = info_frame + (skip > 0 ? skip : 0);
        g->length_frames = id_length;
        g->total_frames = id_priming + id_padding + id_length;
    } else {
        // An Info frame without a LAME extension: nothing is declared except the silent frame to skip.
        g->skip_frames = info_frame;
        if (frames > 0) g->total_frames = frames * spf;
    }
    return 1;
}

// MARK: - MP4 / M4A

typedef struct { const uint8_t *p; size_t n; } span;

// Finds the next child atom called `name` in [start, end) of `buf`; returns the body span.
static int atom_next(const uint8_t *buf, size_t *pos, size_t end, const char *name, span *body) {
    while (*pos + 8 <= end) {
        uint64_t size = rb32(buf + *pos);
        size_t header = 8;
        if (size == 1) {
            if (*pos + 16 > end) return 0;
            size = rb64(buf + *pos + 8);
            header = 16;
        } else if (size == 0) {
            size = end - *pos;
        }
        if (size < header || *pos + size > end) return 0;
        const uint8_t *at = buf + *pos;
        *pos += (size_t)size;
        if (memcmp(at + 4, name, 4) == 0) {
            body->p = at + header;
            body->n = (size_t)size - header;
            return 1;
        }
    }
    return 0;
}

static int atom_child(span parent, const char *name, size_t skip, span *out) {
    if (parent.n < skip) return 0;
    size_t pos = skip;
    return atom_next(parent.p, &pos, parent.n, name, out);
}

static int parse_hex(const char *s, size_t n, uint64_t *out) {
    uint64_t v = 0;
    if (n == 0) return 0;
    for (size_t i = 0; i < n; i++) {
        char c = s[i];
        int d = (c >= '0' && c <= '9') ? c - '0' : (c >= 'a' && c <= 'f') ? c - 'a' + 10 : (c >= 'A' && c <= 'F') ? c - 'A' + 10 : -1;
        if (d < 0) return 0;
        v = (v << 4) | (uint64_t)d;
    }
    *out = v;
    return 1;
}

// iTunSMPB text: " 00000000 <priming> <padding> <length> ..." (hex words separated by spaces).
static int parse_smpb(const uint8_t *text, size_t n, int64_t *priming, int64_t *padding, int64_t *length) {
    uint64_t words[4];
    int count = 0;
    size_t i = 0;
    while (i < n && count < 4) {
        while (i < n && (text[i] == ' ' || text[i] == 0)) i++;
        size_t start = i;
        while (i < n && text[i] != ' ' && text[i] != 0) i++;
        if (i == start) break;
        if (!parse_hex((const char *)text + start, i - start, &words[count])) return 0;
        count++;
    }
    if (count < 4) return 0;
    *priming = (int64_t)words[1];
    *padding = (int64_t)words[2];
    *length = (int64_t)words[3];
    return 1;
}

static int mdhd_timescale(span mdhd, uint32_t *timescale) {
    if (mdhd.n < 20) return 0;
    *timescale = mdhd.p[0] == 1 ? (mdhd.n >= 24 ? rb32(mdhd.p + 20) : 0) : rb32(mdhd.p + 12);
    return *timescale != 0;
}

static int parse_moov(span moov, ly_gapless *g) {
    uint32_t movie_scale = 0;
    span mvhd;
    if (atom_child(moov, "mvhd", 0, &mvhd)) mdhd_timescale(mvhd, &movie_scale);

    // The first sound track.
    uint32_t media_scale = 0;
    int64_t edit_media_time = -1, edit_duration = -1;
    int have_track = 0;
    size_t pos = 0;
    span trak;
    while (!have_track && atom_next(moov.p, &pos, moov.n, "trak", &trak)) {
        span mdia, hdlr, mdhd;
        if (!atom_child(trak, "mdia", 0, &mdia)) continue;
        if (!atom_child(mdia, "hdlr", 0, &hdlr) || hdlr.n < 12 || memcmp(hdlr.p + 8, "soun", 4) != 0) continue;
        if (!atom_child(mdia, "mdhd", 0, &mdhd) || !mdhd_timescale(mdhd, &media_scale)) continue;
        have_track = 1;
        span edts, elst;
        if (atom_child(trak, "edts", 0, &edts) && atom_child(edts, "elst", 0, &elst) && elst.n >= 8) {
            int ver = elst.p[0];
            uint32_t entries = rb32(elst.p + 4);
            size_t entry_size = ver == 1 ? 20 : 12;
            for (uint32_t k = 0; k < entries && 8 + (k + 1) * entry_size <= elst.n; k++) {
                const uint8_t *e = elst.p + 8 + k * entry_size;
                int64_t seg = ver == 1 ? (int64_t)rb64(e) : (int64_t)rb32(e);
                int64_t media = ver == 1 ? (int64_t)rb64(e + 8) : (int64_t)(int32_t)rb32(e + 4);
                if (media < 0) continue; // an empty edit (initial delay), not priming
                edit_media_time = media;
                edit_duration = seg;
                break;
            }
        }
    }
    if (!have_track) return 0;

    // iTunSMPB under udta / meta / ilst (some writers leave an empty ilst before the real one: scan them all).
    span udta, meta;
    if (atom_child(moov, "udta", 0, &udta) && atom_child(udta, "meta", 0, &meta) && meta.n >= 4) {
        size_t lp = 4; // meta is a full box: version / flags first
        span ilst;
        while (atom_next(meta.p, &lp, meta.n, "ilst", &ilst)) {
            size_t ip = 0;
            span item;
            while (atom_next(ilst.p, &ip, ilst.n, "----", &item)) {
                span name, data;
                // 'name' body: 4 bytes version/flags then the key; 'data' body: 4 bytes type, 4 bytes locale, then the text.
                if (!atom_child(item, "name", 0, &name) || name.n < 12 || memcmp(name.p + 4, "iTunSMPB", 8) != 0) continue;
                if (!atom_child(item, "data", 0, &data) || data.n < 8) continue;
                int64_t priming, padding, length;
                if (parse_smpb(data.p + 8, data.n - 8, &priming, &padding, &length) && priming >= 0 && length > 0) {
                    g->rate = media_scale;
                    g->skip_frames = priming;
                    g->length_frames = length;
                    g->total_frames = priming + padding + length;
                    return 1;
                }
            }
        }
    }
    if (edit_media_time > 0 && movie_scale > 0) {
        g->rate = media_scale;
        g->skip_frames = edit_media_time;
        g->length_frames = edit_duration > 0 ? (int64_t)((double)edit_duration * (double)media_scale / (double)movie_scale + 0.5) : -1;
        if (g->length_frames >= 0) { g->total_frames = edit_media_time + g->length_frames; g->total_is_lower_bound = 1; }
        return 1;
    }
    return 0;
}

static int parse_mp4(HANDLE f, uint64_t file_size, ly_gapless *g) {
    uint64_t pos = 0;
    int guard = 0;
    while (pos + 8 <= file_size && guard++ < 64) {
        uint8_t h[16];
        if (!read_exact(f, pos, h, 8)) return 0;
        uint64_t size = rb32(h);
        uint64_t header = 8;
        if (size == 1) {
            if (!read_exact(f, pos, h, 16)) return 0;
            size = rb64(h + 8);
            header = 16;
        } else if (size == 0) {
            size = file_size - pos;
        }
        if (size < header) return 0;
        if (memcmp(h + 4, "moov", 4) == 0) {
            uint64_t body = size - header;
            if (pos + size > file_size || body > (64u << 20) || body < 8) return 0;
            uint8_t *buf = (uint8_t *)malloc((size_t)body);
            if (!buf) return 0;
            int ok = 0;
            if (read_exact(f, pos + header, buf, (DWORD)body)) {
                span moov = { buf, (size_t)body };
                ok = parse_moov(moov, g);
            }
            free(buf);
            return ok;
        }
        pos += size;
    }
    return 0;
}

// MARK: - Entry point

int ly_read_gapless(const wchar_t *path, ly_gapless *out) {
    memset(out, 0, sizeof(*out));
    out->length_frames = -1;
    out->total_frames = -1;
    char env[8];
    if (GetEnvironmentVariableA("LYRA_GAPLESS", env, sizeof(env)) > 0 && env[0] == '0') return 0;
    HANDLE f = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING,
                           FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) return 0;
    LARGE_INTEGER size;
    int ok = 0;
    if (GetFileSizeEx(f, &size) && size.QuadPart >= 16) {
        uint8_t magic[12];
        if (read_exact(f, 0, magic, 12)) {
            if (memcmp(magic + 4, "ftyp", 4) == 0) ok = parse_mp4(f, (uint64_t)size.QuadPart, out);
            else if (memcmp(magic, "ID3", 3) == 0 || (magic[0] == 0xFF && (magic[1] & 0xE0) == 0xE0))
                ok = parse_mp3(f, (uint64_t)size.QuadPart, out);
        }
    }
    CloseHandle(f);
    if (ok && (out->rate == 0 || out->skip_frames < 0)) ok = 0;
    return ok;
}
