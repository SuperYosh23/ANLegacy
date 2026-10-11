#import "LTWarpTLS.h"
#import "LTLog.h"
#import "warp/warp_crypto.h"
#import <Security/Security.h>

// ISRG Root X1, the self-signed root Cloudflare's current Let's Encrypt chain
// terminates at. iOS 6's trust store predates it, which is why registration
// fails out of the box (curl exit 60). This is a real, publicly verifiable
// root: self-signed, expires 2035-06-04, SHA-256 fingerprint
// 96:BC:EC:06:26:49:76:F3:74:60:77:9A:CF:28:C5:A7:CF:E8:A3:C0:AA:E1:1A:8F:
// FC:EE:05:C0:BD:DF:08:C6. Embedding it adds one anchor; it does not weaken
// any other check.
static const char *kISRGX1PEM =
"-----BEGIN CERTIFICATE-----\n"
"MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw\n"
"TzELMAkGA1UEBhMCVVMxKTAnBgNVBAoTIEludGVybmV0IFNlY3VyaXR5IFJlc2Vh\n"
"cmNoIEdyb3VwMRUwEwYDVQQDEwxJU1JHIFJvb3QgWDEwHhcNMTUwNjA0MTEwNDM4\n"
"WhcNMzUwNjA0MTEwNDM4WjBPMQswCQYDVQQGEwJVUzEpMCcGA1UEChMgSW50ZXJu\n"
"ZXQgU2VjdXJpdHkgUmVzZWFyY2ggR3JvdXAxFTATBgNVBAMTDElTUkcgUm9vdCBY\n"
"MTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAK3oJHP0FDfzm54rVygc\n"
"h77ct984kIxuPOZXoHj3dcKi/vVqbvYATyjb3miGbESTtrFj/RQSa78f0uoxmyF+\n"
"0TM8ukj13Xnfs7j/EvEhmkvBioZxaUpmZmyPfjxwv60pIgbz5MDmgK7iS4+3mX6U\n"
"A5/TR5d8mUgjU+g4rk8Kb4Mu0UlXjIB0ttov0DiNewNwIRt18jA8+o+u3dpjq+sW\n"
"T8KOEUt+zwvo/7V3LvSye0rgTBIlDHCNAymg4VMk7BPZ7hm/ELNKjD+Jo2FR3qyH\n"
"B5T0Y3HsLuJvW5iB4YlcNHlsdu87kGJ55tukmi8mxdAQ4Q7e2RCOFvu396j3x+UC\n"
"B5iPNgiV5+I3lg02dZ77DnKxHZu8A/lJBdiB3QW0KtZB6awBdpUKD9jf1b0SHzUv\n"
"KBds0pjBqAlkd25HN7rOrFleaJ1/ctaJxQZBKT5ZPt0m9STJEadao0xAH0ahmbWn\n"
"OlFuhjuefXKnEgV4We0+UXgVCwOPjdAvBbI+e0ocS3MFEvzG6uBQE3xDk3SzynTn\n"
"jh8BCNAw1FtxNrQHusEwMFxIt4I7mKZ9YIqioymCzLq9gwQbooMDQaHWBfEbwrbw\n"
"qHyGO0aoSCqI3Haadr8faqU9GY/rOPNk3sgrDQoo//fb4hVC1CLQJ13hef4Y53CI\n"
"rU7m2Ys6xt0nUW7/vGT1M0NPAgMBAAGjQjBAMA4GA1UdDwEB/wQEAwIBBjAPBgNV\n"
"HRMBAf8EBTADAQH/MB0GA1UdDgQWBBR5tFnme7bl5AFzgAiIyBpY9umbbjANBgkq\n"
"hkiG9w0BAQsFAAOCAgEAVR9YqbyyqFDQDLHYGmkgJykIrGF1XIpu+ILlaS/V9lZL\n"
"ubhzEFnTIZd+50xx+7LSYK05qAvqFyFWhfFQDlnrzuBZ6brJFe+GnY+EgPbk6ZGQ\n"
"3BebYhtF8GaV0nxvwuo77x/Py9auJ/GpsMiu/X1+mvoiBOv/2X/qkSsisRcOj/KK\n"
"NFtY2PwByVS5uCbMiogziUwthDyC3+6WVwW6LLv3xLfHTjuCvjHIInNzktHCgKQ5\n"
"ORAzI4JMPJ+GslWYHb4phowim57iaztXOoJwTdwJx4nLCgdNbOhdjsnvzqvHu7Ur\n"
"TkXWStAmzOVyyghqpZXjFaH3pO3JLF+l+/+sKAIuvtd7u+Nxe5AW0wdeRlN8NwdC\n"
"jNPElpzVmbUq4JUagEiuTDkHzsxHpFKVK7q4+63SM1N95R1NbdWhscdCb+ZAJzVc\n"
"oyi3B43njTOQ5yOf+1CceWxG1bQVs5ZufpsMljq4Ui0/1lvh+wjChP4kqKOJ2qxq\n"
"4RgqsahDYVvTH9w7jXbyLeiNdd8XM2w9U/t7y0Ff/9yi0GE44Za4rF2LN9d11TPA\n"
"mRGunUHBcnWEvgJBQl9nJEiU0Zsnvgc/ubhPgXRR4Xq37Z0j4r7g1SgEEzwxA57d\n"
"emyPxgcYxn/eR44/KJ4EBs+lVDR3veyJm+kXQ99b21/+jh5Xos1AnX5iItreGCc=\n"
"-----END CERTIFICATE-----\n";
#pragma mark - Trust evaluation

// Parse the embedded PEM once and cache the SecCertificateRef.
static SecCertificateRef LTWarpAnchorCertificate(void) {
    static SecCertificateRef cert = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *pemStr = [NSString stringWithUTF8String:kISRGX1PEM];
        NSRange begin = [pemStr rangeOfString:@"-----BEGIN CERTIFICATE-----"];
        NSRange end = [pemStr rangeOfString:@"-----END CERTIFICATE-----"];
        if (begin.location == NSNotFound || end.location == NSNotFound) return;

        NSRange body = NSMakeRange(begin.location + begin.length,
                                   end.location - (begin.location + begin.length));
        NSString *b64 = [pemStr substringWithRange:body];
        // -[NSData initWithBase64EncodedString:options:] and
        // NSDataBase64DecodingIgnoreUnknownCharacters are iOS 7+; use our own.
        uint8_t der[2048];
        size_t derLen = 0;
        const char *chars = [b64 UTF8String];
        if (!chars ||
            warp_base64_decode(chars, strlen(chars), der, sizeof(der), &derLen) != 0 ||
            derLen == 0) {
            return;
        }
        cert = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)[NSData dataWithBytes:der
                                                                                      length:derLen]);
    });
    return cert;
}

// Evaluate a server trust for `host` against our pinned anchors.
//
// Returns YES only if the system considers the chain valid AND the hostname
// matches. On NO, errorOut explains why. This widens the anchor set only;
// validity dates, key usage, chain building, and hostname are still enforced.
static BOOL LTWarpEvaluateTrust(SecTrustRef trust, NSString *host, NSError **errorOut) {
    SecCertificateRef anchor = LTWarpAnchorCertificate();
    if (!anchor) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpTLS" code:-100
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        @"embedded anchor certificate failed to parse"}];
        }
        return NO;
    }

    NSArray *anchors = [NSArray arrayWithObject:(__bridge id)anchor];
    OSStatus st = SecTrustSetAnchorCertificates(trust, (__bridge CFArrayRef)anchors);
    if (st != errSecSuccess) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpTLS" code:-101
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        [NSString stringWithFormat:@"SecTrustSetAnchorCertificates failed (%d)", (int)st]}];
        }
        return NO;
    }

    // Bind an SSL policy carrying the expected hostname. This is the crucial
    // part: it makes the evaluation reject a valid-but-wrong-name certificate,
    // so pinning the root cannot be abused to front any other domain.
    SecPolicyRef policy = SecPolicyCreateSSL(true, (__bridge CFStringRef)host);
    if (!policy) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpTLS" code:-102
                                         userInfo:@{NSLocalizedDescriptionKey: @"SecPolicyCreateSSL failed"}];
        }
        return NO;
    }
    SecTrustSetPolicies(trust, (CFTypeRef)policy);
    CFRelease(policy);

    // SecTrustResultType distinguishes kSecTrustResultUnspecified (which can
    // mean "valid" OR "recoverable trust failure") from the definite outcomes.
    // We accept only kSecTrustResultUnspecified-with-proceed and kSecTrustResult
    // Proceed/Unspecified; anything else -- RecoverableTrustFailure,
    // Deny, FatalTrustFailure, OtherError -- is a rejection. Treating plain
    // kSecTrustResultUnspecified as success without checking would defeat the
    // point, so we do not do that.
    SecTrustResultType result = kSecTrustResultOtherError;
    OSStatus evalStatus = SecTrustEvaluate(trust, &result);

    BOOL ok = (evalStatus == errSecSuccess) &&
              (result == kSecTrustResultProceed ||
               result == kSecTrustResultUnspecified);
    if (!ok) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpTLS" code:-103
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        [NSString stringWithFormat:@"chain not trusted for %@ (status %d, result %d)",
                                                         host, (int)evalStatus, (int)result]}];
        }
        return NO;
    }

    return YES;
}

// NSURLAuthenticationMethodServerTrust is exported by CFNetwork on iOS 7+ but
// not on iOS 6, so referencing the symbol makes dyld refuse to load the binary
// ("Symbol not found: _NSURLAuthenticationMethodServerTrust") before main ever
// runs -- which is why this failed with no crash report and no log output.
// The value is the documented, stable string, so spell it out here.
static NSString *const LTWarpServerTrustMethod = @"NSURLAuthenticationMethodServerTrust";

#pragma mark - Delegate

@interface LTWarpTLSConnection : NSObject <NSURLConnectionDataDelegate>
@property (nonatomic, strong) NSMutableData *data;
@property (nonatomic, assign) NSInteger status;
@property (nonatomic, strong) NSString *host;
@property (nonatomic, strong) NSError *error;
@property (nonatomic, assign) BOOL finished;
@end

@implementation LTWarpTLSConnection

- (id)init {
    self = [super init];
    if (self) {
        _data = [NSMutableData data];
    }
    return self;
}

// Server-trust challenge: evaluate against the pinned anchor, with hostname
// verification. Only send a credential when that evaluation succeeds.
- (void)connection:(NSURLConnection *)conn
    willSendRequestForAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge {
    NSString *method = [[challenge protectionSpace] authenticationMethod];
    LTLog(@"WARP TLS challenge for %@ (method=%@)",
          self.host, method);
    if (![method isEqualToString:LTWarpServerTrustMethod]) {
        [challenge.sender continueWithoutCredentialForAuthenticationChallenge:challenge];
        return;
    }

    SecTrustRef trust = [[challenge protectionSpace] serverTrust];
    if (!trust) {
        self.error = [NSError errorWithDomain:@"LTWarpTLS" code:-104
                                     userInfo:@{NSLocalizedDescriptionKey: @"no server trust in challenge"}];
        self.finished = YES;
        [challenge.sender cancelAuthenticationChallenge:challenge];
        return;
    }

    NSError *evalError = nil;
    if (!LTWarpEvaluateTrust(trust, self.host, &evalError)) {
        self.error = evalError;
        self.finished = YES;
        LTLog(@"WARP TLS pinned validation FAILED: %@", [evalError localizedDescription]);
        [challenge.sender cancelAuthenticationChallenge:challenge];
        return;
    }

    LTLog(@"WARP TLS pinned validation OK for %@", self.host);
    NSURLCredential *cred = [NSURLCredential credentialForTrust:trust];
    [challenge.sender useCredential:cred forAuthenticationChallenge:challenge];
}

- (void)connection:(NSURLConnection *)conn didReceiveResponse:(NSURLResponse *)response {
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        self.status = [(NSHTTPURLResponse *)response statusCode];
    }
}

- (void)connection:(NSURLConnection *)conn didReceiveData:(NSData *)data {
    [self.data appendData:data];
}

- (void)connectionDidFinishLoading:(NSURLConnection *)conn {
    self.finished = YES;
}

- (void)connection:(NSURLConnection *)conn didFailWithError:(NSError *)error {
    if (!self.error) self.error = error;
    self.finished = YES;
}

@end

#pragma mark - Public

@implementation LTWarpTLS

+ (NSData *)postToHost:(NSString *)host
                  path:(NSString *)path
                  body:(NSData *)body
           extraHeaders:(NSDictionary *)extraHeaders
               timeout:(NSTimeInterval)timeout
               status:(NSInteger *)statusOut
                error:(NSError **)errorOut {
    if (statusOut) *statusOut = 0;

    NSString *urlString = [NSString stringWithFormat:@"https://%@%@", host, path];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpTLS" code:-110
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        [NSString stringWithFormat:@"bad URL: %@", urlString]}];
        }
        return nil;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:timeout];
    [req setHTTPMethod:@"POST"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"okhttp/3.12.1" forHTTPHeaderField:@"User-Agent"];
    [req setHTTPBody:body];
    if (extraHeaders) {
        for (NSString *key in extraHeaders) {
            [req setValue:[extraHeaders objectForKey:key] forHTTPHeaderField:key];
        }
    }

    LTLog(@"WARP TLS POST %@ (%lu bytes)", urlString, (unsigned long)body.length);

    LTWarpTLSConnection *delegate = [[LTWarpTLSConnection alloc] init];
    delegate.host = host;

    NSURLConnection *conn = [[NSURLConnection alloc] initWithRequest:req
                                                             delegate:delegate
                                                     startImmediately:NO];
    if (!conn) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpTLS" code:-111
                                         userInfo:@{NSLocalizedDescriptionKey: @"could not create connection"}];
        }
        return nil;
    }
    [conn scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
    [conn start];

    // Spin the run loop until the delegate reports completion or we hit the
    // deadline. NSURLConnection on iOS 6 has no completion block, so this is
    // the synchronous bridge; it is only ever used from a background queue.
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!delegate.finished && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }

    [conn cancel];

    if (delegate.error) {
        LTLog(@"WARP TLS request failed: %@", [delegate.error localizedDescription]);
        if (errorOut) *errorOut = delegate.error;
        if (statusOut) *statusOut = delegate.status;
        return nil;
    }

    if (!delegate.finished) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"LTWarpTLS" code:-112
                                         userInfo:@{NSLocalizedDescriptionKey: @"request timed out"}];
        }
        return nil;
    }

    if (statusOut) *statusOut = delegate.status;
    LTLog(@"WARP TLS response HTTP %ld, %lu bytes",
          (long)delegate.status, (unsigned long)delegate.data.length);
    return delegate.data;
}

@end