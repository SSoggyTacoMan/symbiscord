/* See wire.h. */
#include "wire.h"

#include <string.h>

/* ================================================================== JSON slimming */

#define MAX_DEPTH 96

typedef struct {
    char *buf;
    size_t n;      /* input length */
    size_t r;      /* read position */
    size_t w;      /* write position, always <= r */
    const char *const *keys;
    size_t nkeys;
    int err;
} slim;

static void skip_ws(slim *s)
{
    while (s->r < s->n) {
        char c = s->buf[s->r];
        if (c != ' ' && c != '\t' && c != '\n' && c != '\r')
            break;
        s->r++;
    }
}

static int hexval(char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/* Scans a string starting at s->r (which must be '"'); returns its end (one past the
 * closing quote) or 0 on error. Does not move s->r. Validates escapes and control
 * characters, so malformed strings are rejected even when they are not emitted. */
static size_t string_end(const slim *s)
{
    size_t i = s->r + 1;
    while (i < s->n) {
        unsigned char c = (unsigned char)s->buf[i];
        if (c == '\\') {
            char e;
            int k;
            if (i + 1 >= s->n)
                return 0;
            e = s->buf[i + 1];
            if (e == 'u') {
                if (i + 5 >= s->n)
                    return 0;
                for (k = 0; k < 4; k++)
                    if (hexval(s->buf[i + 2 + k]) < 0)
                        return 0;
                i += 6;
            } else if (e == '"' || e == '\\' || e == '/' || e == 'b' || e == 'f' ||
                       e == 'n' || e == 'r' || e == 't') {
                i += 2;
            } else {
                return 0;
            }
        } else if (c == '"') {
            return i + 1;
        } else if (c < 0x20) {
            return 0;
        } else {
            i++;
        }
    }
    return 0;
}

static void emit_range(slim *s, size_t from, size_t to, int emit)
{
    if (emit) {
        memmove(s->buf + s->w, s->buf + from, to - from);
        s->w += to - from;
    }
}

/* Decoded member name buf[ks+1 .. ke-1) against an ASCII drop key. */
static int key_matches(const slim *s, size_t ks, size_t ke, const char *key)
{
    size_t i = ks + 1, end = ke - 1, j = 0, klen = strlen(key);
    while (i < end) {
        unsigned char c = (unsigned char)s->buf[i];
        if (c == '\\') {
            char e = s->buf[i + 1];
            if (e == 'u') {
                int v = 0, k;
                for (k = 0; k < 4; k++)
                    v = (v << 4) | hexval(s->buf[i + 2 + k]);
                if (v > 0x7f || j >= klen || (unsigned char)key[j] != (unsigned char)v)
                    return 0;
                i += 6;
            } else {
                char d;
                switch (e) {
                case 'b': d = '\b'; break;
                case 'f': d = '\f'; break;
                case 'n': d = '\n'; break;
                case 'r': d = '\r'; break;
                case 't': d = '\t'; break;
                case '"': d = '"'; break;
                case '\\': d = '\\'; break;
                case '/': d = '/'; break;
                default: return 0;
                }
                if (j >= klen || key[j] != d)
                    return 0;
                i += 2;
            }
        } else {
            if (j >= klen || (unsigned char)key[j] != c)
                return 0;
            i++;
        }
        j++;
    }
    return j == klen;
}

static int dropped(const slim *s, size_t ks, size_t ke)
{
    /* key text without quotes: buf[ks+1 .. ke-1) */
    size_t len = ke - ks - 2, i;
    int escaped = 0;
    for (i = ks + 1; i + 1 < ke; i++)
        if (s->buf[i] == '\\') { escaped = 1; break; }
    for (i = 0; i < s->nkeys; i++) {
        if (!escaped) {
            if (strlen(s->keys[i]) == len && memcmp(s->buf + ks + 1, s->keys[i], len) == 0)
                return 1;
        } else if (key_matches(s, ks, ke, s->keys[i])) {
            return 1;
        }
    }
    return 0;
}

static void value(slim *s, int emit, int depth);

static void object(slim *s, int emit, int depth)
{
    int count = 0;
    s->r++;  /* '{' */
    if (emit) s->buf[s->w++] = '{';
    skip_ws(s);
    if (s->r < s->n && s->buf[s->r] == '}') {
        s->r++;
        if (emit) s->buf[s->w++] = '}';
        return;
    }
    for (;;) {
        size_t ks, ke;
        int keep;
        skip_ws(s);
        if (s->r >= s->n || s->buf[s->r] != '"') { s->err = 1; return; }
        ks = s->r;
        ke = string_end(s);
        if (!ke) { s->err = 1; return; }
        keep = emit && !dropped(s, ks, ke);
        if (keep) {
            /* w + 1 <= ks whenever count > 0 (the input had a ',' before this key),
             * so moving the key first and then writing the ',' is safe. */
            if (count > 0) {
                memmove(s->buf + s->w + 1, s->buf + ks, ke - ks);
                s->buf[s->w] = ',';
                s->w += 1 + (ke - ks);
            } else {
                emit_range(s, ks, ke, 1);
            }
        }
        s->r = ke;
        skip_ws(s);
        if (s->r >= s->n || s->buf[s->r] != ':') { s->err = 1; return; }
        s->r++;
        if (keep) s->buf[s->w++] = ':';
        skip_ws(s);
        value(s, keep, depth + 1);
        if (s->err) return;
        if (keep) count++;
        skip_ws(s);
        if (s->r >= s->n) { s->err = 1; return; }
        if (s->buf[s->r] == ',') { s->r++; continue; }
        if (s->buf[s->r] == '}') { s->r++; if (emit) s->buf[s->w++] = '}'; return; }
        s->err = 1;
        return;
    }
}

static void array(slim *s, int emit, int depth)
{
    int count = 0;
    s->r++;  /* '[' */
    if (emit) s->buf[s->w++] = '[';
    skip_ws(s);
    if (s->r < s->n && s->buf[s->r] == ']') {
        s->r++;
        if (emit) s->buf[s->w++] = ']';
        return;
    }
    for (;;) {
        skip_ws(s);
        if (emit && count > 0) s->buf[s->w++] = ',';  /* the input had one: w < r */
        value(s, emit, depth + 1);
        if (s->err) return;
        count++;
        skip_ws(s);
        if (s->r >= s->n) { s->err = 1; return; }
        if (s->buf[s->r] == ',') { s->r++; continue; }
        if (s->buf[s->r] == ']') { s->r++; if (emit) s->buf[s->w++] = ']'; return; }
        s->err = 1;
        return;
    }
}

/* true, false, null, or a JSON number (RFC 8259). */
static int scalar_ok(const char *p, size_t n)
{
    size_t i = 0;
    if (n == 4 && memcmp(p, "true", 4) == 0) return 1;
    if (n == 5 && memcmp(p, "false", 5) == 0) return 1;
    if (n == 4 && memcmp(p, "null", 4) == 0) return 1;
    if (i >= n) return 0;
    if (p[i] == '-') i++;
    if (i >= n) return 0;
    if (p[i] == '0') {
        i++;
    } else if (p[i] >= '1' && p[i] <= '9') {
        while (i < n && p[i] >= '0' && p[i] <= '9') i++;
    } else {
        return 0;
    }
    if (i < n && p[i] == '.') {
        i++;
        if (i >= n || p[i] < '0' || p[i] > '9') return 0;
        while (i < n && p[i] >= '0' && p[i] <= '9') i++;
    }
    if (i < n && (p[i] == 'e' || p[i] == 'E')) {
        i++;
        if (i < n && (p[i] == '+' || p[i] == '-')) i++;
        if (i >= n || p[i] < '0' || p[i] > '9') return 0;
        while (i < n && p[i] >= '0' && p[i] <= '9') i++;
    }
    return i == n;
}

static void value(slim *s, int emit, int depth)
{
    char c;
    if (depth > MAX_DEPTH) { s->err = 1; return; }
    skip_ws(s);
    if (s->r >= s->n) { s->err = 1; return; }
    c = s->buf[s->r];
    if (c == '{') {
        object(s, emit, depth);
    } else if (c == '[') {
        array(s, emit, depth);
    } else if (c == '"') {
        size_t e = string_end(s);
        if (!e) { s->err = 1; return; }
        emit_range(s, s->r, e, emit);
        s->r = e;
    } else {
        /* number, true, false, null */
        size_t start = s->r;
        while (s->r < s->n) {
            c = s->buf[s->r];
            if (c == ',' || c == '}' || c == ']' || c == ' ' || c == '\t' || c == '\n' || c == '\r')
                break;
            s->r++;
        }
        if (!scalar_ok(s->buf + start, s->r - start)) { s->err = 1; return; }
        emit_range(s, start, s->r, emit);
    }
}

size_t json_drop_keys(char *buf, size_t n, const char *const *keys, size_t nkeys)
{
    slim s;
    s.buf = buf;
    s.n = n;
    s.r = 0;
    s.w = 0;
    s.keys = keys;
    s.nkeys = nkeys;
    s.err = 0;
    /* Validation pass: emit=0 never writes to buf, so rejected input stays unchanged. */
    value(&s, 0, 0);
    if (!s.err) {
        skip_ws(&s);
        if (s.r != s.n) s.err = 1;
    }
    if (s.err)
        return 0;
    s.r = 0;
    s.w = 0;
    s.err = 0;
    value(&s, 1, 0);
    if (!s.err) {
        skip_ws(&s);
        if (s.r != s.n) s.err = 1;
    }
    return s.err ? 0 : s.w;
}

/* ================================================================== WebSocket */

int ws_parse_header(const unsigned char *buf, size_t n, ws_frame *f)
{
    size_t need = 2;
    unsigned long long len;
    if (n < 2)
        return 0;
    if (buf[0] & 0x70)
        return -1;  /* RSV bits: no extensions negotiated */
    f->fin = (buf[0] & 0x80) != 0;
    f->opcode = buf[0] & 0x0f;
    f->masked = (buf[1] & 0x80) != 0;
    len = buf[1] & 0x7f;
    if (len == 126) {
        need = 4;
        if (n < need) return 0;
        len = ((unsigned long long)buf[2] << 8) | buf[3];
        if (len < 126)
            return -1;  /* non-minimal length: must use the 1-byte form */
    } else if (len == 127) {
        int i;
        need = 10;
        if (n < need) return 0;
        if (buf[2] & 0x80)
            return -1;  /* the top bit of a 64-bit length must be 0 */
        len = 0;
        for (i = 0; i < 8; i++)
            len = (len << 8) | buf[2 + i];
        if (len < 65536)
            return -1;  /* non-minimal length: must use the 2-byte form */
    }
    if (f->masked) {
        if (n < need + 4) return 0;
        memcpy(f->mask, buf + need, 4);
        need += 4;
    }
    f->length = len;
    f->header = need;
    return 1;
}

size_t ws_client_header(unsigned char *out, int opcode, unsigned long long length,
                        const unsigned char mask[4])
{
    size_t off = 2;
    out[0] = (unsigned char)(0x80 | (opcode & 0x0f));
    if (length < 126) {
        out[1] = (unsigned char)(0x80 | length);
    } else if (length < 65536) {
        out[1] = 0x80 | 126;
        out[2] = (unsigned char)(length >> 8);
        out[3] = (unsigned char)length;
        off = 4;
    } else {
        int i;
        out[1] = 0x80 | 127;
        for (i = 0; i < 8; i++)
            out[2 + i] = (unsigned char)(length >> (56 - 8 * i));
        off = 10;
    }
    memcpy(out + off, mask, 4);
    return off + 4;
}

void ws_apply_mask(unsigned char *data, size_t n, const unsigned char mask[4], size_t offset)
{
    size_t i;
    for (i = 0; i < n; i++)
        data[i] ^= mask[(offset + i) & 3];
}

// Keys a phone never shows. Dropped (at any depth) from messages over 64 KiB.
static const char *const kDropKeys[] = {
    "presences", "merged_presences", "members", "emojis", "stickers", "soundboard_sounds",
    "guild_experiments", "experiments", "sessions",
    "connected_accounts", "relationships", "notes", "tutorial", "consents",
    "guild_scheduled_events", "stage_instances", "threads", "voice_states",
    "embedded_activities", "activity_instances", "application_command_counters",
    "features", "geo_ordered_rtc_regions", "pending_payments", "user_guild_settings",
    "game_relationships", "friend_suggestion_count", "lazy_private_channels_marker"
};
static const size_t SLIM_ABOVE = 64 * 1024;

size_t gateway_slim(char *buf, size_t n)
{
    size_t slim;
    if (n <= SLIM_ABOVE)
        return n;
    slim = json_drop_keys(buf, n, kDropKeys, sizeof(kDropKeys) / sizeof(kDropKeys[0]));
    return slim ? slim : n;
}
