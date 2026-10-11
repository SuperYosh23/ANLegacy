#ifndef WARP_CRYPTO_H
#define WARP_CRYPTO_H

#include <stdint.h>
#include <stddef.h>

#define WARP_KEYLEN   32
#define WARP_NONCELEN 12
#define WARP_MACLEN   16

void warp_clamp(uint8_t sk[32]);                       // X25519 scalar clamp
void warp_hkdf(const uint8_t *salt, size_t saltlen,
               const uint8_t *ikm, size_t ikmlen,
               const uint8_t *info, size_t infolen,
               uint8_t *out, size_t outlen);            // HKDF-SHA256, RFC 5869
void warp_hmac_sha256(const uint8_t *key, size_t keylen,
                      const uint8_t *msg, size_t msglen, uint8_t out[32]);
void warp_sha256(const uint8_t *msg, size_t msglen, uint8_t out[32]);

// ChaCha20-Poly1305 in IETF (12-byte nonce) mode, which is what WireGuard uses.
// auth is a 16-byte buffer (may be NULL for seal).
void warp_aead_seal(uint8_t *ct, uint8_t auth[WARP_MACLEN],
                    const uint8_t nonce[WARP_NONCELEN], const uint8_t key[32],
                    const uint8_t *aad, size_t aadlen,
                    const uint8_t *pt, size_t ptlen);
int  warp_aead_open(uint8_t *pt, uint8_t auth[WARP_MACLEN],
                    const uint8_t nonce[WARP_NONCELEN], const uint8_t key[32],
                    const uint8_t *aad, size_t aadlen,
                    const uint8_t *ct, size_t ctlen);

// ------------------------------------------------------------------ base64 ----
// Foundation's -[NSData base64EncodedStringWithOptions:] and
// -[NSData initWithBase64EncodedString:options:] are iOS 7+. The armv7 slice
// targets iOS 6, so we carry our own. Both are exercised by the self-test.

// Writes outlen characters plus a NUL into out; returns the number of
// characters written (excluding the NUL), or 0 if outcap is too small.
size_t warp_base64_encode(const uint8_t *in, size_t inlen, char *out, size_t outcap);

// Decodes ASCII base64, ignoring whitespace and any padding. Returns 0 on
// success, -1 on malformed input or insufficient capacity. *outlen receives the
// decoded byte count.
int warp_base64_decode(const char *in, size_t inlen,
                       uint8_t *out, size_t outcap, size_t *outlen);

// Fill `len` bytes from the OS CSPRNG. Returns 0 on success, -1 on failure.
int warp_random(uint8_t *out, size_t len);

// Current wall-clock time as a Unix timestamp plus nanoseconds, for the
// WireGuard TAI64N handshake timestamp.
void warp_wallclock(int64_t *unix_seconds, uint32_t *nanos);

int warp_selftest(void);   // returns number of failures

#endif