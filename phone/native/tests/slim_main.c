/* Host test driver: json_drop_keys(stdin, keys from argv) -> stdout.
 * Exit 0: output written. Exit 1: input is not valid JSON ("ERR" on stdout).
 * Exit 2: out of memory (diagnostic on stderr). */
#include <stdio.h>
#include <stdlib.h>
#include "../wire.h"
int main(int argc, char **argv)
{
    size_t cap = 1 << 20, n = 0, r;
    char *buf = malloc(cap);
    if (!buf) { fputs("out of memory\n", stderr); return 2; }
    while ((r = fread(buf + n, 1, cap - n, stdin)) > 0) {
        n += r;
        if (n == cap) {
            char *grown = realloc(buf, cap *= 2);
            if (!grown) { fputs("out of memory\n", stderr); free(buf); return 2; }
            buf = grown;
        }
    }
    if (ferror(stdin)) { fputs("read error\n", stderr); free(buf); return 2; }
    r = json_drop_keys(buf, n, (const char *const *)(argv + 1), (size_t)(argc - 1));
    if (r == 0) { fputs("ERR", stdout); free(buf); return 1; }
    fwrite(buf, 1, r, stdout);
    free(buf);
    return 0;
}
