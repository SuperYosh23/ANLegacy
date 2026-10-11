// WireGuard Noise_IKpsk2 handshake and transport data packets.
//
// Written from the public WireGuard protocol specification. The scheme is:
//
//   handshake (Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s)
//       msg1 (initiation, 148B) : -> e, es, s, ss
//       msg2 (response,   168B) : <- e, ee, se
//   then KDF2 splits the chaining key into directional traffic keys.
//
// Every hash is BLAKE2s-256 (not SHA-256); every AEAD is ChaCha20-Poly1305
// with a 12-byte nonce. Those are exactly the primitives warp_crypto provides.

#include "warp_handshake.h"
#include "warp_crypto.h"
#include "warp_blake2s.h"
#include "monocypher.h"
#include <string.h>

#define INITIAL_CHAIN_KEY_LABEL "Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s"

static const uint8_t ZERO_NONCE[12] = {0};
static const uint8_t MAC1_LABEL[8] = {'m','a','c','1','-','-','-','-'};
static const uint8_t MAC2_LABEL[8] = {'m','a','c','2','-','-','-','-'};
static const uint8_t ZERO_COOKIE[WARP_COOKIELEN] = {0};

// TAI64N: 8 bytes of TAI64 label (big-endian) + 4 bytes of nanoseconds.
// The TAI64 label counts seconds from 1970-01-01 00:00:10 TAI, i.e. Unix
// seconds offset by 2^62 + 10.
#define TAI64_EPOCH_OFFSET 0x400000000000000AULL

// ------------------------------------------------------------------ helpers --

// WarpGuard's HKDF is built from BLAKE2s in a specific pattern, and is NOT
// RFC 5869 HKDF:
//
//   KDF1(t0, h, key):  t0   = HASH(t0)
//                      temp = HASH(t0 || key)
//                      h    = HASH(h || temp)
//   KDF2(t0, h, key):  KDF1, then key = HASH(t0)
//   KDF3(t0, h, key):  temp = HASH(t0 || key); h = HASH(h || temp)
//
// All unkeyed BLAKE2s over concatenated inputs. The keyed BLAKE2s mode is used
// only for the mac1/mac2 computation below.

static void warp_hash(uint8_t out[32], const uint8_t *in, size_t len) {
    warp_blake2s(out, 32, in, len, NULL, 0);
}

// HASH(a(32) || b), without allocating.
static void warp_hash2(uint8_t out[32], const uint8_t a[32], const uint8_t *b, size_t blen) {
    uint8_t buf[64];
    memcpy(buf, a, 32);
    if (blen == 32) {
        memcpy(buf + 32, b, 32);
        warp_hash(out, buf, 64);
    } else {
        warp_hash(out, buf, 32);              // partial
        uint8_t part[32];
        warp_hash(part, b, blen);
        uint8_t join[64];
        memcpy(join, out, 32);
        memcpy(join + 32, part, 32);
        warp_hash(out, join, 64);
    }
}

// KDF1 over a chaining key and hash with a variable-length key. WireGuard feeds
// the *whole* ciphertext (including the 16-byte Poly1305 tag) into the hash, so
// the length genuinely varies: 32 for the ephemeral, 48 for encrypted_static.
static void warp_kdf1n(uint8_t t0[32], uint8_t h[32], const uint8_t *key, size_t keylen) {
    uint8_t temp[32];
    warp_hash(t0, t0, 32);                     // t0 = HASH(t0)
    warp_hash2(temp, t0, key, keylen);         // temp = HASH(t0 || key), t0 unchanged
    warp_hash(t0, temp, 32);                   // t0 = HASH(temp)
    uint8_t hb[64];
    memcpy(hb, h, 32);
    memcpy(hb + 32, temp, 32);
    warp_hash(h, hb, 64);                      // h = HASH(h || temp)
}

// kdf1 for the common 32-byte case.
static void warp_kdf1(uint8_t t0[32], uint8_t h[32], const uint8_t key[32]) {
    warp_kdf1n(t0, h, key, 32);
}

static void warp_kdf2(uint8_t t0[32], uint8_t h[32], uint8_t key[32]) {
    warp_kdf1(t0, h, key);
    warp_hash(key, t0, 32);
}

// keyed BLAKE2s, used only for mac1/mac2.
//
// Callers legitimately pass the same buffer as both `out` and `key`, because
// the WireGuard key schedule chains through one buffer. warp_blake2s reads the
// key while writing the output, so aliasing is not safe here; copy the key
// first so out == key is well defined.
static void warp_mac(uint8_t out[32], const uint8_t key[32], const uint8_t *data, size_t len) {
    uint8_t k[32];
    memcpy(k, key, 32);
    warp_blake2s(out, 32, data, len, k, 32);
}

static void warp_mac1_key(uint8_t out[32], const uint8_t remote_static[32]) {
    uint8_t proto[32];
    warp_hash(proto, (const uint8_t *)INITIAL_CHAIN_KEY_LABEL, sizeof(INITIAL_CHAIN_KEY_LABEL) - 1);
    warp_mac(out, proto, MAC1_LABEL, sizeof(MAC1_LABEL));
    warp_mac(out, out, remote_static, 32);
}

static void warp_mac2_key(uint8_t out[32], const uint8_t remote_static[32],
                          const uint8_t cookie[WARP_COOKIELEN]) {
    uint8_t proto[32];
    warp_hash(proto, (const uint8_t *)INITIAL_CHAIN_KEY_LABEL, sizeof(INITIAL_CHAIN_KEY_LABEL) - 1);
    warp_mac(out, proto, MAC2_LABEL, sizeof(MAC2_LABEL));
    warp_mac(out, out, cookie, WARP_COOKIELEN);
    warp_mac(out, out, remote_static, 32);
}

int warp_check_mac1(const uint8_t mac1[WARP_MACLEN],
                    const uint8_t *msg, size_t len_without_mac,
                    const uint8_t hash[32],
                    const uint8_t remote_static[32]) {
    uint8_t key[32], t[32], full[32];
    warp_mac1_key(key, remote_static);
    warp_mac(t, key, msg, len_without_mac);
    warp_mac(full, t, hash, 32);
    return crypto_verify16(mac1, full) == 0 ? 0 : -1;
}

static void warp_compute_mac2(uint8_t out[WARP_MACLEN],
                              const uint8_t *msg, size_t len_without_mac2,
                              const uint8_t hash[32],
                              const uint8_t remote_static[32],
                              const uint8_t cookie[WARP_COOKIELEN]) {
    uint8_t key[32], t[32], full[32];
    warp_mac2_key(key, remote_static, cookie);
    warp_mac(t, key, msg, len_without_mac2);
    warp_mac(full, t, hash, 32);
    memcpy(out, full, WARP_MACLEN);
}

// -------------------------------------------------------------- timestamp ----

void warp_tai64n(uint8_t out[WARP_TIMESTAMPLEN], int64_t unix_seconds, uint32_t nanos) {
    uint64_t label = (uint64_t)unix_seconds + TAI64_EPOCH_OFFSET;
    for (int i = 0; i < 8; i++) out[i] = (uint8_t)(label >> (8 * (7 - i)));
    for (int i = 0; i < 4; i++) out[8 + i] = (uint8_t)(nanos >> (8 * (3 - i)));
}

// ---------------------------------------------------------- AEAD helpers ----

// WireGuard lays out ciphertext||tag contiguously; our AEAD writes them
// separately, so concatenate here.
static void warp_encrypt(uint8_t *out, const uint8_t aad[32],
                         const uint8_t *pt, size_t ptlen,
                         const uint8_t key[32], const uint8_t nonce[12]) {
    uint8_t mac[WARP_MACLEN];
    warp_aead_seal(out, mac, nonce, key, aad, 32, pt, ptlen);
    memcpy(out + ptlen, mac, WARP_MACLEN);
}

static int warp_decrypt(uint8_t *out, const uint8_t *ct, size_t ctlen,
                        const uint8_t aad[32], const uint8_t key[32],
                        const uint8_t nonce[12]) {
    uint8_t mac[WARP_MACLEN];
    if (ctlen < WARP_MACLEN) return -1;
    size_t ptlen = ctlen - WARP_MACLEN;
    memcpy(mac, ct + ptlen, WARP_MACLEN);
    return warp_aead_open(out, mac, nonce, key, aad, 32, ct, ptlen);
}

// Shared prologue: initialise ck/h and absorb the responder's static key.
static void warp_handshake_start(warp_handshake *s, const uint8_t remote_static[32]) {
    warp_hash(s->chaining_key, (const uint8_t *)INITIAL_CHAIN_KEY_LABEL,
              sizeof(INITIAL_CHAIN_KEY_LABEL) - 1);
    memcpy(s->hash, s->chaining_key, 32);
    // Noise_IK pre-message: responder static is known before the first message.
    warp_hash2(s->hash, s->hash, remote_static, 32);
}

// ------------------------------------------------------------------------
// Initiator
// ------------------------------------------------------------------------

int warp_create_initiation(warp_msg_initiation *msg,
                           const uint8_t private_key[32],
                           const uint8_t remote_static[32],
                           const uint8_t sender_index[4],
                           warp_handshake *state) {
    if (!msg || !private_key || !remote_static || !sender_index || !state) return -1;
    memset(msg, 0, sizeof(*msg));
    memset(state, 0, sizeof(*state));

    memcpy(state->local_static_private, private_key, 32);
    crypto_x25519_public_key(state->local_static_public, private_key);
    memcpy(state->remote_static_public, remote_static, 32);

    warp_handshake_start(state, remote_static);

    // e: fresh ephemeral, X25519-clamped.
    if (warp_random(state->ephemeral_private, 32) != 0) return -1;
    warp_clamp(state->ephemeral_private);
    crypto_x25519_public_key(state->ephemeral_public, state->ephemeral_private);

    // -> e
    msg->type = WARP_MSG_HANDSHAKE_INITIATION;
    memset(msg->reserved, 0, 3);
    memcpy(msg->sender, sender_index, 4);
    memcpy(msg->ephemeral, state->ephemeral_public, 32);
    warp_kdf1(state->chaining_key, state->hash, state->ephemeral_public);

    // -> es : DH(e, rs) feeds the chaining key, then encrypt our static key.
    uint8_t dh[32];
    crypto_x25519(dh, state->ephemeral_private, remote_static);
    warp_kdf1(state->chaining_key, state->hash, dh);
    crypto_wipe(dh, sizeof(dh));

    warp_encrypt(msg->encrypted_static, state->hash,
                 state->local_static_public, 32,
                 state->chaining_key, ZERO_NONCE);
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_static, 32 + WARP_MACLEN);

    // -> s : encrypt a TAI64N timestamp.
    uint8_t ts[WARP_TIMESTAMPLEN];
    int64_t secs = 0;
    uint32_t nanos = 0;
    warp_wallclock(&secs, &nanos);
    warp_tai64n(ts, secs, nanos);
    warp_encrypt(msg->encrypted_timestamp, state->hash, ts, sizeof(ts),
                 state->chaining_key, ZERO_NONCE);
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_timestamp,
               WARP_TIMESTAMPLEN + WARP_MACLEN);

    // mac1 over everything before mac2; mac2 is zero until we hold a cookie.
    const uint8_t *p = (const uint8_t *)msg;
    size_t mac1_off = offsetof(warp_msg_initiation, mac1);
    {
        uint8_t key[32], t[32], full[32];
        warp_mac1_key(key, remote_static);
        warp_mac(t, key, p, mac1_off);
        warp_mac(full, t, state->hash, 32);
        memcpy(msg->mac1, full, WARP_MACLEN);
    }
    memset(msg->mac2, 0, WARP_MACLEN);

    return 0;
}

int warp_consume_response(warp_handshake *state,
                          const warp_msg_response *msg,
                          const uint8_t expected_sender[4],
                          uint8_t send_key[32], uint8_t recv_key[32]) {
    if (!state || !msg || !send_key || !recv_key) return -1;

    const uint8_t *p = (const uint8_t *)msg;
    if (p[0] != WARP_MSG_HANDSHAKE_RESPONSE) return -1;
    if (memcmp(msg->sender, expected_sender, 4) != 0) return -1;

    // <- e
    memcpy(state->remote_ephemeral_public, msg->ephemeral, 32);
    warp_kdf1(state->chaining_key, state->hash, state->remote_ephemeral_public);

    // <- ee : DH(e_i, e_r)
    uint8_t dh[32];
    crypto_x25519(dh, state->ephemeral_private, state->remote_ephemeral_public);
    warp_kdf1(state->chaining_key, state->hash, dh);

    // <- AEAD(empty): consume the responder's confirmation tag before anything
    // else, and mix it in. Skipping this desynchronises the chaining key.
    if (warp_decrypt(dh, msg->encrypted_nothing, WARP_MACLEN,
                     state->hash, state->chaining_key, ZERO_NONCE) != 0) {
        crypto_wipe(dh, sizeof(dh));
        return -1;
    }
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_nothing, WARP_MACLEN);

    // <- se : DH(e_i, s_r) using the responder's static key, which we only
    // learn now -- so this DH cannot be mixed until after decryption, and is
    // therefore computed with the peer's *public* key from the wire.
    // Note the ordering below must match warp_create_response exactly.

    // The responder's static key is encrypted under the current chaining key.
    uint8_t peer_static[32];
    uint8_t nonce1[12] = {0}; nonce1[0] = 1;
    if (warp_decrypt(peer_static, msg->encrypted_static, 32 + WARP_MACLEN,
                     state->hash, state->chaining_key, nonce1) != 0) {
        crypto_wipe(dh, sizeof(dh));
        return -1;
    }
    // <- se : now that we know s_r, mix DH(e_i, s_r) and absorb the ciphertext.
    crypto_x25519(dh, state->ephemeral_private, peer_static);
    warp_kdf1(state->chaining_key, state->hash, dh);
    crypto_wipe(dh, sizeof(dh));
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_static, 32 + WARP_MACLEN);

    // <- timestamp, under nonce 2
    uint8_t ts[WARP_TIMESTAMPLEN];
    uint8_t nonce2[12] = {0}; nonce2[0] = 2;
    if (warp_decrypt(ts, msg->encrypted_timestamp, WARP_TIMESTAMPLEN + WARP_MACLEN,
                     state->hash, state->chaining_key, nonce2) != 0) {
        crypto_wipe(dh, sizeof(dh));
        return -1;
    }
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_timestamp,
               WARP_TIMESTAMPLEN + WARP_MACLEN);

    // mac1 authenticates the whole exchange against the responder's static key.
    if (warp_check_mac1(msg->mac1, p, offsetof(warp_msg_response, mac1),
                        state->hash, peer_static) != 0) {
        crypto_wipe(dh, sizeof(dh));
        crypto_wipe(peer_static, sizeof(peer_static));
        return -1;
    }

    // Split into directional traffic keys.
    uint8_t temp[32];
    memcpy(temp, state->chaining_key, 32);
    warp_kdf2(state->chaining_key, state->hash, temp);
    memcpy(send_key, temp, 32);              // we send with temp[0:32]
    memcpy(recv_key, state->chaining_key, 32);

    crypto_wipe(dh, sizeof(dh));
    return 0;
}

// ------------------------------------------------------------------------
// Responder (for the round-trip self-test; a client does not need this)
// ------------------------------------------------------------------------

int warp_consume_initiation(warp_handshake *state,
                            const warp_msg_initiation *msg,
                            const uint8_t static_private[32]) {
    if (!state || !msg || !static_private) return -1;
    memset(state, 0, sizeof(*state));
    crypto_x25519_public_key(state->local_static_public, static_private);
    // Keep the static private key: create_response needs it for the cross DH
    // DH(s_r, e_i), which equals the initiator's DH(e_i, s_r).
    memcpy(state->local_static_private, static_private, 32);
    warp_handshake_start(state, state->local_static_public);

    const uint8_t *p = (const uint8_t *)msg;
    if (p[0] != WARP_MSG_HANDSHAKE_INITIATION) return -1;

    memcpy(state->remote_ephemeral_public, msg->ephemeral, 32);
    warp_kdf1(state->chaining_key, state->hash, state->remote_ephemeral_public);

    uint8_t dh[32];
    crypto_x25519(dh, static_private, state->remote_ephemeral_public); // DH(s, e_i)
    warp_kdf1(state->chaining_key, state->hash, dh);

    if (warp_decrypt(state->remote_static_public, msg->encrypted_static, 32 + WARP_MACLEN,
                     state->hash, state->chaining_key, ZERO_NONCE) != 0) {
        crypto_wipe(dh, sizeof(dh));
        return -1;
    }
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_static, 32 + WARP_MACLEN);

    uint8_t ts[WARP_TIMESTAMPLEN];
    if (warp_decrypt(ts, msg->encrypted_timestamp, WARP_TIMESTAMPLEN + WARP_MACLEN,
                     state->hash, state->chaining_key, ZERO_NONCE) != 0) {
        crypto_wipe(dh, sizeof(dh));
        return -1;
    }
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_timestamp,
               WARP_TIMESTAMPLEN + WARP_MACLEN);

    // mac1 is keyed to the RESPONDER's static key, not the initiator's. By
    // this point remote_static_public holds the initiator's key (just
    // decrypted), so verify against local_static_public -- the key both sides
    // agreed on before the handshake began.
    {
    if (warp_check_mac1(msg->mac1, p, offsetof(warp_msg_initiation, mac1),
                        state->hash, state->local_static_public) != 0) {
        crypto_wipe(dh, sizeof(dh));
        return -1;
    }
    }
    crypto_wipe(dh, sizeof(dh));
    return 0;
}

int warp_create_response(warp_msg_response *msg,
                         warp_handshake *state,
                         const uint8_t receiver_index[4],
                         const uint8_t sender_index[4],
                         uint8_t send_key[32], uint8_t recv_key[32]) {
    if (!msg || !state || !send_key || !recv_key) return -1;
    memset(msg, 0, sizeof(*msg));

    // e
    if (warp_random(state->ephemeral_private, 32) != 0) return -1;
    warp_clamp(state->ephemeral_private);
    crypto_x25519_public_key(state->ephemeral_public, state->ephemeral_private);

    uint8_t *p = (uint8_t *)msg;
    msg->type = WARP_MSG_HANDSHAKE_RESPONSE;
    memset(msg->reserved, 0, 3);
    memcpy(msg->receiver, receiver_index, 4);
    memcpy(msg->sender, sender_index, 4);
    memcpy(msg->ephemeral, state->ephemeral_public, 32);
    warp_kdf1(state->chaining_key, state->hash, state->ephemeral_public);

    // ee : DH(e_r, e_i)
    uint8_t dh[32];
    crypto_x25519(dh, state->ephemeral_private, state->remote_ephemeral_public);
    warp_kdf1(state->chaining_key, state->hash, dh);

    // AEAD(empty)
    warp_encrypt(msg->encrypted_nothing, state->hash, NULL, 0,
                 state->chaining_key, ZERO_NONCE);
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_nothing, WARP_MACLEN);

    // se : the initiator learns s_r here, so the responder must encrypt its
    // static key BEFORE mixing DH(e_r, s_i) -- the peer performs that DH only
    // after decrypting, using the key it just recovered. Mixing it first (as
    // an earlier revision did) desynchronises the two chaining keys.
    uint8_t nonce1[12] = {0}; nonce1[0] = 1;
    warp_encrypt(msg->encrypted_static, state->hash, state->local_static_public, 32,
                 state->chaining_key, nonce1);

    // Cross DH. The initiator computes DH(e_i, s_r) after decrypting our
    // static key; that is the same value as DH(s_r, e_i) -- NOT DH(e_r, s_i),
    // which is a different shared secret and would desynchronise both sides.
    crypto_x25519(dh, state->local_static_private, state->remote_ephemeral_public);
    warp_kdf1(state->chaining_key, state->hash, dh);
    crypto_wipe(dh, sizeof(dh));

    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_static, 32 + WARP_MACLEN);

    // timestamp with nonce 2
    uint8_t ts[WARP_TIMESTAMPLEN];
    int64_t secs; uint32_t nanos;
    warp_wallclock(&secs, &nanos);
    warp_tai64n(ts, secs, nanos);
    uint8_t nonce2[12] = {0}; nonce2[0] = 2;
    warp_encrypt(msg->encrypted_timestamp, state->hash, ts, sizeof(ts),
                 state->chaining_key, nonce2);
    warp_kdf1n(state->chaining_key, state->hash, msg->encrypted_timestamp,
               WARP_TIMESTAMPLEN + WARP_MACLEN);

    uint8_t key[32], t[32], full[32];
    warp_mac1_key(key, state->local_static_public);
    warp_mac(t, key, p, offsetof(warp_msg_response, mac1));
    warp_mac(full, t, state->hash, 32);
    memcpy(msg->mac1, full, WARP_MACLEN);
    warp_compute_mac2(msg->mac2, p, offsetof(warp_msg_response, mac2),
                      state->hash, state->local_static_public, ZERO_COOKIE);

    // Split the chaining key into two directional traffic keys:
    //   init_send = KDF2 output -> the INITIATOR's send key
    //   new chaining key        -> the RESPONDER's send key
    // We are the responder, so we use them the opposite way round from the
    // initiator: our send key is what the initiator receives, and vice versa.
    uint8_t init_send[32];
    memcpy(init_send, state->chaining_key, 32);
    warp_kdf2(state->chaining_key, state->hash, init_send);

    memcpy(send_key, state->chaining_key, 32);
    memcpy(recv_key, init_send, 32);
    return 0;
}

// ---------------------------------------------------------------- transport --

// 12-byte nonce = 4 zero bytes || 64-bit counter, little-endian.
static void warp_counter_nonce(uint8_t nonce[12], uint64_t counter) {
    memset(nonce, 0, 12);
    for (int i = 0; i < 8; i++) nonce[4 + i] = (uint8_t)(counter >> (8 * i));
}

size_t warp_build_transport(uint8_t *out, size_t max_out,
                            const uint8_t receiver_index[4],
                            uint64_t counter,
                            const uint8_t key[32],
                            const uint8_t *plaintext, size_t plainlen) {
    if (!out || !key || !plaintext) return 0;
    const size_t overhead = 16 + WARP_MACLEN; // type+reserved+receiver+counter + tag
    if (plainlen + overhead > max_out) return 0;
    if (plainlen + overhead > 1280) return 0;   // keep within a safe MTU

    out[0] = WARP_MSG_TRANSPORT_DATA;
    out[1] = out[2] = out[3] = 0;
    memcpy(out + 4, receiver_index, 4);
    for (int i = 0; i < 8; i++) out[8 + i] = (uint8_t)(counter >> (8 * i));

    uint8_t nonce[12];
    warp_counter_nonce(nonce, counter);
    // No additional data; the header (through the counter) is the AAD is not
    // used here -- WireGuard encrypts the payload with an empty AAD.
    uint8_t mac[WARP_MACLEN];
    warp_aead_seal(out + 16, mac, nonce, key, NULL, 0, plaintext, plainlen);
    memcpy(out + 16 + plainlen, mac, WARP_MACLEN);
    return 16 + plainlen + WARP_MACLEN;
}

int warp_consume_transport(const uint8_t *in, size_t inlen,
                           uint8_t *plaintext, size_t max_plain,
                           const uint8_t key[32]) {
    if (!in || !plaintext || !key) return -1;
    if (inlen < 16 + WARP_MACLEN) return -1;
    if (in[0] != WARP_MSG_TRANSPORT_DATA) return -1;

    size_t body = inlen - 16;
    if (body - WARP_MACLEN > max_plain) return -1;
    size_t plainlen = body - WARP_MACLEN;

    uint64_t counter = 0;
    for (int i = 0; i < 8; i++) counter |= (uint64_t)in[8 + i] << (8 * i);

    uint8_t nonce[12];
    warp_counter_nonce(nonce, counter);

    uint8_t mac[WARP_MACLEN];
    memcpy(mac, in + 16 + plainlen, WARP_MACLEN);
    // warp_aead_open takes the ciphertext WITHOUT the tag (it takes the tag
    // separately), so pass plainlen here -- not the full body length. It
    // returns 0 on success, so report the plaintext length on success.
    if (warp_aead_open(plaintext, mac, nonce, key, NULL, 0, in + 16, plainlen) != 0) {
        return -1;
    }
    return (int)plainlen;
}