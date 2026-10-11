#ifndef WARP_BLAKE2S_H
#define WARP_BLAKE2S_H

#include <stdint.h>
#include <stddef.h>

#define WARP_BLAKE2S_OUTBYTES 32
#define WARP_BLAKE2S_BLOCKBYTES 64

typedef struct {
    uint32_t h[8];
    uint32_t t[2];
    uint32_t f[2];
    uint8_t  buf[WARP_BLAKE2S_BLOCKBYTES];
    size_t   buflen;
    size_t   outlen;
    uint32_t keylen;
} blake2s_state;

void warp_blake2s_init(blake2s_state *S, size_t outlen,
                       const void *key, size_t keylen);
void warp_blake2s_update(blake2s_state *S, const void *in, size_t inlen);
void warp_blake2s_final(blake2s_state *S, void *out, size_t outlen);
void warp_blake2s(void *out, size_t outlen, const void *in, size_t inlen,
                  const void *key, size_t keylen);

#endif