#import <Foundation/Foundation.h>

// On-device DNS-over-HTTPS resolution.
//
// Purpose: when a network blocks YouTube by poisoning DNS -- resolving the
// hostnames to a blackhole or a block page rather than dropping the connection
// -- the app can resolve the real address itself over an encrypted channel and
// connect straight to it. Everything here runs on the phone: no keys, no
// account, no third-party service, no server of ours.
//
// Scope, stated plainly: this fixes DNS-level blocking only. If a network blocks
// by inspecting the TLS SNI or by IP address, resolving correctly does not help
// and no amount of DoH will change that. This is a real and common failure mode,
// not a universal one.
//
// Builds against the iOS 9.3 SDK (armv7 / iOS 6-10) so it uses only API
// available there.

@interface LTDohResolver : NSObject

// User defaults key for the master on/off switch.
+ (NSString *)enabledDefaultsKey;

+ (BOOL)isEnabled;

// Resolve host to one IPv4 dotted-quad. Returns nil on any failure so the
// caller can fall back to the system resolver. Synchronous and safe to call
// from a background queue; never call it from the main thread.
+ (NSString *)resolveIPv4:(NSString *)host;

// Resolve host and return every address we found, in preference order. Same
// failure contract as resolveIPv4:.
+ (NSArray *)resolve:(NSString *)host;

// Compare the system resolver's answer against DoH for host. Returns a short
// human-readable verdict used by the diagnostics screen, e.g.
// "system=203.0.113.9 doh=142.250.x.x MISMATCH". Diagnostic only.
+ (NSString *)diagnose:(NSString *)host;

@end