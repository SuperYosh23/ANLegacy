#import <Foundation/Foundation.h>

// Cloudflare WARP (consumer) registration.
//
// Registers a freshly generated Curve25519 identity with Cloudflare's
// /v0a2156/reg endpoint and returns the interface + peer configuration needed
// to run a WireGuard tunnel. Everything is on-device: the identity is
// generated locally, sent directly to Cloudflare, and the response is stored
// locally. No server of ours, no account, no third party.
//
// Verified working on a 3GS / iOS 6.1.6 (HTTP 200, WARP Plus account issued).

@interface LTWarpConfig : NSObject
@property (nonatomic, copy) NSString *privateKeyB64;   // our WireGuard private key
@property (nonatomic, copy) NSString *peerPublicKeyB64; // server public key
@property (nonatomic, copy) NSString *endpointV4;       // "162.159.192.5"
@property (nonatomic, copy) NSString *interfaceV4;      // "172.16.0.2"
@property (nonatomic, copy) NSString *clientId;         // "B6Rc"
@property (nonatomic, copy) NSString *accountId;
@property (nonatomic, assign) NSInteger port;          // default 2408
@end

@interface LTWarpRegister : NSObject

// Blocking. Call from a background queue only. Returns nil and fills errorOut
// on failure. Reuses the stored identity when one is already registered so we
// don't burn a new account on every launch.
+ (LTWarpConfig *)registerOrLoadExisting:(NSError **)errorOut;

// Stored config from NSUserDefaults, or nil.
+ (LTWarpConfig *)storedConfig;

+ (void)clearStoredConfig;

@end