# Bundled third-party code

Only used by direct mode (see `docs/DIRECT-MODE.md`). Unmodified copies, except one file:
`mbedtls/include/mbedtls/mbedtls_config.h` is replaced by a one-line include of
`../native/mbedtls_symbiscord_config.h` (Symbian's MMP can't pass the quoted
`MBEDTLS_CONFIG_FILE` macro reliably).

`qrcodegen/LICENSE.txt` is not an upstream file: upstream ships no license file, so it
holds the MIT notice copied verbatim from the header of `qrcodegen.c`.

| Library | Version | Source | Checksum | License | Used for |
|---|---|---|---|---|---|
| mbedTLS | 3.6.8 (LTS) | github.com/Mbed-TLS/mbedtls release `mbedtls-3.6.8.tar.bz2` | tarball sha256 `bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b` | Apache-2.0 (`mbedtls/LICENSE`) | RSA-2048 keygen + RSA-OAEP/SHA-256 for QR sign-in. Only 13 library files are built; config in `../native/mbedtls_symbiscord_config.h` |
| QR Code generator (C) | v1.8.0 (`720f62bd`) | github.com/nayuki/QR-Code-generator `c/qrcodegen.{c,h}` | `.c` sha256 `300eff07…1403`, `.h` sha256 `e82df4bf…b589` | MIT (`qrcodegen/LICENSE.txt`) | Drawing the sign-in QR code |
