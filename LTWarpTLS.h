#import <Foundation/Foundation.h>

// A minimal HTTPS client for iOS 6 that validates the server chain against a
// pinned anchor set.
//
// Why this exists: iOS 6.1.6 shipped in 2012, and its trust store predates
// ISRG Root X1 (Let's Encrypt's current root). Cloudflare's certificate chain
// now terminates at ISRG Root X1, so every ordinary request to
// api.cloudflareclient.com fails with "certificate verification failed" (curl
// exit 60). DoH endpoints are worse: they require TLS 1.2, which iOS 6 cannot
// negotiate at all.
//
// What this does and does not do, precisely:
//
//   * It ADDS an anchor certificate, then runs the system's normal evaluation.
//     Validity dates, key usage, and the hostname check all still apply, and a
//     chain that does not terminate at the pinned root is still rejected.
//   * It verifies the hostname explicitly (SecPolicyCreateSSL with the expected
//     host). Skipping that would let any Cloudflare-fronted domain impersonate
//     the API.
//   * It does NOT disable verification, does NOT trust-all, and does NOT return
//     a credential for an unevaluated trust. Those are the shortcuts that turn
//     a pinning mechanism into a hole for anyone who can intercept the first
//     connection.
//
// This is certificate pinning done properly: it widens the set of accepted
// trust anchors to include a specific, real root (ISRG Root X1, shipped in the
// source below, SHA-256 fingerprint 96:BC:...:08:C6), and nothing else.
//
// Only iOS 6-era APIs are used: NSURLConnection plus delegate-based challenge
// handling, and SecTrust*/SecPolicy* from Security.framework. NSURLSession is
// iOS 7+ and is deliberately not used.

@interface LTWarpTLS : NSObject

// POST body to host:path, pinning the chain to the embedded root.
//
// Returns the response body, or nil on any failure. statusOut receives the HTTP
// status (0 when the request never completed). errorOut, if given, receives an
// NSError describing the failure.
//
// Blocking, with an explicit timeout. Call it from a background queue only.
+ (NSData *)postToHost:(NSString *)host
                  path:(NSString *)path
                  body:(NSData *)body
           extraHeaders:(NSDictionary *)extraHeaders
               timeout:(NSTimeInterval)timeout
               status:(NSInteger *)statusOut
                error:(NSError **)errorOut;

@end