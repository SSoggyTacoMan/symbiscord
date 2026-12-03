/* Host test driver: json_drop_keys(stdin, keys from argv) -> stdout ("ERR" on failure). */
#include <stdio.h>
#include <stdlib.h>
#include "../wire.h"
int main(int argc, char **argv)
{
    size_t cap = 1 << 20, n = 0, r;
    char *buf = malloc(cap);
    while ((r = fread(buf + n, 1, cap - n, stdin)) > 0) {
        n += r;
        if (n == cap) buf = realloc(buf, cap *= 2);
    }
    r = json_drop_keys(buf, n, (const char *const *)(argv + 1), (size_t)(argc - 1));
    if (r == 0) { fputs("ERR", stdout); return 1; }
    fwrite(buf, 1, r, stdout);
    return 0;
}
