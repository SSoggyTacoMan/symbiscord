/* Low-level helpers for direct mode's gateway connection. Plain C, no Qt: tested on the
 * host (phone/native/tests), compiled by GCCE for the phone. */
#ifndef SYMBISCORD_WIRE_H
#define SYMBISCORD_WIRE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---- JSON slimming ------------------------------------------------------------
 * Removes every object member whose key is in `keys` (at any depth), and all
 * insignificant whitespace, in place. Returns the new length, or 0 if the input
 * isn't valid JSON (the buffer is then unspecified).
 *
 * Why: a personal account's READY (and a big server's GUILD_CREATE) carries megabytes
 * of presences, members, emojis, experiments... that Symbiscord never shows. Cutting
 * them before the text reaches the JS engine keeps JSON.parse inside the phone's heap. */
size_t json_drop_keys(char *buf, size_t n, const char *const *keys, size_t nkeys);

/* Applies the gateway's production drop list and size threshold. */
size_t gateway_slim(char *buf, size_t n);

/* ---- WebSocket framing (RFC 6455, client side) --------------------------------- */
enum {
    WS_CONT = 0x0, WS_TEXT = 0x1, WS_BINARY = 0x2,
    WS_CLOSE = 0x8, WS_PING = 0x9, WS_PONG = 0xA
};

typedef struct {
    int fin;
    int opcode;
    int masked;
    unsigned long long length;   /* payload length */
    size_t header;               /* header bytes, including the mask key if any */
    unsigned char mask[4];
} ws_frame;

/* Parses a frame header at the start of buf. Returns 1 when complete (f filled in),
 * 0 when more bytes are needed, -1 on a protocol error (reserved bits set). */
int ws_parse_header(const unsigned char *buf, size_t n, ws_frame *f);

/* Writes a masked client frame header (fin set) into out (14 bytes max). Returns its size. */
size_t ws_client_header(unsigned char *out, int opcode, unsigned long long length,
                        const unsigned char mask[4]);

/* XORs data in place with the 4-byte mask, starting at mask offset `offset`. */
void ws_apply_mask(unsigned char *data, size_t n, const unsigned char mask[4], size_t offset);

#ifdef __cplusplus
}
#endif

#endif
