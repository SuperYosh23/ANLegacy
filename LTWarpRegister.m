#import "LTWarpRegister.h"
#import "LTWarpTLS.h"
#import "LTLog.h"
#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>
#import "warp/warp_crypto.h"

static NSString *const kWarpHost = @"api.cloudflareclient.com";
static NSString *const kWarpPath = @"/v0a2156/reg";
static NSString *const kWarpClientVersion = @"a-6.30-2156";
static NSTimeInterval const kWarpTimeout = 30.0;

static NSString *const kKeyPrivateKey = @"lt.warp.privateKey";
static NSString *const kKeyPeerPub     = @"lt.warp.peerPublicKey";
static NSString *const kKeyEndpoint    = @"lt.warp.endpointV4";
static NSString *const kKeyInterface   = @"lt.warp.interfaceV4";
static NSString *const kKeyClientId    = @"lt.warp.clientId";
static NSString *const kKeyAccountId   = @"lt.warp.accountId";
static NSString *const kKeyInstallId   = @"lt.warp.installId";

@implementation LTWarpConfig
- (void)encodeInto:(NSMutableDictionary *)d {
    if (self.privateKeyB64)  d[kKeyPrivateKey]  = self.privateKeyB64;
    if (self.peerPublicKeyB64) d[kKeyPeerPub]   = self.peerPublicKeyB64;
    if (self.endpointV4)     d[kKeyEndpoint]    = self.endpointV4;
    if (self.interfaceV4)    d[kKeyInterface]   = self.interfaceV4;
    if (self.clientId)       d[kKeyClientId]    = self.clientId;
    if (self.accountId)      d[kKeyAccountId]   = self.accountId;
    d[@"lt.warp.port"] = @(self.port);
}
@end

// ------------------------------------------------------------- randomness ----

// 32 random bytes from the system CSPRNG, then X25519 clamping.
// SecRandomCopyBytes is available on iOS 6 and needs no entropy seeding.
static NSData *LTWarpGeneratePrivateKey(void) {
    uint8_t raw[32];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(raw), raw) != errSecSuccess) {
        LTLog(@"WARP reg: SecRandomCopyBytes failed");
        return nil;
    }
    raw[0]  &= 248;
    raw[31] &= 127;
    raw[31] |= 64;
    return [NSData dataWithBytes:raw length:sizeof(raw)];
}

static NSString *LTWarpInstallId(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *existing = [d stringForKey:kKeyInstallId];
    if (existing.length) return existing;

    uint8_t raw[10];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(raw), raw) != errSecSuccess) return nil;
    NSMutableString *hex = [NSMutableString stringWithCapacity:20];
    for (size_t i = 0; i < sizeof(raw); i++) [hex appendFormat:@"%02x", raw[i]];
    [d setObject:hex forKey:kKeyInstallId];
    [d synchronize];
    return hex;
}

#pragma mark - Registration

// Base64 the private key for the registration payload. Foundation's
// -[NSData base64EncodedStringWithOptions:] is iOS 7+ and throws on iOS 6, so
// use the C implementation in warp_crypto.
static NSString *LTWarpBase64Encode(NSData *data) {
    size_t need = ((data.length + 2) / 3) * 4 + 1;
    char *buf = malloc(need);
    if (!buf) return nil;
    size_t n = warp_base64_encode((const uint8_t *)data.bytes, data.length, buf, need);
    if (n == 0 && data.length != 0) { free(buf); return nil; }
    NSString *s = [[NSString alloc] initWithBytes:buf length:n encoding:NSASCIIStringEncoding];
    free(buf);
    return s;
}

@implementation LTWarpRegister

+ (LTWarpConfig *)storedConfig {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *priv = [d stringForKey:kKeyPrivateKey];
    NSString *peer = [d stringForKey:kKeyPeerPub];
    NSString *ep   = [d stringForKey:kKeyEndpoint];
    NSString *ip   = [d stringForKey:kKeyInterface];
    if (!priv.length || !peer.length || !ep.length || !ip.length) return nil;

    LTWarpConfig *c = [[LTWarpConfig alloc] init];
    c.privateKeyB64   = priv;
    c.peerPublicKeyB64 = peer;
    c.endpointV4      = ep;
    c.interfaceV4     = ip;
    c.clientId        = [d stringForKey:kKeyClientId];
    c.accountId       = [d stringForKey:kKeyAccountId];
    NSInteger storedPort = [[d objectForKey:@"lt.warp.port"] integerValue];
    c.port = storedPort ? storedPort : 2408;
    return c;
}

+ (void)clearStoredConfig {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    for (NSString *k in @[kKeyPrivateKey, kKeyPeerPub, kKeyEndpoint, kKeyInterface,
                          kKeyClientId, kKeyAccountId]) {
        [d removeObjectForKey:k];
    }
    // Deliberately keep the install_id: re-registering with the same install id
    // updates the existing account instead of creating a new one.
    [d synchronize];
}

+ (LTWarpConfig *)registerOrLoadExisting:(NSError **)errorOut {
    LTWarpConfig *existing = [self storedConfig];
    if (existing) {
        LTLog(@"WARP reg: reusing stored config (client %@, %@)", existing.clientId, existing.endpointV4);
        return existing;
    }

    NSData *priv = LTWarpGeneratePrivateKey();
    if (!priv.length) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpRegister" code:-200
                                         userInfo:@{NSLocalizedDescriptionKey: @"could not generate a private key"}];
        }
        return nil;
    }
    NSString *privB64 = LTWarpBase64Encode(priv);
    NSString *installId = LTWarpInstallId();
    if (!installId.length) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpRegister" code:-201
                                         userInfo:@{NSLocalizedDescriptionKey: @"could not generate an install id"}];
        }
        return nil;
    }

    NSDictionary *payload = @{
        @"install_id": installId,
        @"fcm_token":  [@"00" stringByPaddingToLength:44 withString:@"0" startingAtIndex:0],
        @"key":        privB64,
        @"tos":        @"2023-01-01T00:00:00.000Z",
        @"type":       @"Android",
        @"locale":     @"en_US",
    };
    NSError *jsonErr = nil;
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&jsonErr];
    if (!body) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpRegister" code:-202
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        [NSString stringWithFormat:@"could not encode request: %@",
                                                         [jsonErr localizedDescription]]}];
        }
        return nil;
    }

    NSDictionary *headers = @{ @"CF-Client-Version": kWarpClientVersion };

    NSInteger status = 0;
    NSError *netErr = nil;
    NSData *resp = [LTWarpTLS postToHost:kWarpHost
                                     path:kWarpPath
                                     body:body
                              extraHeaders:headers
                                  timeout:kWarpTimeout
                                  status:&status
                                   error:&netErr];
    if (!resp) {
        if (errorOut) {
            *errorOut = netErr ?: [NSError errorWithDomain:@"LTWarpRegister" code:-203
                                                 userInfo:@{NSLocalizedDescriptionKey: @"registration request failed"}];
        }
        return nil;
    }

    if (status != 200) {
        NSString *text = [[NSString alloc] initWithData:resp encoding:NSUTF8StringEncoding];
        LTLog(@"WARP reg: HTTP %ld: %@", (long)status, text);
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpRegister" code:-204
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        [NSString stringWithFormat:@"registration returned HTTP %ld", (long)status]}];
        }
        return nil;
    }

    NSError *parseErr = nil;
    id json = [NSJSONSerialization JSONObjectWithData:resp options:0 error:&parseErr];
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpRegister" code:-205
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        [NSString stringWithFormat:@"malformed response: %@",
                                                         [parseErr localizedDescription]]}];
        }
        return nil;
    }

    NSDictionary *dict = json;
    NSDictionary *cfg = [dict objectForKey:@"config"];
    NSArray *peers = [cfg objectForKey:@"peers"];
    NSDictionary *iface = [cfg objectForKey:@"interface"];
    NSDictionary *addrs = [iface objectForKey:@"addresses"];

    NSString *peerKey = nil, *endpointV4 = nil;
    if ([peers isKindOfClass:[NSArray class]] && [peers count]) {
        NSDictionary *peer = [peers objectAtIndex:0];
        peerKey = [peer objectForKey:@"public_key"];
        endpointV4 = [[peer objectForKey:@"endpoint"] objectForKey:@"v4"];
    }

    if (![peerKey isKindOfClass:[NSString class]] ||
        ![endpointV4 isKindOfClass:[NSString class]] ||
        ![[addrs objectForKey:@"v4"] isKindOfClass:[NSString class]]) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpRegister" code:-206
                                         userInfo:@{NSLocalizedDescriptionKey: @"response missing peer/interface data"}];
        }
        return nil;
    }

    // Endpoint comes back as "162.159.192.5:0"; the port is ours to choose.
    NSArray *parts = [endpointV4 componentsSeparatedByString:@":"];
    NSString *host = [parts objectAtIndex:0];

    LTWarpConfig *config = [[LTWarpConfig alloc] init];
    config.privateKeyB64    = privB64;
    config.peerPublicKeyB64 = peerKey;
    config.endpointV4       = host;
    config.interfaceV4      = [addrs objectForKey:@"v4"];
    config.clientId         = [cfg objectForKey:@"client_id"];
    config.accountId        = [[dict objectForKey:@"account"] objectForKey:@"id"];
    config.port             = 2408;

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *toStore = [NSMutableDictionary dictionary];
    [config encodeInto:toStore];
    for (NSString *key in toStore) {
        [defaults setObject:[toStore objectForKey:key] forKey:key];
    }
    [defaults synchronize];

    LTLog(@"WARP reg OK: client=%@ peer=%@ endpoint=%@:%ld iface=%@ account=%@",
          config.clientId, config.peerPublicKeyB64, config.endpointV4,
          (long)config.port, config.interfaceV4, config.accountId);

    return config;
}

@end