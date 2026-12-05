/* mbedTLS build config for Symbiscord: only what Discord's QR sign-in needs
 * (RSA-2048 key generation, RSA-OAEP with SHA-256 decryption, a CTR-DRBG seeded
 * from the OS). No TLS, no PSA, no platform entropy (we feed our own). */
#ifndef SYMBISCORD_MBEDTLS_CONFIG_H
#define SYMBISCORD_MBEDTLS_CONFIG_H

#define MBEDTLS_BIGNUM_C
#define MBEDTLS_GENPRIME
#define MBEDTLS_RSA_C
#define MBEDTLS_OID_C           /* required by RSA_C */
#define MBEDTLS_ASN1_PARSE_C    /* rsa.c key (de)serialisers */
#define MBEDTLS_ASN1_WRITE_C
#define MBEDTLS_PKCS1_V21
#define MBEDTLS_MD_C
#define MBEDTLS_SHA256_C
#define MBEDTLS_AES_C
#define MBEDTLS_AES_ROM_TABLES
#define MBEDTLS_CTR_DRBG_C

/* No 128-bit integer type on 32-bit ARM GCCE; plain C everywhere. */
#define MBEDTLS_NO_UDBL_DIVISION

/* platform_util.c's zeroize keeps memset's address in a static data pointer. On
 * Symbian memset is a DLL import, and elf2e32 rejects data relocations to imports
 * (E1065). racrypto.c provides mbedtls_platform_zeroize() instead. */
#define MBEDTLS_PLATFORM_ZEROIZE_ALT

#endif
