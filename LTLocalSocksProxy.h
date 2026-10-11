#import <Foundation/Foundation.h>

// A loopback SOCKS5 server that resolves targets over DoH (LTDohResolver) and
// then blind-pipes TCP to the resolved address.
//
// Why this shape: it is a raw TCP relay, not an HTTP proxy and not a MITM. The
// client -- NSURLSession, NSURLConnection, or AVPlayer -- still performs the
// TLS handshake itself, with the real hostname, so certificates validate
// exactly as they would on a clean network. The relay only decides which IP the
// bytes are sent to. There is no certificate pinning, no interception, and
// nothing to trust beyond the resolver.
//
// Bound to 127.0.0.1 on an ephemeral port. Nothing outside the device can reach
// it. Fully on-device: no backend, no third-party service, no keys.
//
// Builds against the iOS 9.3 SDK, so only iOS 6-era APIs are used.

@interface LTLocalSocksProxy : NSObject

// User defaults key for the on/off switch.
+ (NSString *)enabledDefaultsKey;

// Start the relay if enabled and not already running. Safe to call repeatedly.
+ (void)startIfEnabled;

// Start/stop explicitly (used by the settings toggle and by diagnostics).
+ (BOOL)start;
+ (void)stop;

+ (BOOL)isRunning;
+ (unsigned short)port; // 0 when not running

// Ask CFNetwork to route HTTP/HTTPS traffic through the loopback relay by
// installing a scoped proxy dictionary for the current autorelease pool. Call
// inside an @autoreleasepool around a synchronous request, or just leave the
// relay off when disabled (this is then a no-op).
+ (void)beginScopedProxy;
+ (void)endScopedProxy;

// Reachability probe: sends a real (non-functional) WireGuard handshake
// initiation to Cloudflare's WARP endpoints over UDP and reports whether any
// reply comes back. Proves whether UDP egress works on the current network,
// which decides if an on-device WireGuard/WARP tunnel is viable at all.
// Synchronous and blocking (a few seconds) -- call from a background queue.
+ (NSString *)probeWarpReachability;

@end