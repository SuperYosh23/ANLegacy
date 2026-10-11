#import "LTDohResolver.h"
#import "LTLog.h"
#import <netdb.h>
#import <arpa/inet.h>

// Endpoints are tried in order. Cloudflare and Google both answer the
// application/dns-json flavour of RFC 8484, which is far easier to parse than
// the wire format and needs no binary decoder.
static NSString *const kDohEndpoints[] = {
    @"https://cloudflare-dns.com/dns-query",
    @"https://dns.google/resolve",
    @"https://cloudflare-dns.com/dns-query", // retry the first once
};
static const NSUInteger kDohEndpointCount = 3;

static const NSTimeInterval kDohTimeout = 8.0;
static const NSTimeInterval kDohCacheTTL = 300.0; // 5 minutes

// Small positive cache so a spinning wheel that resolves the same googlevideo
// host on every tick does not hit the network every tick.
static NSMutableDictionary *gCache = nil;
static NSObject *gCacheLock = nil;
static dispatch_once_t gOnce;

static void LTDoHEnsureInit(void) {
    dispatch_once(&gOnce, ^{
        gCache = [[NSMutableDictionary alloc] init];
        gCacheLock = [[NSObject alloc] init];
    });
}

@implementation LTDohResolver

+ (NSString *)enabledDefaultsKey {
    return @"LTDohEnabled";
}

+ (BOOL)isEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:[self enabledDefaultsKey]];
}

// ------------------------------------------------------------- DoH query ----

// Ask one endpoint for host. Returns an array of address strings, or nil.
+ (NSArray *)queryHost:(NSString *)host endpoint:(NSString *)endpoint {
    // Hand-rolled percent-encoding: +[NSCharacterSet URLQueryAllowedCharacterSet]
    // is iOS 9+, and this class compiles into the armv7/iOS 6 build where sending
    // it throws NSInvalidArgumentException (see the crash in lt_crash.txt).
    // Hostnames are LDH + dots, so this only has to escape the query separator.
    NSMutableString *enc = [NSMutableString stringWithCapacity:host.length];
    for (NSUInteger i = 0; i < host.length; i++) {
        unichar c = [host characterAtIndex:i];
        BOOL safe = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '-' || c == '.' || c == '_' || c == '~';
        if (safe) {
            [enc appendFormat:@"%C", c];
        } else {
            [enc appendFormat:@"%%%02X", (unsigned)c];
        }
    }
    NSString *urlString = [NSString stringWithFormat:@"%@?name=%@&type=A", endpoint, enc];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return nil;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:kDohTimeout];
    [req setValue:@"application/dns-json" forHTTPHeaderField:@"Accept"];

    LTLog(@"DoH GET %@", urlString);

    // Synchronous fetch: resolveIPv4: is already documented as background-only,
    // and a plain synchronous request keeps the resolver a single readable call.
    NSURLResponse *resp = nil;
    NSError *err = nil;
    NSData *body = [NSURLConnection sendSynchronousRequest:req
                                                 returningResponse:&resp
                                                     error:&err];
    if (err || !body) {
        LTLog(@"DoH FAIL for %@ via %@: %@", host, endpoint,
              err ? [err localizedDescription] : @"empty body");
        return nil;
    }

    NSError *jsonErr = nil;
    id json = [NSJSONSerialization JSONObjectWithData:body options:0 error:&jsonErr];
    if (![json isKindOfClass:[NSDictionary class]]) {
        LTLog(@"DoH bad JSON for %@ via %@: %@", host, endpoint,
              jsonErr ? [jsonErr localizedDescription] : @"not a dict");
        return nil;
    }

    NSInteger status = [json objectForKey:@"Status"] == nil ? -1 : [[json objectForKey:@"Status"] integerValue];
    NSArray *answers = [json objectForKey:@"Answer"];
    if (status != 0 || ![answers isKindOfClass:[NSArray class]]) {
        LTLog(@"DoH status=%ld for %@ via %@ (%lu answers)", (long)status, host, endpoint,
              (unsigned long)[answers count]);
        return nil;
    }

    NSMutableArray *out = [NSMutableArray array];
    for (id a in answers) {
        if (![a isKindOfClass:[NSDictionary class]]) continue;
        NSInteger type = [[a objectForKey:@"type"] integerValue];
        NSString *data = [a objectForKey:@"data"];
        if (type != 1 || ![data isKindOfClass:[NSString class]]) continue; // A records only
        [out addObject:data];
    }
    LTLog(@"DoH OK for %@ via %@ -> %lu A record(s): %@", host, endpoint,
          (unsigned long)[out count], [out componentsJoinedByString:@","]);
    return [out count] ? out : nil;
}

// --------------------------------------------------------------- caching ----

+ (NSArray *)cached:(NSString *)host {
    LTDoHEnsureInit();
    @synchronized (gCacheLock) {
        NSArray *entry = [gCache objectForKey:host];
        if (!entry) return nil;
        NSTimeInterval age = [[NSDate date] timeIntervalSince1970] - [[entry objectAtIndex:0] doubleValue];
        if (age > kDohCacheTTL) { [gCache removeObjectForKey:host]; return nil; }
        return [entry objectAtIndex:1];
    }
}

+ (void)cache:(NSArray *)addrs for:(NSString *)host {
    LTDoHEnsureInit();
    @synchronized (gCacheLock) {
        [gCache setObject:[NSArray arrayWithObjects:
                            [NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]], addrs, nil]
                  forKey:host];
    }
}

// ------------------------------------------------------------- public API ----

+ (NSArray *)resolve:(NSString *)host {
    if (!host.length) return nil;
    if (![self isEnabled]) return nil;

    NSArray *hit = [self cached:host];
    if (hit) return hit;

    for (NSUInteger i = 0; i < kDohEndpointCount; i++) {
        NSArray *addrs = [self queryHost:host endpoint:kDohEndpoints[i]];
        if (addrs) {
            [self cache:addrs for:host];
            return addrs;
        }
        LTLog(@"DoH endpoint %lu failed for %@, trying next", (unsigned long)i, host);
    }
    LTLog(@"DoH gave up on %@ (all endpoints failed)", host);
    return nil;
}

+ (NSString *)resolveIPv4:(NSString *)host {
    NSArray *addrs = [self resolve:host];
    return [addrs firstObject];
}

// ----------------------------------------------------------- diagnostics ----

+ (NSString *)diagnose:(NSString *)host {
    struct hostent *he = gethostbyname([host UTF8String]);
    NSString *sys = nil;
    if (he && he->h_addr_list && he->h_addr_list[0]) {
        struct in_addr addr;
        memcpy(&addr, he->h_addr_list[0], sizeof(addr));
        sys = [NSString stringWithCString:inet_ntoa(addr) encoding:NSUTF8StringEncoding];
    }
    LTLog(@"DIAG %@ system=%@", host, sys ?: @"(none)");

    NSArray *doh = [self resolve:host];
    NSString *dohFirst = [doh firstObject];
    if (!sys && !dohFirst) return [NSString stringWithFormat:@"%@: unresolvable by system or DoH", host];
    if (sys && dohFirst && [sys isEqualToString:dohFirst])
        return [NSString stringWithFormat:@"%@: system=%@ DoH=%@ agree", host, sys, dohFirst];
    if (!dohFirst) return [NSString stringWithFormat:@"%@: system=%@ DoH=FAILED (DoH itself unreachable?)", host, sys ?: @"(none)"];
    return [NSString stringWithFormat:@"%@: system=%@ DoH=%@ MISMATCH -> DNS likely poisoned", host, sys ?: @"(none)", dohFirst];
}

@end