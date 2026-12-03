/* Host test: WebSocket header encode/parse round trips at the length boundaries. */
#include <stdio.h>
#include <string.h>
#include "../wire.h"
int main(void)
{
    unsigned long long lens[] = {0, 1, 125, 126, 127, 65535, 65536, 5000000ULL};
    unsigned char mask[4] = {1, 2, 3, 4}, hdr[14], data[8] = "abcdefg";
    unsigned char masked[7] = {0x60, 0x60, 0x60, 0x60, 0x64, 0x64, 0x64};  // "abcdefg" ^ mask
    size_t i;
    for (i = 0; i < sizeof lens / sizeof lens[0]; i++) {
        ws_frame f;
        size_t h = ws_client_header(hdr, WS_TEXT, lens[i], mask);
        if (ws_parse_header(hdr, h, &f) != 1 || f.length != lens[i] || f.header != h ||
            !f.masked || f.opcode != WS_TEXT || !f.fin || memcmp(f.mask, mask, 4)) {
            printf("FAIL len %llu\n", lens[i]);
            return 1;
        }
        if (h > 2 && ws_parse_header(hdr, h - 1, &f) != 0) { printf("FAIL partial %llu\n", lens[i]); return 1; }
    }
    hdr[0] = 0xC1;  /* RSV1 set */
    hdr[1] = 0;
    { ws_frame f; if (ws_parse_header(hdr, 2, &f) != -1) { puts("FAIL rsv"); return 1; } }
    /* Non-minimal lengths must be rejected. */
    hdr[0] = 0x81; hdr[1] = 126; hdr[2] = 0; hdr[3] = 125;
    { ws_frame f; if (ws_parse_header(hdr, 4, &f) != -1) { puts("FAIL 16-bit short"); return 1; } }
    hdr[0] = 0x81; hdr[1] = 127;
    memset(hdr + 2, 0, 8); hdr[9] = 0xff;  /* 255: must use the 16-bit form */
    { ws_frame f; if (ws_parse_header(hdr, 10, &f) != -1) { puts("FAIL 64-bit short"); return 1; } }
    ws_apply_mask(data, 7, mask, 0);
    if (memcmp(data, masked, 7)) { puts("FAIL mask bytes"); return 1; }
    ws_apply_mask(data, 3, mask, 0);
    ws_apply_mask(data + 3, 4, mask, 3);
    if (memcmp(data, "abcdefg", 7)) { puts("FAIL mask"); return 1; }
    puts("ws OK");
    return 0;
}
