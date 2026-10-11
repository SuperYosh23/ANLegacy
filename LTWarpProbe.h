#import <Foundation/Foundation.h>

// On-device reachability probes for the WARP tunnel.
//
// Why these exist: everything we could measure from the Linux host was measured
// on the wrong network. The phone is the thing that actually has to work, and
// on a blocking network SSH is unavailable, so results have to appear on screen
// and be read back by a human.
//
// The three probes answer three different questions, and the distinction
// between them is the whole point:
//
//   1. UDP DNS to a resolver  -> does ANY UDP leave the device?
//   2. WireGuard handshake   -> is Cloudflare's WARP UDP reachable and is our
//                               handshake implementation accepted?
//   3. TCP/TLS to Cloudflare -> is the ordinary HTTPS path alive? (Control)
//
// "No reply at all" and "replied but not a handshake" are very different
// diagnoses, so each probe reports them separately rather than collapsing to
// pass/fail.

@interface LTWarpProbe : NSObject

// Runs all three probes in the background and calls back on the main thread with
// a human-readable report. Never call from the main thread yourself; this is
// the entry point the settings screen uses.
+ (void)runAllWithCompletion:(void (^)(NSString *report))completion;

@end
