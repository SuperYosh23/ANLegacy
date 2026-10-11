#ifndef WARP_HANDSHAKE_H
#define WARP_HANDSHAKE_H

#include <stdint.h>
#include <stddef.h>

// WireGuard (Noise_IKpsk2) handshake and transport.
//
// This is a clean-room implementation of the published WireGuard protocol,
// written against the public specification and interoperable with any
// conforming peer. It uses the primitives in warp_crypto (ChaCha20-Poly1305 in
// IETF mode, X25519 via Monocypher) and warp_blake2s (BLAKE2s, which WireGuard
// uses everywhere instead of SHA-256).
//
// Scope: enough to establish a session with a Cloudflare WARP endpoint and then
// send/receive encrypted transport data packets. It implements the parts of the
// protocol that are needed for that and nothing else -- no roaming, no
// persistent keepalive scheduling, no config-file parsing, no netlink. Rate
// limiting and cookie (mac2) handling are the responder's concern and are not
// needed to act as a client.

#define WARP_PUBKEYLEN     32
#define WARP_INDEXLEN       4
#define WARP_MACLEN        16   // truncated mac1/mac2 in the wire format
#define WARP_COOKIELEN     16
#define WARP_TIMESTAMPLEN  12   // TAI64N
#define WARP_MSG1LEN      148
#define WARP_MSG2LEN      168
#define WARP_HANDSHAKE_TIMEOUT 5   // seconds, RFC 8439-style RekeyAfter

// Message type bytes (first octet of the UDP payload).
#define WARP_MSG_HANDSHAKE_INITIATION 1
#define WARP_MSG_HANDSHAKE_RESPONSE   2
#define WARP_MSG_COOKIE_REPLY         3
#define WARP_MSG_TRANSPORT_DATA       4

typedef struct {
    uint8_t type;                             // WARP_MSG_HANDSHAKE_INITIATION
    uint8_t reserved[3];                      // must be zero
    uint8_t sender[WARP_INDEXLEN];
    uint8_t ephemeral[32];
    uint8_t encrypted_static[32 + WARP_MACLEN];
    uint8_t encrypted_timestamp[WARP_TIMESTAMPLEN + WARP_MACLEN];
    uint8_t mac1[WARP_MACLEN];
    uint8_t mac2[WARP_MACLEN];
} warp_msg_initiation;

typedef struct {
    uint8_t type;                             // WARP_MSG_HANDSHAKE_RESPONSE
    uint8_t reserved[3];                      // must be zero
    uint8_t sender[WARP_INDEXLEN];
    uint8_t receiver[WARP_INDEXLEN];
    uint8_t ephemeral[32];
    uint8_t encrypted_nothing[WARP_MACLEN];           // AEAD tag over empty
    uint8_t encrypted_static[32 + WARP_MACLEN];
    uint8_t encrypted_timestamp[WARP_TIMESTAMPLEN + WARP_MACLEN];
    uint8_t mac1[WARP_MACLEN];
    uint8_t mac2[WARP_MACLEN];
} warp_msg_response;

// Mutable handshake state (chaining key + running hash).
typedef struct {
    uint8_t chaining_key[32];
    uint8_t hash[32];
    uint8_t ephemeral_private[32];
    uint8_t ephemeral_public[32];
    uint8_t local_static_private[32];
    uint8_t local_static_public[32];
    uint8_t remote_static_public[32];
    uint8_t remote_ephemeral_public[32];
} warp_handshake;

// Fill `out` with a TAI64N timestamp for the current wall-clock time.
// Exposed for testing; the handshake uses it internally.
void warp_tai64n(uint8_t out[WARP_TIMESTAMPLEN], int64_t unix_seconds, uint32_t nanos);

// Initiator: build a handshake initiation. Returns 0 on success.
// `private_key` is our WireGuard private key (32 bytes), `remote_static` the
// peer's public key, `sender_index` our random 4-byte index.
int warp_create_initiation(warp_msg_initiation *msg,
                           const uint8_t private_key[32],
                           const uint8_t remote_static[32],
                           const uint8_t sender_index[4],
                           warp_handshake *state);

// Initiator: consume a handshake response and derive the transport keys.
// On success `send_key`/`recv_key` (32 bytes each) are the session traffic keys.
// Returns 0 on success, -1 on authentication failure (wrong peer / replay).
int warp_consume_response(warp_handshake *state,
                          const warp_msg_response *msg,
                          const uint8_t expected_sender[4],
                          uint8_t send_key[32], uint8_t recv_key[32]);

// Peer side (implemented so the handshake can be verified end-to-end without a
// network, and so the code is testable against itself). Not used by the client.
int warp_consume_initiation(warp_handshake *state,
                            const warp_msg_initiation *msg,
                            const uint8_t static_private[32]);
int warp_create_response(warp_msg_response *msg,
                         warp_handshake *state,
                         const uint8_t receiver_index[4],
                         const uint8_t sender_index[4],
                         uint8_t send_key[32], uint8_t recv_key[32]);

// Verify a mac1 over a received handshake message. Returns 0 if it matches.
int warp_check_mac1(const uint8_t mac1[WARP_MACLEN],
                    const uint8_t *msg, size_t len_without_mac,
                    const uint8_t hash[32],
                    const uint8_t remote_static[32]);

// Transport data packet (type 4). Returns the total length written to `out`
// (including the 16-byte header), or 0 if the plaintext does not fit.
// max_out bounds the whole packet; plainlen must be <= 1280 - overhead.
size_t warp_build_transport(uint8_t *out, size_t max_out,
                            const uint8_t receiver_index[4],
                            uint64_t counter,
                            const uint8_t key[32],
                            const uint8_t *plaintext, size_t plainlen);

// Parse and decrypt a transport data packet. Returns plaintext length, or -1 on
// authentication failure or malformed input.
int warp_consume_transport(const uint8_t *in, size_t inlen,
                           uint8_t *plaintext, size_t max_plain,
                           const uint8_t key[32]);

#endif