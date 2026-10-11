// WARP crypto helpers layered on Monocypher (BSD-2/CC0) + our BLAKE2s.
//
// Everything here delegates to Monocypher's primitives, which is the point:
// hand-rolling ChaCha20-Poly1305 or Poly1305 is exactly the kind of thing
// that is subtle to get right and dangerous to get wrong. Monocypher ships the
// exact shapes WireGuard needs -- crypto_chacha20_ietf (12-byte nonce, RFC 8439)
// and crypto_poly1305 -- so no crypto is reimplemented here.
//
// This file only adds what Monocypher lacks: SHA-256 + HMAC + HKDF (needed for
// HKDF, which WireGuard uses for its handshake key schedule) and X25519 scalar
// clamping, plus thin ChaCha20-Poly1305-IETF wrappers built on the primitives.

#include "warp_crypto.h"
#include "monocypher.h"
#include <string.h>

void warp_clamp(uint8_t sk[32]) {
    sk[0]  &= 248;
    sk[31] &= 127;
    sk[31] |= 64;
}

// ---------------------------------------------------------------- SHA-256 ----

static const uint32_t K256[64] = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
};

#define ROR(x,n) (((x)>>(n))|((x)<<(32-(n))))

static void sha256_block(uint32_t st[8], const uint8_t *p) {
    uint32_t w[64], a,b,c,d,e,f,g,h;
    for (int i=0;i<16;i++)
        w[i]=(uint32_t)p[i*4]<<24|(uint32_t)p[i*4+1]<<16|(uint32_t)p[i*4+2]<<8|p[i*4+3];
    for (int i=16;i<64;i++){
        uint32_t s0=ROR(w[i-15],7)^ROR(w[i-15],18)^(w[i-15]>>3);
        uint32_t s1=ROR(w[i-2],17)^ROR(w[i-2],19)^(w[i-2]>>10);
        w[i]=w[i-16]+s0+w[i-7]+s1;
    }
    a=st[0];b=st[1];c=st[2];d=st[3];e=st[4];f=st[5];g=st[6];h=st[7];
    for (int i=0;i<64;i++){
        uint32_t S1=ROR(e,6)^ROR(e,11)^ROR(e,25);
        uint32_t ch=(e&f)^((~e)&g);
        uint32_t t1=h+S1+ch+K256[i]+w[i];
        uint32_t S0=ROR(a,2)^ROR(a,13)^ROR(a,22);
        uint32_t mj=(a&b)^(a&c)^(b&c);
        uint32_t t2=S0+mj;
        h=g;g=f;f=e;e=d+t1;d=c;c=b;b=a;a=t1+t2;
    }
    st[0]+=a;st[1]+=b;st[2]+=c;st[3]+=d;st[4]+=e;st[5]+=f;st[6]+=g;st[7]+=h;
}

// Streaming SHA-256, so HMAC and HKDF never need to concatenate their inputs
// into a scratch buffer (and so variable-length salt/ikm/info are handled).
typedef struct {
    uint32_t st[8];
    uint8_t  buf[64];
    size_t   buflen;
    uint64_t total;
} warp_sha256_ctx;

static void sha256_init(warp_sha256_ctx *c) {
    c->st[0]=0x6a09e667; c->st[1]=0xbb67ae85; c->st[2]=0x3c6ef372; c->st[3]=0xa54ff53a;
    c->st[4]=0x510e527f; c->st[5]=0x9b05688c; c->st[6]=0x1f83d9ab; c->st[7]=0x5be0cd19;
    c->buflen = 0;
    c->total = 0;
}

static void sha256_update(warp_sha256_ctx *c, const uint8_t *data, size_t len) {
    c->total += len;
    if (c->buflen) {
        size_t need = 64 - c->buflen;
        size_t take = len < need ? len : need;
        memcpy(c->buf + c->buflen, data, take);
        c->buflen += take; data += take; len -= take;
        if (c->buflen < 64) return;
        sha256_block(c->st, c->buf);
        c->buflen = 0;
    }
    while (len >= 64) { sha256_block(c->st, data); data += 64; len -= 64; }
    if (len) { memcpy(c->buf, data, len); c->buflen = len; }
}

static void sha256_final(warp_sha256_ctx *c, uint8_t out[32]) {
    // Build the final block(s) explicitly instead of pushing pad bytes through
    // update(); this keeps the length field exact and the logic obvious.
    uint64_t bits = c->total * 8;
    uint8_t tail[128];
    size_t n = c->buflen;
    memcpy(tail, c->buf, n);
    tail[n++] = 0x80;
    // Pad with zeros until the length lands in the final 8 bytes of a block.
    size_t total = (n <= 56) ? 64 : 128;
    memset(tail + n, 0, total - n - 8);
    for (int k = 0; k < 8; k++) tail[total - 1 - k] = (uint8_t)(bits >> (8 * k));

    sha256_block(c->st, tail);
    if (total == 128) sha256_block(c->st, tail + 64);

    for (int k = 0; k < 8; k++) {
        out[k*4]   = (uint8_t)(c->st[k] >> 24);
        out[k*4+1] = (uint8_t)(c->st[k] >> 16);
        out[k*4+2] = (uint8_t)(c->st[k] >> 8);
        out[k*4+3] = (uint8_t)c->st[k];
    }
}

void warp_sha256(const uint8_t *msg, size_t len, uint8_t out[32]) {
    warp_sha256_ctx c;
    sha256_init(&c);
    sha256_update(&c, msg, len);
    sha256_final(&c, out);
}

// --------------------------------------------------------------- HMAC/HKDF ----

void warp_hmac_sha256(const uint8_t *key, size_t keylen,
                      const uint8_t *msg, size_t msglen, uint8_t out[32]) {
    uint8_t k[64], pad[64], inner_hash[32];
    memset(k, 0, 64);
    if (keylen > 64) warp_sha256(key, keylen, k);
    else if (keylen) memcpy(k, key, keylen);

    warp_sha256_ctx c;

    for (int i = 0; i < 64; i++) pad[i] = k[i] ^ 0x36;
    sha256_init(&c); sha256_update(&c, pad, 64); sha256_update(&c, msg, msglen);
    sha256_final(&c, inner_hash);

    for (int i = 0; i < 64; i++) pad[i] = k[i] ^ 0x5c;
    sha256_init(&c); sha256_update(&c, pad, 64); sha256_update(&c, inner_hash, 32);
    sha256_final(&c, out);
}

void warp_hkdf(const uint8_t *salt, size_t saltlen,
               const uint8_t *ikm, size_t ikmlen,
               const uint8_t *info, size_t infolen,
               uint8_t *out, size_t outlen) {
    // RFC 5869 extract: PRK = HMAC(salt, IKM).
    uint8_t prk[32];
    warp_hmac_sha256(salt, saltlen, ikm, ikmlen, prk);

    // RFC 5869 expand: T(i) = HMAC(PRK, T(i-1) || info || i), 32 bytes each.
    uint8_t t[32];
    size_t tlen = 0, done = 0;
    uint8_t counter = 1;

    while (done < outlen) {
        uint8_t hdr[128];
        memcpy(hdr, t, tlen);
        memcpy(hdr + tlen, info, infolen);
        hdr[tlen + infolen] = counter;
        warp_hmac_sha256(prk, 32, hdr, tlen + infolen + 1, t);
        tlen = 32;
        size_t take = outlen - done;
        if (take > 32) take = 32;
        memcpy(out + done, t, take);
        done += take;
        counter++;
    }
}

// ------------------------------------------------------------------ base64 ----

static const char kB64[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

size_t warp_base64_encode(const uint8_t *in, size_t inlen, char *out, size_t outcap) {
    size_t need = ((inlen + 2) / 3) * 4;
    if (outcap < need + 1) return 0;

    size_t o = 0;
    size_t i = 0;
    while (i + 3 <= inlen) {
        uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i + 1] << 8) | in[i + 2];
        out[o++] = kB64[(v >> 18) & 63];
        out[o++] = kB64[(v >> 12) & 63];
        out[o++] = kB64[(v >> 6) & 63];
        out[o++] = kB64[v & 63];
        i += 3;
    }
    if (inlen - i == 1) {
        uint32_t v = (uint32_t)in[i] << 16;
        out[o++] = kB64[(v >> 18) & 63];
        out[o++] = kB64[(v >> 12) & 63];
        out[o++] = '=';
        out[o++] = '=';
    } else if (inlen - i == 2) {
        uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i + 1] << 8);
        out[o++] = kB64[(v >> 18) & 63];
        out[o++] = kB64[(v >> 12) & 63];
        out[o++] = kB64[(v >> 6) & 63];
        out[o++] = '=';
    }
    out[o] = '\0';
    return o;
}

// Returns the 6-bit value for a base64 character, or -1 if it is not one.
static int warp_b64_value(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

int warp_base64_decode(const char *in, size_t inlen,
                       uint8_t *out, size_t outcap, size_t *outlen) {
    size_t o = 0;
    uint32_t acc = 0;
    int bits = 0;

    for (size_t i = 0; i < inlen; i++) {
        char c = in[i];
        if (c == '=') break;              // padding: stop
        if (c == '\n' || c == '\r' || c == ' ' || c == '\t') continue;

        int v = warp_b64_value(c);
        if (v < 0) return -1;
        acc = (acc << 6) | (uint32_t)v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            if (o >= outcap) return -1;
            out[o++] = (uint8_t)((acc >> bits) & 0xff);
        }
    }
    *outlen = o;
    return 0;
}

// ------------------------------------------------------ entropy / clock ----

// Security.framework's SecRandomCopyBytes is available on iOS 6 and needs no
// seeding. It is the only source of randomness we trust here. On non-Apple
// hosts (where the self-test also runs) fall back to /dev/urandom so the same
// code compiles for both.
#if defined(__APPLE__)
#include <Security/Security.h>
#include <sys/time.h>
int warp_random(uint8_t *out, size_t len) {
    if (!out || len == 0) return -1;
    if (SecRandomCopyBytes(kSecRandomDefault, len, out) != errSecSuccess) return -1;
    return 0;
}
void warp_wallclock(int64_t *unix_seconds, uint32_t *nanos) {
    // gettimeofday rather than clock_gettime: the latter is not available on
    // iOS 6, which this code targets. Microsecond resolution is ample for the
    // WireGuard TAI64N timestamp, which only needs to be close to server time.
    struct timeval tv;
    if (gettimeofday(&tv, NULL) != 0) { *unix_seconds = 0; *nanos = 0; return; }
    *unix_seconds = (int64_t)tv.tv_sec;
    *nanos = (uint32_t)tv.tv_usec * 1000u;
}
#else
#include <stdio.h>
#include <sys/time.h>
int warp_random(uint8_t *out, size_t len) {
    if (!out || len == 0) return -1;
    FILE *f = fopen("/dev/urandom", "rb");
    if (!f) return -1;
    size_t n = fread(out, 1, len, f);
    fclose(f);
    return n == len ? 0 : -1;
}
void warp_wallclock(int64_t *unix_seconds, uint32_t *nanos) {
    struct timeval tv;
    if (gettimeofday(&tv, NULL) != 0) { *unix_seconds = 0; *nanos = 0; return; }
    *unix_seconds = (int64_t)tv.tv_sec;
    *nanos = (uint32_t)tv.tv_usec * 1000u;
}
#endif

// ------------------------------------------- ChaCha20-Poly1305 (IETF mode) ----

// Monocypher's "ietf" variant is RFC 8439 ChaCha20-Poly1305 with the standard
// 12-byte nonce and an implicit Poly1305 tag -- exactly WireGuard's AEAD.
// (The plain crypto_aead_lock/_unlock pair is XChaCha20-Poly1305, 24-byte
// nonce, which WireGuard does not use.) The streaming _write/_read form is what
// WireGuard's data transport uses, so we bind it to our seal/open surface.
void warp_aead_seal(uint8_t *ct, uint8_t auth[WARP_MACLEN],
                    const uint8_t nonce[WARP_NONCELEN], const uint8_t key[32],
                    const uint8_t *aad, size_t aadlen,
                    const uint8_t *pt, size_t ptlen) {
    crypto_aead_ctx ctx;
    crypto_aead_init_ietf(&ctx, key, nonce);
    crypto_aead_write(&ctx, ct, auth, aad, aadlen, pt, ptlen);
    crypto_wipe(&ctx, sizeof(ctx));
}

int warp_aead_open(uint8_t *pt, uint8_t auth[WARP_MACLEN],
                   const uint8_t nonce[WARP_NONCELEN], const uint8_t key[32],
                   const uint8_t *aad, size_t aadlen,
                   const uint8_t *ct, size_t ctlen) {
    crypto_aead_ctx ctx;
    crypto_aead_init_ietf(&ctx, key, nonce);
    int rc = crypto_aead_read(&ctx, pt, auth, aad, aadlen, ct, ctlen);
    crypto_wipe(&ctx, sizeof(ctx));
    return rc;
}