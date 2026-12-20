#import "LTYouTubeAuth.h"
#import "S6JSON.h"
#import "S6HTTPRequest.h"
#import "LTLog.h"

NSString *const LTYouTubeAuthChangedNotification = @"LTYouTubeAuthChanged";

static NSString *const LTClientId = @"861556708454-d6dlm3lh05idd8npek18k6be8ba3oc68.apps.googleusercontent.com";
static NSString *const LTClientSecret = @"SboVhoG9s0rNafixCSGGKXAT";
static NSString *const LTDeviceScope = @"http://gdata.youtube.com https://www.googleapis.com/auth/youtube-paid-content";
static NSString *const LTDeviceModel = @"ytlr:samsung:smarttv";
static NSString *const LTTvUA = @"Mozilla/5.0 (SMART-TV; Linux; Tizen 6.0)";
static NSString *const LTRefreshTokenKey = @"lt_yt_refresh_token";

static NSString *LTRefreshTokenValue = nil;
static NSString *LTAccessTokenValue = nil;
static NSTimeInterval LTAccessTokenExpires = 0;
static NSString *LTDeviceCode = nil;
static NSString *LTUserCodeValue = nil;
static NSString *LTVerificationURLValue = nil;
static NSTimeInterval LTPollIntervalValue = 5.0;

static BOOL LTAuthUseMbedTLS(void) { return [[[UIDevice currentDevice] systemVersion] floatValue] < 7.0f; }

static NSString *LTEncode(NSString *s) {
    CFStringRef r = CFURLCreateStringByAddingPercentEscapes(NULL, (__bridge CFStringRef)(s ?: @""), NULL,
        CFSTR(":/?#[]@!$&'()*+,;="), kCFStringEncodingUTF8);
    return (__bridge_transfer NSString *)r;
}

static NSData *LTAuthSend(NSURLRequest *request) {
    if (LTAuthUseMbedTLS() && [[request.URL.scheme lowercaseString] isEqualToString:@"https"]) {
        S6HTTPRequest *r = [[S6HTTPRequest alloc] initWithMethod:(request.HTTPMethod.length ? request.HTTPMethod : @"GET") URL:request.URL];
        NSDictionary *h = [request allHTTPHeaderFields];
        if (h.count) r.headers = h;
        if (request.HTTPBody.length) r.body = request.HTTPBody;
        r.readTimeout = request.timeoutInterval > 0 ? request.timeoutInterval : 20.0;
        r.connectTimeout = 6.0;
        [r runSynchronously];
        return r.responseBody ?: [NSData data];
    }
    NSURLResponse *resp = nil; NSError *err = nil;
    NSData *data = [NSURLConnection sendSynchronousRequest:request returningResponse:&resp error:&err];
    return data;
}

static NSDictionary *LTPostForm(NSString *urlString, NSString *form) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlString]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20.0];
    [req setHTTPMethod:@"POST"];
    [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    [req setValue:LTTvUA forHTTPHeaderField:@"User-Agent"];
    [req setHTTPShouldHandleCookies:NO];
    [req setHTTPBody:[form dataUsingEncoding:NSUTF8StringEncoding]];
    NSData *data = LTAuthSend(req);
    if (!data.length) return nil;
    id json = [S6JSON objectWithData:data error:nil];
    return [json isKindOfClass:[NSDictionary class]] ? (NSDictionary *)json : nil;
}

static NSString *LTTxt(NSDictionary *d, NSString *k) { id v = d[k]; return [v isKindOfClass:[NSString class]] ? v : nil; }

@implementation LTYouTubeAuth

+ (void)restore {
    LTRefreshTokenValue = [[NSUserDefaults standardUserDefaults] stringForKey:LTRefreshTokenKey];
    LTLog(@"AUTH restore signedIn=%d", (int)(LTRefreshTokenValue.length > 0));
}
+ (BOOL)isSignedIn { return LTRefreshTokenValue.length > 0; }
+ (NSString *)userCode { return LTUserCodeValue; }
+ (NSString *)verificationURL { return LTVerificationURLValue.length ? LTVerificationURLValue : @"https://www.youtube.com/activate"; }
+ (NSTimeInterval)pollInterval { return LTPollIntervalValue; }

+ (void)signOut {
    LTRefreshTokenValue = nil; LTAccessTokenValue = nil; LTAccessTokenExpires = 0;
    LTDeviceCode = nil; LTUserCodeValue = nil;
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:LTRefreshTokenKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:LTYouTubeAuthChangedNotification object:nil];
}

+ (NSString *)accessToken {
    if (![self isSignedIn]) return nil;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    @synchronized (self) {
        if (LTAccessTokenValue.length && now < LTAccessTokenExpires) return LTAccessTokenValue;
        NSString *form = [NSString stringWithFormat:@"client_id=%@&client_secret=%@&refresh_token=%@&grant_type=refresh_token",
            LTEncode(LTClientId), LTEncode(LTClientSecret), LTEncode(LTRefreshTokenValue)];
        NSDictionary *json = LTPostForm(@"https://oauth2.googleapis.com/token", form);
        NSString *token = LTTxt(json, @"access_token");
        if (!token.length) {
            NSString *err = LTTxt(json, @"error") ?: @"no response";
            LTLog(@"AUTH refresh failed: %@", err);
            if ([err isEqualToString:@"invalid_grant"]) [self signOut];
            return nil;
        }
        double lifetime = [json[@"expires_in"] respondsToSelector:@selector(doubleValue)] ? [json[@"expires_in"] doubleValue] : 3600.0;
        LTAccessTokenValue = [token copy];
        LTAccessTokenExpires = [NSDate timeIntervalSinceReferenceDate] + lifetime - 60.0;
        LTLog(@"AUTH access token ready len=%lu", (unsigned long)LTAccessTokenValue.length);
        return LTAccessTokenValue;
    }
}

+ (NSString *)beginDeviceFlow {
    NSString *deviceId = nil;
    Class uuidClass = NSClassFromString(@"NSUUID");
    if (uuidClass) deviceId = [[uuidClass UUID] UUIDString];
    else deviceId = [NSString stringWithFormat:@"%.0f-%u", [NSDate timeIntervalSinceReferenceDate]*1000.0, arc4random()%100000];
    NSString *form = [NSString stringWithFormat:@"client_id=%@&scope=%@&device_id=%@&device_model=%@",
        LTEncode(LTClientId), LTEncode(LTDeviceScope), LTEncode(deviceId), LTEncode(LTDeviceModel)];
    NSDictionary *json = LTPostForm(@"https://www.youtube.com/o/oauth2/device/code", form);
    LTDeviceCode = [LTTxt(json, @"device_code") copy];
    LTUserCodeValue = [LTTxt(json, @"user_code") copy];
    LTVerificationURLValue = [LTTxt(json, @"verification_url") copy];
    id interval = json[@"interval"];
    LTPollIntervalValue = ([interval respondsToSelector:@selector(doubleValue)] && [interval doubleValue] > 0) ? [interval doubleValue] : 5.0;
    if (!LTDeviceCode.length) { LTLog(@"AUTH device code not received"); LTUserCodeValue = nil; return nil; }
    LTLog(@"AUTH device code ready userCode=%@", LTUserCodeValue);
    return LTUserCodeValue;
}

+ (NSInteger)pollDeviceFlow {
    if (!LTDeviceCode.length) return -1;
    NSString *form = [NSString stringWithFormat:@"client_id=%@&client_secret=%@&code=%@&grant_type=%@",
        LTEncode(LTClientId), LTEncode(LTClientSecret), LTEncode(LTDeviceCode), LTEncode(@"http://oauth.net/grant_type/device/1.0")];
    NSDictionary *json = LTPostForm(@"https://www.youtube.com/o/oauth2/token", form);
    NSString *refresh = LTTxt(json, @"refresh_token");
    if (refresh.length) {
        LTLog(@"AUTH device confirmed");
        LTDeviceCode = nil; LTUserCodeValue = nil; LTAccessTokenValue = nil; LTAccessTokenExpires = 0;
        LTRefreshTokenValue = [refresh copy];
        [[NSUserDefaults standardUserDefaults] setObject:refresh forKey:LTRefreshTokenKey];
        [[NSUserDefaults standardUserDefaults] synchronize];
        [[NSNotificationCenter defaultCenter] postNotificationName:LTYouTubeAuthChangedNotification object:nil];
        return 1;
    }
    NSString *error = LTTxt(json, @"error") ?: @"";
    if ([error isEqualToString:@"authorization_pending"]) return 0;
    if ([error isEqualToString:@"slow_down"]) { LTPollIntervalValue += 5.0; return 0; }
    LTLog(@"AUTH device flow failed: %@", error.length ? error : @"no response");
    LTDeviceCode = nil; LTUserCodeValue = nil;
    return -1;
}

+ (NSInteger)signatureTimestamp {
    // TVHTML5 /player answers "The page needs to be reloaded" without this.
    // Cache by player id (like Troubadour).
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *cachedPlayer = [d stringForKey:@"lt_yt_sts_player"];
    NSInteger cachedSts = [d integerForKey:@"lt_yt_sts"];
    NSString *playerId = nil;
    NSTimeInterval checked = [d doubleForKey:@"lt_yt_player_time"];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    playerId = [d stringForKey:@"lt_yt_player_id"];
    if (!(playerId.length && checked > 0 && now - checked < 86400.0)) {
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://www.youtube.com/watch?v=dQw4w9WgXcQ&hl=en"] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30.0];
        [req setValue:@"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36" forHTTPHeaderField:@"User-Agent"];
        [req setHTTPShouldHandleCookies:NO];
        NSData *htmlData = LTAuthSend(req);
        NSString *html = htmlData.length ? [[NSString alloc] initWithData:htmlData encoding:NSUTF8StringEncoding] : nil;
        html = [html stringByReplacingOccurrencesOfString:@"\\/" withString:@"/"];
        NSRange marker = [html rangeOfString:@"/s/player/"];
        if (marker.location != NSNotFound) {
            NSUInteger start = NSMaxRange(marker);
            NSRange slash = [html rangeOfString:@"/" options:0 range:NSMakeRange(start, html.length - start)];
            if (slash.location != NSNotFound && slash.location > start) playerId = [html substringWithRange:NSMakeRange(start, slash.location - start)];
        }
        if (playerId.length) { [d setObject:playerId forKey:@"lt_yt_player_id"]; [d setDouble:now forKey:@"lt_yt_player_time"]; [d synchronize]; }
    }
    if (!playerId.length) { LTLog(@"AUTH signatureTimestamp: no player id"); return 0; }
    if ([cachedPlayer isEqualToString:playerId] && cachedSts > 0) return cachedSts;
    NSString *url = [NSString stringWithFormat:@"https://www.youtube.com/s/player/%@/player_ias.vflset/en_US/base.js", playerId];
    NSMutableURLRequest *req2 = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30.0];
    [req2 setValue:@"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36" forHTTPHeaderField:@"User-Agent"];
    [req2 setHTTPShouldHandleCookies:NO];
    NSData *js = LTAuthSend(req2);
    if (!js.length) { LTLog(@"AUTH signatureTimestamp: base.js empty"); return 0; }
    const char *bytes = (const char *)[js bytes]; NSUInteger len = [js length]; static const char needle[] = "signatureTimestamp"; NSUInteger nlen = sizeof(needle)-1;
    NSInteger found = 0;
    for (NSUInteger i = 0; i + nlen < len; i++) {
        if (memcmp(bytes+i, needle, nlen) != 0) continue;
        NSUInteger j = i + nlen; while (j < len && (bytes[j]==':'||bytes[j]=='='||bytes[j]==' '||bytes[j]=='"'||bytes[j]=='\'')) j++;
        NSInteger v=0; NSUInteger dcount=0; while (j < len && bytes[j]>='0' && bytes[j]<='9') { v = v*10 + (bytes[j]-'0'); dcount++; j++; }
        if (dcount>0) { found=v; break; }
    }
    if (found <= 0) { LTLog(@"AUTH signatureTimestamp: not found in %lu bytes", (unsigned long)len); return 0; }
    [d setInteger:found forKey:@"lt_yt_sts"]; [d setObject:playerId forKey:@"lt_yt_sts_player"]; [d synchronize];
    LTLog(@"AUTH signatureTimestamp=%ld player=%@", (long)found, playerId);
    return found;
}
+ (NSString *)cpn { static const char *hex="0123456789abcdef"; NSMutableString *o=[NSMutableString stringWithCapacity:16]; for(int i=0;i<16;i++) [o appendFormat:@"%c",hex[arc4random()%16]]; return o; }
@end
