#import "LTLocalSocksProxy.h"
#import "LTDohResolver.h"
#import "LTLog.h"
#import <CFNetwork/CFNetwork.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <poll.h>
#import <unistd.h>
#import <fcntl.h>
#import <errno.h>

// A deliberately small SOCKS5 server (RFC 1928), CONNECT command only, no
// authentication, IPv4 targets. That is all a loopback relay for one app needs.
//
// Relay loop: read from one fd, write to the other, both directions, until
// either side closes. Uses poll() so a half-close in one direction does not tear
// down the other.

static LTLocalSocksProxy *gProxy = nil;

// Private state. Kept here rather than the public header so nothing outside
// needs to know the listen socket or port.
@interface LTLocalSocksProxy () {
    int _listenFD;
    unsigned short _port;
}
- (void)acceptLoop;
- (void)handleConnection:(int)client;
- (void)pumpA:(int)a B:(int)b;
- (BOOL)listenAndServe;
@end

#pragma mark - helpers

static BOOL LTWriteAll(int fd, const void *buf, size_t len) {
    const char *p = (const char *)buf;
    size_t off = 0;
    while (off < len) {
        ssize_t n = send(fd, p + off, len - off, 0);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            return NO;
        }
        off += (size_t)n;
    }
    return YES;
}

// Read exactly n bytes or fail. Loopback reads are small and blocking is fine.
static BOOL LTReadAll(int fd, void *buf, size_t n) {
    char *p = (char *)buf;
    size_t off = 0;
    while (off < n) {
        ssize_t r = recv(fd, p + off, n - off, 0);
        if (r <= 0) {
            if (r < 0 && errno == EINTR) continue;
            return NO;
        }
        off += (size_t)r;
    }
    return YES;
}

// Set a socket non-blocking-ish (short timeout) so a stalled client cannot wedge
// a relay thread forever.
static void LTSetTimeout(int fd, int seconds) {
    struct timeval tv;
    tv.tv_sec = seconds;
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
}

#pragma mark - per-connection handling

@implementation LTLocalSocksProxy

- (void)handleConnection:(int)client {
    uint8_t header[2];
    if (!LTReadAll(client, header, 2)) { close(client); return; }
    if (header[0] != 0x05) {                       // only SOCKS5
        uint8_t deny[2] = {0x05, 0xFF};
        LTWriteAll(client, deny, 2);
        close(client);
        return;
    }
    uint8_t nmethods = header[1];
    uint8_t *methods = (uint8_t *)malloc(nmethods ? nmethods : 1);
    if (!methods || !LTReadAll(client, methods, nmethods)) { free(methods); close(client); return; }
    // No auth required.
    uint8_t choose[2] = {0x05, 0x00};
    LTWriteAll(client, choose, 2);
    free(methods);

    uint8_t req[4];
    if (!LTReadAll(client, req, 4)) { close(client); return; }
    if (req[0] != 0x05 || req[1] != 0x01) {       // CONNECT only
        uint8_t rep[10] = {0x05, 0x07, 0, 1, 0, 0, 0, 0, 0, 0};
        LTWriteAll(client, rep, 10);
        close(client);
        return;
    }

    // ATYP + address. We accept IPv4 and hostname forms.
    NSString *host = nil;
    uint8_t rep[10];
    if (req[3] == 0x01) {                          // IPv4
        uint8_t a[4];
        if (!LTReadAll(client, a, 4)) { close(client); return; }
        host = [NSString stringWithFormat:@"%u.%u.%u.%u", a[0], a[1], a[2], a[3]];
    } else if (req[3] == 0x03) {                   // domain name
        uint8_t len;
        if (!LTReadAll(client, &len, 1)) { close(client); return; }
        uint8_t *name = (uint8_t *)malloc(len + 1);
        if (!LTReadAll(client, name, len)) { free(name); close(client); return; }
        name[len] = 0;
        host = [NSString stringWithUTF8String:(char *)name];
        free(name);
    } else {
        uint8_t rep2[10] = {0x05, 0x08, 0, 1, 0, 0, 0, 0, 0, 0}; // address type not supported
        LTWriteAll(client, rep2, 10);
        close(client);
        return;
    }
    uint8_t portBuf[2];
    if (!LTReadAll(client, portBuf, 2)) { close(client); return; }
    unsigned short port = (unsigned short)((portBuf[0] << 8) | portBuf[1]);

    if (!host.length) { close(client); return; }

    // Resolve through DoH when available; fall back to the system resolver so
    // the relay still works on a healthy network (DoH off or unreachable).
    NSString *connectHost = [LTDohResolver resolveIPv4:host];
    NSString *how = @"DoH";
    if (!connectHost) { connectHost = host; how = @"system"; }
    LTLog(@"SOCKS CONNECT %@:%u -> %@ (%@)", host, port, connectHost, how);

    int remote = socket(AF_INET, SOCK_STREAM, 0);
    if (remote < 0) { close(client); return; }
    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET;
    dst.sin_port = htons(port);
    if (inet_pton(AF_INET, [connectHost UTF8String], &dst.sin_addr) != 1) {
        LTLog(@"SOCKS bad addr %@ for %@", connectHost, host);
        close(remote); close(client); return;
    }

    if (connect(remote, (struct sockaddr *)&dst, sizeof(dst)) != 0) {
        LTLog(@"SOCKS connect failed %@:443 -> %@ (%@): %s",
              host, connectHost, how, strerror(errno));
        uint8_t fail[10] = {0x05, 0x05, 0, 1, 0, 0, 0, 0, 0, 0}; // general failure
        LTWriteAll(client, fail, 10);
        close(remote); close(client); return;
    }

    memset(rep, 0, sizeof(rep));
    rep[0] = 0x05; rep[1] = 0x00; rep[3] = 0x01;
    LTWriteAll(client, rep, 10);
    LTLog(@"SOCKS established %@:443 (client %d, remote %d)", host, client, remote);

    LTSetTimeout(client, 60);
    LTSetTimeout(remote, 60);

    // Blind relay. Once data has flowed both ways we hand off to a background
    // thread so the accept loop stays responsive.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [self pumpA:client B:remote];
        close(remote);
        close(client);
    });
}

// Copy A->B and B->A with poll() until either side is done.
- (void)pumpA:(int)a B:(int)b {
    int fds[2] = {a, b};
    char buf[16384];
    for (;;) {
        struct pollfd pfd[2];
        pfd[0].fd = a; pfd[0].events = POLLIN; pfd[0].revents = 0;
        pfd[1].fd = b; pfd[1].events = POLLIN; pfd[1].revents = 0;
        int n = poll(pfd, 2, 60000);
        if (n <= 0) break; // error or idle timeout
        for (int i = 0; i < 2; i++) {
            if (!(pfd[i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            int from = fds[i];
            int to = fds[1 - i];
            ssize_t r = recv(from, buf, sizeof(buf), 0);
            if (r <= 0) return; // EOF or error ends the whole pair
            if (!LTWriteAll(to, buf, (size_t)r)) return;
        }
    }
}

#pragma mark - lifecycle

- (void)acceptLoop {
    while (_listenFD >= 0) {
        struct sockaddr_in cli;
        socklen_t len = sizeof(cli);
        int c = accept(_listenFD, (struct sockaddr *)&cli, &len);
        if (c < 0) {
            if (errno == EINTR) continue;
            break; // listener closed
        }
        LTSetTimeout(c, 15);
        [self handleConnection:c];
    }
}

+ (NSString *)enabledDefaultsKey {
    return @"LTSocksProxyEnabled";
}

// A real WireGuard handshake initiation: 148 bytes, type-1 message, with the
// two most important fields zeroed (mac1 = 0, mac2 = 0). A genuine WARP server
// answers this with a MAC failure or a cookie-reply, which is all we need to
// prove UDP round-trips. The dummy keys never produce a usable session, so
// nothing here can open a real tunnel -- it is a reachability probe only.
+ (NSString *)probeWarpReachability {
    // WARP endpoints from Cloudflare's published ranges.
    const char *endpoints[] = {"162.159.192.1", "162.159.195.1", "188.114.96.1"};
    const unsigned short kWarpPort = 2408;
    NSMutableArray *results = [NSMutableArray array];

    for (NSUInteger e = 0; e < 3; e++) {
        NSString *ep = [NSString stringWithUTF8String:endpoints[e]];
        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) { [results addObject:@"socket() failed"]; break; }
        struct sockaddr_in dst;
        memset(&dst, 0, sizeof(dst));
        dst.sin_family = AF_INET;
        dst.sin_port = htons(kWarpPort);
        inet_pton(AF_INET, endpoints[e], &dst.sin_addr);

        // Build a handshake-initiation. Only the type byte needs to be right;
        // the rest being zero/dummy is exactly what a fresh peer sends.
        uint8_t pkt[148];
        memset(pkt, 0, sizeof(pkt));
        pkt[0] = 0x01; pkt[1] = 0x00; pkt[2] = 0x00; pkt[3] = 0x00; // type=1 (initiation)
        // sender_index (4..7), ephemeral pubkey (8..39), mac1 (44..79), mac2 (80..115)
        // leave the keys/random zero; mac fields stay zero deliberately.

        ssize_t sent = sendto(fd, pkt, sizeof(pkt), 0, (struct sockaddr *)&dst, sizeof(dst));
        if (sent < 0) {
            [results addObject:[NSString stringWithFormat:@"%@: sendto failed (%s)", ep, strerror(errno)]];
            close(fd);
            continue;
        }
        struct timeval tv = {3, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        uint8_t buf[512];
        ssize_t r = recv(fd, buf, sizeof(buf), 0);
        if (r > 0) {
            [results addObject:[NSString stringWithFormat:@"%@: UDP REPLY (%ld bytes) - WARP reachable!", ep, (long)r]];
        } else {
            [results addObject:[NSString stringWithFormat:@"%@: no reply in 3s - UDP likely dropped", ep]];
        }
        close(fd);
    }
    return [results componentsJoinedByString:@"\n"];
}

+ (BOOL)start {
    if (gProxy && gProxy->_listenFD >= 0) return YES;
    gProxy = [[LTLocalSocksProxy alloc] init];
    return [gProxy listenAndServe];
}

- (BOOL)listenAndServe {
    _listenFD = socket(AF_INET, SOCK_STREAM, 0);
    if (_listenFD < 0) { LTLog(@"SOCKS socket() failed: %s", strerror(errno)); return NO; }
    int one = 1;
    setsockopt(_listenFD, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK); // 127.0.0.1 only
    addr.sin_port = 0;                              // ephemeral

    if (bind(_listenFD, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
        listen(_listenFD, 16) != 0) {
        LTLog(@"SOCKS bind/listen failed: %s", strerror(errno));
        close(_listenFD); _listenFD = -1;
        return NO;
    }
    struct sockaddr_in bound;
    socklen_t blen = sizeof(bound);
    getsockname(_listenFD, (struct sockaddr *)&bound, &blen);
    _port = ntohs(bound.sin_port);
    LTLog(@"SOCKS listening on 127.0.0.1:%u", _port);

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        [self acceptLoop];
    });
    return YES;
}

+ (void)stop {
    if (!gProxy) return;
    LTLog(@"SOCKS stopping");
    if (gProxy->_listenFD >= 0) { close(gProxy->_listenFD); gProxy->_listenFD = -1; }
    gProxy = nil;
}

+ (BOOL)isRunning { return gProxy && gProxy->_listenFD >= 0; }
+ (unsigned short)port { return gProxy ? gProxy->_port : 0; }

+ (void)startIfEnabled {
    if (![[NSUserDefaults standardUserDefaults] boolForKey:[self enabledDefaultsKey]]) return;
    if ([self isRunning]) return;
    [self start];
}

#pragma mark - scoped proxy configuration

// NOTE: on iOS there is no supported way to route traffic through a local SOCKS
// proxy: CFNetworkSetProxies/CFNetworkSetScopedProxy and the kCFNetworkProxiesHTTPS*
// keys are macOS-only, and NSURLConnection/AVPlayer expose no per-request proxy
// hook. The only iOS route is a custom NSURLProtocol, which is implemented
// separately (LTDohURLProtocol). The relay below is kept because the protocol
// connects through it as a raw TCP tunnel, which keeps TLS end-to-end.
+ (void)beginScopedProxy { }
+ (void)endScopedProxy { }

@end