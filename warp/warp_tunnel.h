#ifndef WARP_TUNNEL_H
#define WARP_TUNNEL_H

#include <stdint.h>
#include <stddef.h>
#include "warp_handshake.h"

// Minimal UDP transport for WireGuard.
//
// This layer does exactly two things: send a datagram to a peer and receive one
// with a timeout. It deliberately does NOT own routing, a TUN device, or the
// application's traffic -- those belong to the caller. Keeping it small means
// the piece that is hardest to get right (UDP I/O on an old OS) is easy to
// test in isolation.
//
// BSD sockets, not Network.framework: the app targets iOS 6 and CFSocket has
// no usable iOS 6 interface here.

typedef enum {
    WARP_PROBE_OK = 0,          // got a reply
    WARP_PROBE_TIMEOUT,         // sent fine, nothing came back
    WARP_PROBE_ERR_SOCKET,      // could not create/configure the socket
    WARP_PROBE_ERR_SEND,        // sendto() failed
    WARP_PROBE_ERR_RECV,        // recvfrom() failed
    WARP_PROBE_ERR_RESOLVE,     // endpoint host did not resolve
    WARP_PROBE_ERR_ARGS,
} warp_probe_status;

// Outcome of a live handshake attempt against a real peer.
typedef struct {
    warp_probe_status status;
    int  got_reply;             // any UDP reply at all, from any source
    int  msg_type;              // first byte of the reply, 0 if none
    int  peer_index_valid;      // handshake response parsed and authenticated
    int  mac1_ok;
    int  authenticated;         // transport keys derived successfully
} warp_handshake_result;

// Attempt a real Noise IK handshake with `host`:"port".
//
// Returns 0 and fills `res` when a complete, authenticated handshake succeeded.
// A WARP_PROBE_TIMEOUT with res->got_reply set means the peer answered but we
// could not complete the handshake -- a very different diagnosis from silence,
// and the caller should show that distinction on screen.
int warp_handshake_attempt(const char *host, uint16_t port,
                           const uint8_t private_key[32],
                           const uint8_t peer_public_key[32],
                           uint32_t timeout_ms,
                           warp_handshake_result *res);

// Send `len` bytes to host:port. Returns bytes sent, or -1 on error.
int warp_udp_send(const char *host, uint16_t port,
                  const uint8_t *buf, size_t len, int timeout_ms);

// Receive up to `maxlen` bytes. Returns length, 0 on timeout, -1 on error.
// Fills *from_host/*from_port when non-NULL.
int warp_udp_recv(uint8_t *buf, size_t maxlen, int timeout_ms,
                  char *from_host, size_t from_host_len, uint16_t *from_port);

// Ask a DNS server over plain UDP whether it answers at all.
//
// This deliberately uses raw UDP to a fixed resolver instead of the system
// resolver, because the question we need answered is "does UDP egress work on
// this network", and the system resolver would hide that behind TCP fallback
// and cached answers.
//
// Returns 1 if a well-formed DNS reply arrived, 0 on timeout, -1 on error.
// *rcode_out receives the DNS response code when a reply is parsed.
int warp_udp_dns_probe(const char *dns_ip, uint16_t dns_port,
                       const char *qname, int timeout_ms, int *rcode_out);

const char *warp_probe_status_text(warp_probe_status s);

#endif
