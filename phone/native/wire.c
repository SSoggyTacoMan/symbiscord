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

/* Scans a string starting at s->r (which must be '"'); returns its end (one past the
 * closing quote) or 0 on error. Does not move s->r. */
static size_t string_end(const slim *s)
{
    size_t i = s->r + 1;
    while (i < s->n) {
        char c = s->buf[i];
        if (c == '\\')
            i += 2;
        else if (c == '"')
            return i + 1;
        else
            i++;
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

static int dropped(const slim *s, size_t ks, size_t ke)
{
    /* key text without quotes: buf[ks+1 .. ke-1) */
    size_t len = ke - ks - 2, i;
    for (i = 0; i < s->nkeys; i++) {
        if (strlen(s->keys[i]) == len && memcmp(s->buf + ks + 1, s->keys[i], len) == 0)
            return 1;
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
        if (s->r == start) { s->err = 1; return; }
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
    } else if (len == 127) {
        int i;
        need = 10;
        if (n < need) return 0;
        len = 0;
        for (i = 0; i < 8; i++)
            len = (len << 8) | buf[2 + i];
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
