// BLAKE2s (RFC 7693) -- written from the RFC against the iOS 9.3 SDK.
//
// Monocypher ships BLAKE2b but not BLAKE2s, and WireGuard's handshake MAC
// (mac1/mac2) and HKDF are both built on BLAKE2s. Implemented here from the
// public specification so there is no licensing question.
//
// Correctness is checkable: RFC 7693 Appendix A gives the BLAKE2s-256 test
// vector for the input "abc", and the official blake2s-kat.txt vectors cover
// the keyed and multi-block paths. warp_selftest.c runs them.

#include "warp_blake2s.h"
#include <string.h>

static const uint32_t kIV[8] = {
    0x6A09E667u, 0xBB67AE85u, 0x3C6EF372u, 0xA54FF53Au,
    0x510E527Fu, 0x9B05688Cu, 0x1F83D9ABu, 0x5BE0CD19u,
};

static const uint8_t kSigma[10][16] = {
    { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15},
    {14,10, 4, 8, 9,15,13, 6, 1,12, 0, 2,11, 7, 5, 3},
    {11, 8,12, 0, 5, 2,15,13,10,14, 3, 6, 7, 1, 9, 4},
    { 7, 9, 3, 1,13,12,11,14, 2, 6, 5,10, 4, 0,15, 8},
    { 9, 0, 5, 7, 2, 4,10,15,14, 1,11,12, 6, 8, 3,13},
    { 2,12, 6,10, 0,11, 8, 3, 4,13, 7, 5,15,14, 1, 9},
    {12, 5, 1,15,14,13, 4,10, 0, 7, 6, 3, 9, 2, 8,11},
    {13,11, 7,14,12, 1, 3, 9, 5, 0,15, 4, 8, 6, 2,10},
    { 6,15,14, 9,11, 3, 0, 8,12, 2,13, 7, 1, 4,10, 5},
    {10, 2, 8, 4, 7, 6, 1, 5,15,11, 9,14, 3,12,13, 0},
};

static inline uint32_t rotr32(uint32_t w, unsigned c) {
    return (w >> c) | (w << (32 - c));
}

static inline uint32_t load32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static inline void store32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

static void blake2s_compress(blake2s_state *S, const uint8_t block[64]) {
    uint32_t m[16], v[16];
    for (int i = 0; i < 16; i++) m[i] = load32(block + i * 4);
    for (int i = 0; i < 8; i++) v[i] = S->h[i];
    for (int i = 0; i < 8; i++) v[8 + i] = kIV[i];

    v[12] ^= S->t[0];
    v[13] ^= S->t[1];
    v[14] ^= S->f[0];
    v[15] ^= S->f[1];

// G mixes one column/diagonal pair. `rnd` is the round (0..9) selecting the
// sigma permutation; `a`..`d` are the v[] indices for that G call.
#define G(rnd, a, b, c, d)                     \
    do {                                       \
        a = a + b + m[kSigma[rnd][0]];         \
        d = rotr32(d ^ a, 16);                 \
        c = c + d;                             \
        b = rotr32(b ^ c, 12);                 \
        a = a + b + m[kSigma[rnd][1]];         \
        d = rotr32(d ^ a, 8);                  \
        c = c + d;                             \
        b = rotr32(b ^ c, 7);                  \
    } while (0)

#define G2(rnd, a, b, c, d, x, y)              \
    do {                                       \
        a = a + b + m[kSigma[rnd][x]];         \
        d = rotr32(d ^ a, 16);                 \
        c = c + d;                             \
        b = rotr32(b ^ c, 12);                 \
        a = a + b + m[kSigma[rnd][y]];         \
        d = rotr32(d ^ a, 8);                  \
        c = c + d;                             \
        b = rotr32(b ^ c, 7);                  \
    } while (0)

    for (int rnd = 0; rnd < 10; rnd++) {
        // Columns: message indices kSigma[rnd][0], [2], [4]... for the
        // first half and [1], [3], [5]... for the second half of each G.
        G2(rnd, v[0], v[4], v[8],  v[12], 0, 1);
        G2(rnd, v[1], v[5], v[9],  v[13], 2, 3);
        G2(rnd, v[2], v[6], v[10], v[14], 4, 5);
        G2(rnd, v[3], v[7], v[11], v[15], 6, 7);
        // Diagonals.
        G2(rnd, v[0], v[5], v[10], v[15], 8, 9);
        G2(rnd, v[1], v[6], v[11], v[12], 10, 11);
        G2(rnd, v[2], v[7], v[8],  v[13], 12, 13);
        G2(rnd, v[3], v[4], v[9],  v[14], 14, 15);
    }

#undef G
#undef G2

    for (int i = 0; i < 8; i++) S->h[i] ^= v[i] ^ v[i + 8];
    S->f[1] = 0; // last block
}

void warp_blake2s_init(blake2s_state *S, size_t outlen,
                       const void *key, size_t keylen) {
    memset(S, 0, sizeof(*S));
    for (int i = 0; i < 8; i++) S->h[i] = kIV[i];
    // parameter block: digest_length | key_length<<8 | fanout<<16 | depth<<24
    S->h[0] ^= 0x01010000u ^ ((uint32_t)keylen << 8) ^ (uint32_t)outlen;
    S->outlen = outlen;
    S->keylen = (uint32_t)keylen;
    if (keylen > 0) {
        uint8_t block[64];
        memset(block, 0, sizeof(block));
        memcpy(block, key, keylen);
        warp_blake2s_update(S, block, sizeof(block));
    }
}

void warp_blake2s_update(blake2s_state *S, const void *data, size_t len) {
    const uint8_t *in = (const uint8_t *)data;
    while (len > 0) {
        if (S->buflen == 64) {
            // Only compress a full buffer once we know more data follows,
            // otherwise the final block is compressed twice.
            S->t[0] += 64;
            if (S->t[0] < 64) S->t[1]++;
            blake2s_compress(S, S->buf);
            S->buflen = 0;
        }
        size_t take = 64 - S->buflen;
        if (take > len) take = len;
        memcpy(S->buf + S->buflen, in, take);
        S->buflen += take;
        in += take;
        len -= take;
    }
}

void warp_blake2s_final(blake2s_state *S, void *out, size_t outlen) {
    S->t[0] += (uint32_t)S->buflen;
    if (S->t[0] < S->buflen) S->t[1]++;
    S->f[0] = 0xFFFFFFFFu;
    memset(S->buf + S->buflen, 0, 64 - S->buflen);
    blake2s_compress(S, S->buf);

    uint8_t full[32];
    for (int i = 0; i < 8; i++) store32(full + i * 4, S->h[i]);
    size_t n = outlen < S->outlen ? outlen : S->outlen;
    memcpy(out, full, n);
    memset(full, 0, sizeof(full));
}

void warp_blake2s(void *out, size_t outlen, const void *in, size_t inlen,
                  const void *key, size_t keylen) {
    blake2s_state S;
    warp_blake2s_init(&S, outlen, key, keylen);
    warp_blake2s_update(&S, in, inlen);
    warp_blake2s_final(&S, out, outlen);
}