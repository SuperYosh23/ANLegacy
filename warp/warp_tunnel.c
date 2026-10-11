// UDP transport for WireGuard, plus the two reachability probes used to work
// out whether a network permits UDP at all.
//
// BSD sockets throughout. The app targets iOS 6, where the newer socket APIs
// are unavailable, and where plain sockets work fine from an app sandbox.

#include "warp_tunnel.h"
#include "warp_crypto.h"

#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>
#include <netdb.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <poll.h>

const char *warp_probe_status_text(warp_probe_status s) {
    switch (s) {
        case WARP_PROBE_OK:           return "ok";
        case WARP_PROBE_TIMEOUT:      return "timeout (no reply)";
        case WARP_PROBE_ERR_SOCKET:   return "socket error";
        case WARP_PROBE_ERR_SEND:     return "send failed";
        case WARP_PROBE_ERR_RECV:     return "receive failed";
        case WARP_PROBE_ERR_RESOLVE:  return "could not resolve endpoint";
        case WARP_PROBE_ERR_ARGS:     return "bad arguments";
    }
    return "unknown";
}

// Resolve host (numeric or DNS) and optionally connect a UDP socket to it.
static int open_udp_to(const char *host, uint16_t port,
                       struct sockaddr_in *peer_out, size_t peer_len) {
    struct addrinfo hints, *res = NULL;
    char portstr[16];
    snprintf(portstr, sizeof(portstr), "%u", (unsigned)port);
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET;          // WARP gives us a literal IPv4
    hints.ai_socktype = SOCK_DGRAM;

    int gai = getaddrinfo(host, portstr, &hints, &res);
    if (gai != 0 || !res) return -1;

    memcpy(peer_out, res->ai_addr, peer_len < res->ai_addrlen ? peer_len : res->ai_addrlen);
    freeaddrinfo(res);
    return 0;
}

// Put a socket in non-blocking mode so poll() can drive the timeout.
static int set_nonblocking(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0) return -1;
    return fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

int warp_udp_send(const char *host, uint16_t port,
                  const uint8_t *buf, size_t len, int timeout_ms) {
    (void)timeout_ms;
    if (!host || !buf) return -1;

    struct sockaddr_in peer;
    socklen_t plen = sizeof(peer);
    if (open_udp_to(host, port, &peer, sizeof(peer)) != 0) return -1;

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return -1;

    ssize_t n = sendto(fd, buf, len, 0, (struct sockaddr *)&peer, plen);
    close(fd);
    return (n < 0) ? -1 : (int)n;
}

int warp_udp_recv(uint8_t *buf, size_t maxlen, int timeout_ms,
                  char *from_host, size_t from_host_len, uint16_t *from_port) {
    if (!buf || maxlen == 0) return -1;

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return -1;
    if (set_nonblocking(fd) != 0) { close(fd); return -1; }

    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN;
    pfd.revents = 0;

    int pr = poll(&pfd, 1, timeout_ms);
    if (pr <= 0) { close(fd); return (pr == 0) ? 0 : -1; }

    struct sockaddr_in from;
    socklen_t flen = sizeof(from);
    ssize_t n = recvfrom(fd, buf, maxlen, 0, (struct sockaddr *)&from, &flen);
    close(fd);
    if (n < 0) return -1;

    if (from_host && from_host_len) {
        inet_ntop(AF_INET, &from.sin_addr, from_host, (socklen_t)from_host_len);
    }
    if (from_port) *from_port = ntohs(from.sin_port);
    return (int)n;
}

// ------------------------------------------------------- live handshake ----

int warp_handshake_attempt(const char *host, uint16_t port,
                           const uint8_t private_key[32],
                           const uint8_t peer_public_key[32],
                           uint32_t timeout_ms,
                           warp_handshake_result *res) {
    if (!res) return -1;
    memset(res, 0, sizeof(*res));
    res->status = WARP_PROBE_ERR_ARGS;
    if (!host || !private_key || !peer_public_key) return -1;

    struct sockaddr_in peer;
    socklen_t plen = sizeof(peer);
    if (open_udp_to(host, port, &peer, sizeof(peer)) != 0) {
        res->status = WARP_PROBE_ERR_RESOLVE;
        return -1;
    }

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) { res->status = WARP_PROBE_ERR_SOCKET; return -1; }
    if (set_nonblocking(fd) != 0) { close(fd); res->status = WARP_PROBE_ERR_SOCKET; return -1; }

    // Our session index and the initiation message.
    uint8_t sender_index[4];
    if (warp_random(sender_index, 4) != 0) { close(fd); return -1; }

    warp_handshake state;
    warp_msg_initiation msg1;
    if (warp_create_initiation(&msg1, private_key, peer_public_key,
                               sender_index, &state) != 0) {
        close(fd);
        return -1;
    }

    ssize_t sent = sendto(fd, &msg1, sizeof(msg1), 0, (struct sockaddr *)&peer, plen);
    if (sent != (ssize_t)sizeof(msg1)) {
        close(fd);
        res->status = WARP_PROBE_ERR_SEND;
        return -1;
    }

    // Wait for the response. The server may also send a COOKIE_REPLY (type 3)
    // under load; that still proves UDP works, which is the main question here.
    uint8_t buf[1024];
    struct pollfd pfd = { fd, POLLIN, 0 };
    int pr = poll(&pfd, 1, (int)timeout_ms);
    if (pr == 0) {
        close(fd);
        res->status = WARP_PROBE_TIMEOUT;
        return -1;
    }
    if (pr < 0) {
        close(fd);
        res->status = WARP_PROBE_ERR_RECV;
        return -1;
    }

    struct sockaddr_in from;
    socklen_t flen = sizeof(from);
    ssize_t n = recvfrom(fd, buf, sizeof(buf), 0, (struct sockaddr *)&from, &flen);
    close(fd);
    if (n < 0) { res->status = WARP_PROBE_ERR_RECV; return -1; }

    res->got_reply = 1;
    res->msg_type = (n > 0) ? buf[0] : 0;

    if (n == (ssize_t)sizeof(warp_msg_response) && buf[0] == WARP_MSG_HANDSHAKE_RESPONSE) {
        warp_msg_response *r = (warp_msg_response *)buf;
        uint8_t send_key[32], recv_key[32];
        if (warp_consume_response(&state, r, r->sender, send_key, recv_key) == 0) {
            res->peer_index_valid = 1;
            res->authenticated = 1;
            res->status = WARP_PROBE_OK;
            return 0;
        }
        res->status = WARP_PROBE_TIMEOUT;
        return -1;
    }

    // A reply that is not a handshake response (cookie reply, garbage, or a
    // wrong-sized packet). UDP clearly works; the handshake did not complete.
    res->status = WARP_PROBE_TIMEOUT;
    return -1;
}

// ------------------------------------------------------ UDP DNS probe ----

// Build a minimal DNS A query for qname and send it to a resolver over UDP.
//
// The point is not to resolve anything correctly -- it is to learn whether a
// UDP datagram to port 53 produces a reply on this network. A network that
// blocks UDP typically shows total silence, which is exactly the signal we
// need to decide between a WireGuard/UDP tunnel and MASQUE.
int warp_udp_dns_probe(const char *dns_ip, uint16_t dns_port,
                       const char *qname, int timeout_ms, int *rcode_out) {
    if (rcode_out) *rcode_out = -1;
    if (!dns_ip || !qname) return -1;

    struct sockaddr_in peer;
    socklen_t plen = sizeof(peer);
    if (open_udp_to(dns_ip, dns_port, &peer, sizeof(peer)) != 0) return -1;

    uint8_t q[512];
    size_t qlen = 0;
    memset(q, 0, 12);
    // ID (arbitrary but fixed, so the reply can be matched), flags = standard
    // recursive query, QDCOUNT = 1.
    q[0] = 0x4C; q[1] = 0x4D;
    q[2] = 0x01; q[3] = 0x00;
    q[4] = 0x00; q[5] = 0x01;
    // Header is 12 bytes. QTYPE/QCLASS come AFTER the QNAME, so they are
    // appended once the label loop finishes -- writing them into the header
    // produces a silently truncated query that no resolver answers.
    qlen = 12;
    for (const char *p = qname; *p && qlen < sizeof(q) - 12; ) {
        // Scan for the label boundary by hand rather than calling strchr(): the
        // old iOS SDK's string.h defines strchr as a macro that expands to an
        // undefined symbol, which breaks the link.
        const char *dot = NULL;
        for (const char *s = p; *s; s++) {
            if (*s == '.') { dot = s; break; }
        }
        size_t label = dot ? (size_t)(dot - p) : strlen(p);
        if (label == 0 || label > 63) return -1;
        q[qlen++] = (uint8_t)label;
        for (size_t i = 0; i < label; i++) q[qlen++] = (uint8_t)p[i];
        if (!dot) break;
        p = dot + 1;
    }
    q[qlen++] = 0;                        // root label terminating the name
    q[qlen++] = 0x00; q[qlen++] = 0x01;   // QTYPE  = A
    q[qlen++] = 0x00; q[qlen++] = 0x01;   // QCLASS = IN

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return -1;
    if (set_nonblocking(fd) != 0) { close(fd); return -1; }

    if (sendto(fd, q, qlen, 0, (struct sockaddr *)&peer, plen) < 0) {
        close(fd);
        return -1;
    }

    uint8_t buf[1024];
    struct pollfd pfd = { fd, POLLIN, 0 };
    int pr = poll(&pfd, 1, timeout_ms);
    if (pr <= 0) { close(fd); return (pr == 0) ? 0 : -1; }

    struct sockaddr_in from;
    socklen_t flen = sizeof(from);
    ssize_t n = recvfrom(fd, buf, sizeof(buf), 0, (struct sockaddr *)&from, &flen);
    close(fd);
    if (n < 12) return 0;

    // Confirm the transaction ID matches, so we are not reading a stray packet.
    if (buf[0] != 0x4C || buf[1] != 0x4D) return 0;
    if (rcode_out) *rcode_out = buf[3] & 0x0F;
    return 1;
}
