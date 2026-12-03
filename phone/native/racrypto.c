/* See racrypto.h. */
#include "racrypto.h"

#include <stdlib.h>
#include <string.h>

#include "mbedtls/ctr_drbg.h"
#include "mbedtls/rsa.h"
#include "mbedtls/sha256.h"
#include "mbedtls/platform_util.h"

/* MBEDTLS_PLATFORM_ZEROIZE_ALT (see mbedtls_symbiscord_config.h): writes through a
 * volatile pointer so the compiler can't drop them as dead stores. */
void mbedtls_platform_zeroize(void *buf, size_t len)
{
    volatile unsigned char *p = (volatile unsigned char *)buf;
    while (len--)
        *p++ = 0;
}

struct ra_key {
    mbedtls_rsa_context rsa;
    mbedtls_ctr_drbg_context drbg;
};

typedef struct {
    ra_entropy_fn fn;
    void *ctx;
} entropy_src;

static int seed_entropy(void *p, unsigned char *buf, size_t len)
{
    entropy_src *src = (entropy_src *)p;
    return src->fn(src->ctx, buf, len) == 0 ? 0 : -1;
}

ra_key *ra_keygen(ra_entropy_fn entropy, void *entropy_ctx)
{
    static const unsigned char pers[] = "symbiscord-remote-auth";
    entropy_src src;
    ra_key *key = (ra_key *)calloc(1, sizeof(ra_key));
    if (key == NULL)
        return NULL;
    src.fn = entropy;
    src.ctx = entropy_ctx;

    mbedtls_ctr_drbg_init(&key->drbg);
    mbedtls_rsa_init(&key->rsa);
    if (mbedtls_ctr_drbg_seed(&key->drbg, seed_entropy, &src, pers, sizeof(pers) - 1) != 0)
        goto fail;
    /* The DRBG keeps a pointer to the entropy source for reseeding; reseeding is off
     * by default (interval 10000 requests), and we never get near that. Clear it anyway
     * so nothing points at this stack frame after we return. */
    mbedtls_ctr_drbg_set_reseed_interval(&key->drbg, 0x7fffffff);
    if (mbedtls_rsa_set_padding(&key->rsa, MBEDTLS_RSA_PKCS_V21, MBEDTLS_MD_SHA256) != 0)
        goto fail;
    if (mbedtls_rsa_gen_key(&key->rsa, mbedtls_ctr_drbg_random, &key->drbg, 2048, 65537) != 0)
        goto fail;
    key->drbg.MBEDTLS_PRIVATE(f_entropy) = NULL;
    key->drbg.MBEDTLS_PRIVATE(p_entropy) = NULL;
    return key;

fail:
    ra_free(key);
    return NULL;
}

void ra_free(ra_key *key)
{
    if (key == NULL)
        return;
    mbedtls_rsa_free(&key->rsa);
    mbedtls_ctr_drbg_free(&key->drbg);
    free(key);
}

/* DER length prefix. */
static size_t der_len(unsigned char *p, size_t n)
{
    if (n < 0x80) { if (p) p[0] = (unsigned char)n; return 1; }
    if (n < 0x100) { if (p) { p[0] = 0x81; p[1] = (unsigned char)n; } return 2; }
    if (p) { p[0] = 0x82; p[1] = (unsigned char)(n >> 8); p[2] = (unsigned char)n; }
    return 3;
}

/* Writes a DER INTEGER from a big-endian unsigned magnitude. */
static size_t der_uint(unsigned char *p, const unsigned char *mag, size_t n)
{
    size_t pad, body, off = 0;
    while (n > 1 && mag[0] == 0) { mag++; n--; }
    pad = (mag[0] & 0x80) ? 1 : 0;
    body = n + pad;
    if (p) p[off] = 0x02;
    off++;
    off += der_len(p ? p + off : NULL, body);
    if (p) {
        if (pad) p[off] = 0;
        memcpy(p + off + pad, mag, n);
    }
    return off + body;
}

size_t ra_spki_der(const ra_key *key, unsigned char *out, size_t cap)
{
    /* SEQUENCE { SEQUENCE { OID rsaEncryption, NULL }, BIT STRING { RSAPublicKey } } */
    static const unsigned char alg[] = {
        0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00
    };
    unsigned char n[256], e[4];
    unsigned char inner[300];
    size_t nlen, elen, rsapub, bits, total, off = 0;

    if (mbedtls_rsa_export_raw(&key->rsa, n, sizeof(n), NULL, 0, NULL, 0, NULL, 0, e, sizeof(e)) != 0)
        return 0;

    /* RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER } */
    nlen = der_uint(NULL, n, sizeof(n));
    elen = der_uint(NULL, e, sizeof(e));
    rsapub = 1 + der_len(NULL, nlen + elen) + nlen + elen;
    if (rsapub > sizeof(inner))
        return 0;
    inner[0] = 0x30;
    off = 1 + der_len(inner + 1, nlen + elen);
    off += der_uint(inner + off, n, sizeof(n));
    off += der_uint(inner + off, e, sizeof(e));

    bits = 1 + rsapub;  /* leading "unused bits" byte */
    total = sizeof(alg) + 1 + der_len(NULL, bits) + bits;
    if (1 + der_len(NULL, total) + total > cap)
        return 0;

    off = 0;
    out[off++] = 0x30;
    off += der_len(out + off, total);
    memcpy(out + off, alg, sizeof(alg));
    off += sizeof(alg);
    out[off++] = 0x03;
    off += der_len(out + off, bits);
    out[off++] = 0x00;
    memcpy(out + off, inner, rsapub);
    return off + rsapub;
}

int ra_decrypt(ra_key *key, const unsigned char *in, size_t inlen,
               unsigned char *out, size_t cap)
{
    size_t olen = 0;
    if (inlen != mbedtls_rsa_get_len(&key->rsa))
        return -1;
    if (mbedtls_rsa_rsaes_oaep_decrypt(&key->rsa, mbedtls_ctr_drbg_random, &key->drbg,
                                       NULL, 0, &olen, in, out, cap) != 0)
        return -1;
    return (int)olen;
}

void ra_sha256(const unsigned char *data, size_t len, unsigned char out[32])
{
    mbedtls_sha256(data, len, out, 0);
}
