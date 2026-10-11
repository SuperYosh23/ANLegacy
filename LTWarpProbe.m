#import "LTWarpProbe.h"
#import "LTWarpRegister.h"
#import "LTLog.h"
#import "warp/warp_tunnel.h"
#import "warp/warp_crypto.h"

// Probe endpoints. Cloudflare's WARP anycast range, from the registration
// response; engage.cloudflareclient.com is the hostname Cloudflare's own
// clients use for the MASQUE/HTTP3 path.
static NSString *const kWarpPeerHost = @"162.159.192.1";
static NSString *const kEngageHost = @"engage.cloudflareclient.com";

// Probe 1: raw UDP DNS. If this times out, no UDP leaves the device at all and
// both WireGuard and MASQUE (which needs QUIC, i.e. UDP) are dead options.
static NSString *probe1_udpDNS(void) {
    int rcode = -1;
    int rc = warp_udp_dns_probe("1.1.1.1", 53, "youtube.com", 4000, &rcode);
    if (rc == 1) {
        return [NSString stringWithFormat:
                @"1. UDP DNS (1.1.1.1:53): REPLY received (rcode %d)\n"
                @"    -> UDP egress works from this device.", rcode];
    }
    if (rc == 0) {
        return @"1. UDP DNS (1.1.1.1:53): no reply after 4s\n"
                @"    -> UDP appears BLOCKED. WireGuard and MASQUE both need UDP,\n"
                @"       so neither would work on this network.";
    }
    return @"1. UDP DNS (1.1.1.1:53): socket error\n"
        @"    -> could not even attempt the probe.";
}

// Probe 2: a real WireGuard handshake, using the identity we registered.
// An unregistered key is silently dropped by the server, so we must use the
// stored config; if there is none we say so rather than sending a doomed probe.
static NSString *probe2_handshake(void) {
    LTWarpConfig *cfg = [LTWarpRegister storedConfig];
    if (!cfg) {
        return @"2. WireGuard handshake: no stored config\n"
            @"    -> run \"Test WARP Registration\" first.";
    }

    uint8_t priv[32], peer[32];
    size_t n1 = 0, n2 = 0;
    const char *sk = [cfg.privateKeyB64 UTF8String];
    const char *pk = [cfg.peerPublicKeyB64 UTF8String];
    if (!sk || warp_base64_decode(sk, strlen(sk), priv, sizeof(priv), &n1) != 0 || n1 != 32) {
        return @"2. WireGuard handshake: stored private key is unreadable";
    }
    if (!pk || warp_base64_decode(pk, strlen(pk), peer, sizeof(peer), &n2) != 0 || n2 != 32) {
        return @"2. WireGuard handshake: stored peer key is unreadable";
    }

    warp_handshake_result r;
    int h = warp_handshake_attempt([cfg.endpointV4 UTF8String],
                                   (uint16_t)cfg.port, priv, peer, 6000, &r);

    if (h == 0) {
        return [NSString stringWithFormat:
                @"2. WireGuard handshake (%@:%ld): SUCCESS\n"
                @"    -> UDP works AND Cloudflare accepted our handshake.\n"
                @"       The tunnel implementation is ready to carry traffic.",
                cfg.endpointV4, (long)cfg.port];
    }

    if (!r.got_reply) {
        return [NSString stringWithFormat:
                @"2. WireGuard handshake (%@:%ld): no reply after 6s\n"
                @"    -> UDP left the device but Cloudflare's WARP port is silent.\n"
                @"       Either the port is filtered, or our initiation is malformed.",
                cfg.endpointV4, (long)cfg.port];
    }

    return [NSString stringWithFormat:
            @"2. WireGuard handshake (%@:%ld): replied, type %d, not a valid response\n"
            @"    -> UDP works and the server answered; our handshake did not\n"
            @"       complete. This is an implementation bug, not a network block.",
            cfg.endpointV4, (long)cfg.port, r.msg_type];
}

// Probe 3: control. Plain HTTPS to Cloudflare. If this works, TCP egress is
// fine and only UDP is restricted; that is the signal MASQUE-style transports
// exist to solve.
static NSString *probe3_tcpControl(void) {
    NSString *urlString = [NSString stringWithFormat:@"https://%@/", kEngageHost];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return @"3. TCP control: bad URL";

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:8.0];
    NSURLResponse *resp = nil;
    NSError *err = nil;
    [NSURLConnection sendSynchronousRequest:req returningResponse:&resp error:&err];
    NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
                   ? [(NSHTTPURLResponse *)resp statusCode] : 0;
    if (err) {
        return [NSString stringWithFormat:
                @"3. TCP control (%@): FAILED (%@)\n"
                @"    -> even ordinary HTTPS to Cloudflare is unavailable.",
                kEngageHost, [err localizedDescription]];
    }
    // Any HTTP status proves TCP+TLS reached Cloudflare; 403 is their normal
    // answer for this host and is fine.
    return [NSString stringWithFormat:
            @"3. TCP control (%@): HTTP %ld\n"
            @"    -> TCP/TLS to Cloudflare works (403 is their normal reply here).",
            kEngageHost, (long)code];
}

@implementation LTWarpProbe

+ (void)runAllWithCompletion:(void (^)(NSString *report))completion {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSMutableString *report = [NSMutableString string];
        [report appendFormat:@"endpoint %@  (peer %@)\n\n",
            kWarpPeerHost, kEngageHost];

        // Probe 1 first: if no UDP leaves the device, probes 2's result is
        // uninformative, so report that context in the summary.
        NSString *p1 = probe1_udpDNS();
        NSString *p2 = probe2_handshake();
        NSString *p3 = probe3_tcpControl();

        [report appendFormat:@"%@\n\n%@\n\n%@\n\n", p1, p2, p3];

        // A plain-language summary, because the raw probe output is easy to
        // misread and the user is reporting this back over a screen.
        int udpWorks = [p1 rangeOfString:@"REPLY received"].location != NSNotFound;
        int wgWorks = [p2 rangeOfString:@"SUCCESS"].location != NSNotFound;
        int tcpWorks = [p3 rangeOfString:@"HTTP "].location != NSNotFound;

        if (wgWorks) {
            [report appendString:
             @"VERDICT: WireGuard/UDP works here. The tunnel can carry traffic."];
        } else if (!udpWorks) {
            [report appendString:
             @"VERDICT: UDP is blocked on this network. Neither WireGuard nor\n"
             @"MASQUE can work (both require UDP). A different approach is needed."];
        } else if (tcpWorks) {
            [report appendString:
             @"VERDICT: UDP works but WARP's port is filtered. TCP/HTTPS is fine.\n"
             @"This is exactly the case HTTP/3-based transports target."];
        } else {
            [report appendString:
             @"VERDICT: Mixed results -- see the individual probes above."];
        }

        LTLog(@"WARP PROBE REPORT\n%@", report);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(report);
        });
    });
}

@end
