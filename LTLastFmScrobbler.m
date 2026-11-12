#import "LTLastFmScrobbler.h"
#import "LTPlayerController.h"
#import "LTModel.h"
#import "LTLog.h"
#import <CommonCrypto/CommonDigest.h>

static NSString *const kApiKeyKey = @"LTLastFmApiKey";
static NSString *const kApiSecretKey = @"LTLastFmApiSecret";
static NSString *const kSessionKeyKey = @"LTLastFmSessionKey";
static NSString *const kUsernameKey = @"LTLastFmUsername";

@interface LTLastFmScrobbler ()
@property (nonatomic, strong) LTTrack *currentTrack;
@property (nonatomic, assign) NSTimeInterval trackStartTime;
@property (nonatomic, strong) NSString *pendingScrobbleTrack; // videoId of track to scrobble on change
@end

@implementation LTLastFmScrobbler

+ (instancetype)sharedScrobbler {
    static LTLastFmScrobbler *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [[LTLastFmScrobbler alloc] init];
        [s loadCredentials];
        [[NSNotificationCenter defaultCenter] addObserver:s
                                                 selector:@selector(handleTrackChange:)
                                                     name:LTPlayerTrackDidChangeNotification
                                                   object:nil];
    });
    return s;
}

- (void)loadCredentials {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    self.apiKey = [d stringForKey:kApiKeyKey] ?: @"";
    self.apiSecret = [d stringForKey:kApiSecretKey] ?: @"";
    self.sessionKey = [d stringForKey:kSessionKeyKey] ?: @"";
    self.username = [d stringForKey:kUsernameKey] ?: @"";
    // Optional bundled keys (from a gitignored lastfm_keys.txt) so users
    // never have to type them on the device.
    if (!self.apiKey.length || !self.apiSecret.length) {
        NSString *path = [[NSBundle mainBundle] pathForResource:@"lastfm_keys" ofType:@"txt"];
        NSString *contents = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        NSArray *lines = [contents componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        if (lines.count >= 2) {
            if (!self.apiKey.length) self.apiKey = [lines[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!self.apiSecret.length) self.apiSecret = [lines[1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (self.apiKey.length) [d setObject:self.apiKey forKey:kApiKeyKey];
            if (self.apiSecret.length) [d setObject:self.apiSecret forKey:kApiSecretKey];
        }
    }
}

- (void)saveCredentials {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setObject:self.apiKey ?: @"" forKey:kApiKeyKey];
    [d setObject:self.apiSecret ?: @"" forKey:kApiSecretKey];
    [d setObject:self.sessionKey ?: @"" forKey:kSessionKeyKey];
    [d setObject:self.username ?: @"" forKey:kUsernameKey];
}

- (BOOL)isConfigured { return self.apiKey.length > 0 && self.apiSecret.length > 0; }
- (BOOL)isConnected { return self.sessionKey.length > 0; }

- (NSString *)md5:(NSString *)str {
    const char *c = [str UTF8String];
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5(c, (CC_LONG)strlen(c), digest);
    NSMutableString *out = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH*2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [out appendFormat:@"%02x", digest[i]];
    return out;
}

// Build api_sig: sort params (excluding format, callback, api_sig), concat key+value, append secret, md5
- (NSString *)signatureForParams:(NSDictionary *)params {
    NSArray *keys = [[params allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableString *base = [NSMutableString string];
    for (NSString *k in keys) {
        if ([k isEqualToString:@"format"] || [k isEqualToString:@"callback"] || [k isEqualToString:@"api_sig"]) continue;
        [base appendFormat:@"%@%@", k, [params objectForKey:k]];
    }
    [base appendString:self.apiSecret];
    return [self md5:base];
}

- (void)postMethod:(NSString *)method params:(NSDictionary *)extra completion:(void (^)(NSDictionary *, NSError *))completion {
    if (!self.isConfigured) { if (completion) completion(nil, [NSError errorWithDomain:@"LastFm" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Not configured"}]); return; }
    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    params[@"method"] = method;
    params[@"api_key"] = self.apiKey;
    params[@"format"] = @"json";
    if (self.sessionKey.length) params[@"sk"] = self.sessionKey;
    if (extra) [params addEntriesFromDictionary:extra];
    params[@"api_sig"] = [self signatureForParams:params];

    NSMutableString *body = [NSMutableString string];
    for (NSString *k in params) {
        if (body.length) [body appendString:@"&"];
        [body appendFormat:@"%@=%@", [self urlEncode:k], [self urlEncode:[params[k] description]]];
    }
    NSData *data = [body dataUsingEncoding:NSUTF8StringEncoding];
    NSURL *url = [NSURL URLWithString:@"https://ws.audioscrobbler.com/2.0/"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.HTTPBody = data;
    [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];

    [NSURLConnection sendAsynchronousRequest:req queue:[NSOperationQueue mainQueue] completionHandler:^(NSURLResponse *resp, NSData *data, NSError *err) {
        if (err) { if (completion) completion(nil, err); return; }
        NSError *je = nil;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&je];
        if (je) { if (completion) completion(nil, je); return; }
        if (json[@"error"]) {
            NSError *e = [NSError errorWithDomain:@"LastFm" code:[json[@"error"] integerValue] userInfo:@{NSLocalizedDescriptionKey: json[@"message"] ?: @"Last.fm error"}];
            if (completion) completion(nil, e);
            return;
        }
        if (completion) completion(json, nil);
    }];
}

- (NSString *)urlEncode:(NSString *)s {
    return (NSString *)CFBridgingRelease(CFURLCreateStringByAddingPercentEscapes(NULL, (CFStringRef)s, NULL, (CFStringRef)@"!*'();:@&=+$,/?%#[]", kCFStringEncodingUTF8));
}

#pragma mark - Auth

- (void)requestTokenWithCompletion:(void (^)(NSString *, NSError *))completion {
    [self postMethod:@"auth.getToken" params:nil completion:^(NSDictionary *json, NSError *err) {
        if (err) { if (completion) completion(nil, err); return; }
        NSString *token = json[@"token"];
        if (completion) completion(token, nil);
    }];
}

- (NSURL *)authorizationURLForToken:(NSString *)token {
    NSString *s = [NSString stringWithFormat:@"https://www.last.fm/api/auth/?api_key=%@&token=%@", self.apiKey, [self urlEncode:token]];
    return [NSURL URLWithString:s];
}

- (void)fetchSessionForToken:(NSString *)token completion:(void (^)(BOOL, NSError *))completion {
    [self postMethod:@"auth.getSession" params:@{@"token": token} completion:^(NSDictionary *json, NSError *err) {
        if (err) { if (completion) completion(NO, err); return; }
        NSString *sk = json[@"session"][@"key"];
        NSString *name = json[@"session"][@"name"];
        if (sk.length) {
            self.sessionKey = sk;
            if (name.length) self.username = name;
            [self saveCredentials];
            [[NSNotificationCenter defaultCenter] postNotificationName:@"LTLastFmDidChangeNotification" object:self];
            if (completion) completion(YES, nil);
        } else {
            if (completion) completion(NO, [NSError errorWithDomain:@"LastFm" code:2 userInfo:@{NSLocalizedDescriptionKey:@"No session key"}]);
        }
    }];
}

- (void)disconnect {
    self.sessionKey = @"";
    self.username = @"";
    [self saveCredentials];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LTLastFmDidChangeNotification" object:self];
}

#pragma mark - Scrobbling

- (void)updateNowPlaying:(LTTrack *)track {
    if (!self.isConnected || !track) return;
    NSMutableDictionary *p = [NSMutableDictionary dictionary];
    p[@"track"] = track.title ?: @"";
    p[@"artist"] = track.artist ?: @"";
    if (track.album.length) p[@"album"] = track.album;
    if (track.duration > 0) p[@"duration"] = [NSString stringWithFormat:@"%.0f", track.duration];
    [self postMethod:@"track.updateNowPlaying" params:p completion:nil];
}

- (NSMutableArray *)pendingScrobbles {
    NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:@"LTLastFmPendingScrobbles"];
    if (![arr isKindOfClass:[NSArray class]]) arr = @[];
    return [NSMutableArray arrayWithArray:arr];
}

- (void)savePendingScrobbles:(NSArray *)arr {
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:@"LTLastFmPendingScrobbles"];
}

- (void)queueScrobbleForTrack:(LTTrack *)track timestamp:(NSTimeInterval)ts {
    if (!track) return;
    if (ts <= 0) ts = [[NSDate date] timeIntervalSince1970];
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"track"] = track.title ?: @"";
    d[@"artist"] = track.artist ?: @"";
    if (track.album.length) d[@"album"] = track.album;
    d[@"timestamp"] = [NSString stringWithFormat:@"%.0f", ts];
    NSMutableArray *pending = [self pendingScrobbles];
    [pending addObject:d];
    [self savePendingScrobbles:pending];
    LTLog(@"LASTFM queued offline scrobble %@ - %@", track.artist, track.title);
}

- (void)flushPendingScrobbles {
    if (!self.isConnected) return;
    NSArray *pending = [self pendingScrobbles];
    if (!pending.count) return;
    LTLog(@"LASTFM flushing %lu pending scrobbles", (unsigned long)pending.count);
    NSMutableArray *remaining = [NSMutableArray array];
    for (NSDictionary *d in pending) {
        __block BOOL done = NO;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [self postMethod:@"track.scrobble" params:[d mutableCopy] completion:^(NSDictionary *json, NSError *err) {
            if (err) { [remaining addObject:d]; LTLog(@"LASTFM flush fail: %@", err); }
            else LTLog(@"LASTFM flushed %@ - %@", d[@"artist"], d[@"track"]);
            done = YES;
            dispatch_semaphore_signal(sem);
        }];
        // Wait briefly for each (serial)
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }
    [self savePendingScrobbles:remaining];
}

- (void)scrobbleTrack:(LTTrack *)track timestamp:(NSTimeInterval)ts {
    if (!self.isConnected || !track) return;
    if (ts <= 0) ts = [[NSDate date] timeIntervalSince1970];
    // Flush any queued first
    [self flushPendingScrobbles];
    NSMutableDictionary *p = [NSMutableDictionary dictionary];
    p[@"track"] = track.title ?: @"";
    p[@"artist"] = track.artist ?: @"";
    if (track.album.length) p[@"album"] = track.album;
    p[@"timestamp"] = [NSString stringWithFormat:@"%.0f", ts];
    [self postMethod:@"track.scrobble" params:p completion:^(NSDictionary *json, NSError *err) {
        if (err) {
            LTLog(@"LASTFM scrobble error: %@ (queuing)", err);
            [self queueScrobbleForTrack:track timestamp:ts];
        } else {
            LTLog(@"LASTFM scrobbled %@ - %@", track.artist, track.title);
        }
    }];
}

#pragma mark - Playback hooks

- (void)handleTrackChange:(NSNotification *)note {
    LTPlayerController *pc = [LTPlayerController sharedController];
    [self flushPendingScrobbles];
    // Scrobble previous track if it played long enough
    if (self.currentTrack && self.trackStartTime > 0) {
        NSTimeInterval played = [[NSDate date] timeIntervalSince1970] - self.trackStartTime;
        NSTimeInterval dur = self.currentTrack.duration > 0 ? self.currentTrack.duration : 0;
        BOOL enough = played >= 30 && (dur <= 0 || played >= dur * 0.5 || played >= 240);
        if (enough) {
            [self scrobbleTrack:self.currentTrack timestamp:self.trackStartTime];
        }
    }
    // New track
    LTTrack *t = [pc currentTrack];
    self.currentTrack = t;
    self.trackStartTime = [[NSDate date] timeIntervalSince1970];
    if (t) [self updateNowPlaying:t];
}

- (void)fetchRecommendedArtistsWithCompletion:(void (^)(NSArray *, NSError *))completion {
    if (!self.isConnected) { if (completion) completion(nil, nil); return; }
    [self postMethod:@"user.getRecommendedArtists" params:@{@"limit": @"10"} completion:^(NSDictionary *json, NSError *err) {
        NSMutableArray *names = [NSMutableArray array];
        if (!err) {
            id artists = json[@"recommendedartists"][@"artist"];
            if ([artists isKindOfClass:[NSDictionary class]]) artists = @[artists];
            if ([artists isKindOfClass:[NSArray class]]) {
                for (id a in artists) {
                    if ([a isKindOfClass:[NSDictionary class]] && [a[@"name"] isKindOfClass:[NSString class]]) {
                        [names addObject:a[@"name"]];
                    }
                }
            }
        }
        if (names.count) {
            LTLog(@"LASTFM recommended artists=%@", names);
            if (completion) completion(names, nil);
            return;
        }
        // Fallback to top artists when no recommendations yet
        [self postMethod:@"user.getTopArtists" params:@{@"limit": @"10", @"period": @"overall"} completion:^(NSDictionary *json2, NSError *err2) {
            NSMutableArray *names2 = [NSMutableArray array];
            if (!err2) {
                id artists2 = json2[@"topartists"][@"artist"];
                if ([artists2 isKindOfClass:[NSDictionary class]]) artists2 = @[artists2];
                if ([artists2 isKindOfClass:[NSArray class]]) {
                    for (id a in artists2) {
                        if ([a isKindOfClass:[NSDictionary class]] && [a[@"name"] isKindOfClass:[NSString class]]) {
                            [names2 addObject:a[@"name"]];
                        }
                    }
                }
            }
            LTLog(@"LASTFM top artists (fallback)=%@", names2);
            if (completion) completion(names2, nil);
        }];
    }];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end
