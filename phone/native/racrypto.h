/* Crypto for Discord's QR sign-in ("remote auth"), done on the phone.
 *
 * Discord's remote-auth gateway wants the client's RSA-2048 public key as base64 DER
 * SubjectPublicKeyInfo, and sends back a nonce and later the user's token encrypted with
 * RSA-OAEP / SHA-256. The SDK's OpenSSL (0.9.8g) can't do OAEP with SHA-256, so this
 * uses a small mbedTLS subset. Plain C: tested on the host, compiled by GCCE on Symbian.
 */
#ifndef SYMBISCORD_RACRYPTO_H
#define SYMBISCORD_RACRYPTO_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Fills buf with len cryptographically secure random bytes. Returns 0 on success. */
typedef int (*ra_entropy_fn)(void *ctx, unsigned char *buf, size_t len);

typedef struct ra_key ra_key;

/* Generates a fresh RSA-2048 key (slow on a phone: run it off the UI thread).
 * Returns NULL on failure. */
ra_key *ra_keygen(ra_entropy_fn entropy, void *entropy_ctx);
void ra_free(ra_key *key);

/* DER SubjectPublicKeyInfo of the public key. Returns its length, or 0 if cap is too
 * small (300 bytes always suffices for RSA-2048). */
size_t ra_spki_der(const ra_key *key, unsigned char *out, size_t cap);

/* RSA-OAEP (SHA-256, empty label) decryption. Returns the plaintext length, or -1. */
int ra_decrypt(ra_key *key, const unsigned char *in, size_t inlen,
               unsigned char *out, size_t cap);

/* SHA-256 of data into out[32]. */
void ra_sha256(const unsigned char *data, size_t len, unsigned char out[32]);

#ifdef __cplusplus
}
#endif

#endif
