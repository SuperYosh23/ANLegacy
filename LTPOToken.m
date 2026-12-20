#import "LTPOToken.h"
#import "LTLog.h"
#ifndef LT_HAS_QUICKJS
#define LT_HAS_QUICKJS 0
#endif
#if LT_HAS_QUICKJS
#import "quickjs/quickjs.h"
#endif
#import "S6JSON.h"
#import <UIKit/UIKit.h>

static NSString *const kPOTUserAgent = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36(KHTML, like Gecko)";
static NSString *const kPOTRequestKey = @"O43z0dpjhgX20SCx4KAo";
static NSString *const kPOTApiKey = @"AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw";
static NSString *const kPOTStatusScheme = @"status://";
static NSString *const kPOTResponseScheme = @"botguard-response://";

static NSData *LTBase64DecodeString(NSString *s) {
    if (!s.length) return nil;
    // iOS 7+ API is unavailable on iOS 4/6 builds; decode manually.
    static int table[256];
    static BOOL inited = NO;
    if (!inited) {
        for (int i = 0; i < 256; i++) table[i] = -1;
        for (int i = 'A'; i <= 'Z'; i++) table[i] = i - 'A';
        for (int i = 'a'; i <= 'z'; i++) table[i] = 26 + (i - 'a');
        for (int i = '0'; i <= '9'; i++) table[i] = 52 + (i - '0');
        table[(unsigned char)'+'] = 62;
        table[(unsigned char)'/'] = 63;
        inited = YES;
    }
    const char *c = [s UTF8String];
    if (!c) return nil;
    size_t len = strlen(c);
    NSMutableData *out = [NSMutableData dataWithCapacity:(len * 3) / 4 + 4];
    int val = 0, valb = -8;
    for (size_t i = 0; i < len; i++) {
        unsigned char ch = (unsigned char)c[i];
        if (ch == '=') break;
        int d = table[ch];
        if (d < 0) continue;
        val = (val << 6) + d;
        valb += 6;
        if (valb >= 0) {
            unsigned char byte = (unsigned char)((val >> valb) & 0xFF);
            [out appendBytes:&byte length:1];
            valb -= 8;
        }
    }
    return out;
}

static NSData *LTDataFromBase64UrlString(NSString *s) {
    if (!s.length) return nil;
    NSMutableString *t = [NSMutableString stringWithString:s];
    [t replaceOccurrencesOfString:@"-" withString:@"+" options:0 range:NSMakeRange(0, t.length)];
    [t replaceOccurrencesOfString:@"_" withString:@"/" options:0 range:NSMakeRange(0, t.length)];
    while ((t.length % 4) != 0) [t appendString:@"="];
    return LTBase64DecodeString(t);
}

static NSString *LTJsEscape(NSString *s) {
    if (!s) return @"";
    NSMutableString *o = [NSMutableString stringWithCapacity:s.length + 16];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        switch (c) {
            case '\\': [o appendString:@"\\\\"]; break;
            case '"': [o appendString:@"\\\""]; break;
            case '\n': [o appendString:@"\\n"]; break;
            case '\r': [o appendString:@"\\r"]; break;
            case '\t': [o appendString:@"\\t"]; break;
            default:
                if (c < 0x20) [o appendFormat:@"\\u%04x", (unsigned)c];
                else [o appendFormat:@"%C", c];
                break;
        }
    }
    return o;
}

@interface LTPOToken () <UIWebViewDelegate>
- (NSString *)_transformUrlOnMain:(NSString *)url nValue:(NSString *)value prefix:(NSString *)prefix;
@end

@implementation LTPOToken {
    UIWebView *_web;
    NSString *_program;
    NSString *_globalName;
    NSString *_safeScript;
    NSString *_integrityToken;
    NSDate *_renewAfter;
    BOOL _started;
    BOOL _ready;
    NSString *_stage;

    // n-solver state (used by bottom half)
    BOOL _nReady;
    BOOL _nFailed;
    BOOL _nStarted;
    void *_qjsCtx;
    void *_qjsRt;
    BOOL _nEngineQjs;
}

+ (instancetype)shared {
    static LTPOToken *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[LTPOToken alloc] init]; });
    return s;
}

+ (BOOL)isSupported {
    // Need WebView+JS; iOS 7+ is fine (and we ship on 9 too).
    return NSClassFromString(@"UIWebView") != nil;
}

- (BOOL)isReady {
    @synchronized (self) { return _ready; }
}

#pragma mark - Solver page

- (void)ensureMinterWithCompletion:(void (^)(BOOL))completion {
    if (!completion) completion = ^(BOOL ok) {};
    if ([self isReady]) { completion(YES); return; }
    [self prepare];
    // Poll briefly for readiness.
    __unsafe_unretained LTPOToken *ws = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        for (int i = 0; i < 100; i++) {
            [NSThread sleepForTimeInterval:0.25];
            LTPOToken *ss = ws;
            if (!ss) { dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); }); return; }
            if ([ss isReady]) { dispatch_async(dispatch_get_main_queue(), ^{ completion(YES); }); return; }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
    });
}

- (void)prepare {
    @synchronized (self) {
        if (_started && (_renewAfter == nil || [_renewAfter timeIntervalSinceNow] > 0)) return;
        _started = YES;
        _ready = NO;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self loadSolver]; });
}

- (void)loadSolver {
    NSString *path = [[NSBundle mainBundle] pathForResource:@"challenge_solver" ofType:@"html"];
    NSString *html = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (html.length == 0) {
        LTLog(@"POT solver html missing");
        @synchronized(self){ _started = NO; }
        return;
    }
    if (_web == nil) {
        _web = [[UIWebView alloc] initWithFrame:CGRectMake(-500, -500, 100, 100)];
        _web.delegate = self;
        UIWindow *win = [[UIApplication sharedApplication] keyWindow];
        if (!win) {
            // Fallback for early boot.
            NSArray *wins = [[UIApplication sharedApplication] windows];
            if (wins.count) win = [wins objectAtIndex:0];
        }
        [win addSubview:_web];
    }
    _stage = @"page-loading";
    LTLog(@"POT loading solver (%lu KB)", (unsigned long)(html.length / 1024));
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkProgress) object:nil];
    [self performSelector:@selector(checkProgress) withObject:nil afterDelay:25.0];
    [_web loadHTMLString:html baseURL:[NSURL URLWithString:@"https://www.youtube.com"]];
}

- (void)checkProgress {
    if ([self isReady]) return;
    LTLog(@"POT not ready after 25s, stage=%@", _stage ?: @"start");
    @synchronized (self) { _started = NO; }
}

#pragma mark - WebView bridge

- (BOOL)webView:(UIWebView *)webView shouldStartLoadWithRequest:(NSURLRequest *)request navigationType:(UIWebViewNavigationType)navigationType {
    NSString *url = [[request URL] absoluteString];
    if ([url hasPrefix:kPOTStatusScheme]) {
        NSString *status = [url substringFromIndex:kPOTStatusScheme.length];
        _stage = [status copy];
        LTLog(@"POT status: %@", status);
        if ([status isEqualToString:@"scriptsLoaded"]) {
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ [self requestChallenge]; });
        } else if ([status isEqualToString:@"vmReady"]) {
            [self askBotguard];
        } else if ([status isEqualToString:@"poReady"]) {
            @synchronized (self) { _ready = YES; }
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkProgress) object:nil];
            LTLog(@"POT minter ready");
        }
        return NO;
    }
    if ([url hasPrefix:kPOTResponseScheme]) {
        NSString *raw = [url substringFromIndex:kPOTResponseScheme.length];
        NSString *answer = [raw stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        LTLog(@"POT botguard response %lu chars", (unsigned long)answer.length);
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ [self requestIntegrityToken:answer]; });
        return NO;
    }
    return YES;
}

- (void)webView:(UIWebView *)webView didFailLoadWithError:(NSError *)error {
    LTLog(@"POT webview load error: %@", [error localizedDescription]);
}

#pragma mark - Attestation

- (NSDictionary *)askAttestation:(NSString *)method body:(NSDictionary *)body {
    NSString *address = [NSString stringWithFormat:@"https://www.youtube.com/api/jnn/v1/%@?noauth=1", method];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:25.0];
    [request setHTTPMethod:@"POST"];
    [request setValue:@"application/json" forHTTPHeaderField:@"content-type"];
    [request setValue:kPOTApiKey forHTTPHeaderField:@"x-goog-api-key"];
    [request setValue:@"grpc-web-javascript/0.1" forHTTPHeaderField:@"x-user-agent"];
    [request setHTTPShouldHandleCookies:NO];
    NSError *jerr = nil;
    NSData *payload = [NSJSONSerialization dataWithJSONObject:body options:0 error:&jerr];
    if (!payload) return nil;
    [request setHTTPBody:payload];

    for (int attempt = 0; attempt < 3; attempt++) {
        NSURLResponse *resp = nil;
        NSError *err = nil;
        NSData *data = [NSURLConnection sendSynchronousRequest:request returningResponse:&resp error:&err];
        NSInteger status = [(NSHTTPURLResponse *)resp statusCode];
        if (data.length && status >= 200 && status < 300) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) return obj;
        }
        LTLog(@"POT %@ status=%ld err=%@ (attempt %d)", method, (long)status, err, attempt);
        if (status != 0) return nil;
        [NSThread sleepForTimeInterval:1.5];
    }
    return nil;
}

- (NSArray *)descramble:(NSString *)scrambled {
    if (scrambled.length == 0) return nil;
    NSData *raw = LTBase64DecodeString(scrambled);
    if (raw.length == 0) return nil;
    NSMutableData *plain = [NSMutableData dataWithLength:raw.length];
    const unsigned char *from = [raw bytes];
    unsigned char *to = [plain mutableBytes];
    for (NSUInteger i = 0; i < raw.length; i++) {
        to[i] = (unsigned char)(from[i] + 97);
    }
    id json = [NSJSONSerialization JSONObjectWithData:plain options:0 error:NULL];
    return [json isKindOfClass:[NSArray class]] ? json : nil;
}

- (void)requestChallenge {
    NSDictionary *json = [self askAttestation:@"Create" body:@{@"request_key": kPOTRequestKey}];
    NSString *scrambled = nil;
    for (id value in [json allValues]) {
        if ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 100) {
            scrambled = value;
            break;
        }
    }
    NSArray *parts = [self descramble:scrambled];
    if (parts.count < 6) {
        LTLog(@"POT challenge parse failed");
        @synchronized (self) { _started = NO; }
        return;
    }
    id script = [parts objectAtIndex:1];
    if ([script isKindOfClass:[NSArray class]]) {
        for (id piece in script) {
            if ([piece isKindOfClass:[NSString class]] && [(NSString *)piece length] > 0) { script = piece; break; }
        }
    }
    @synchronized (self) {
        _safeScript = [script isKindOfClass:[NSString class]] ? [script copy] : nil;
        _program = [[parts objectAtIndex:4] copy];
        _globalName = [[parts objectAtIndex:5] copy];
    }
    if (_safeScript.length == 0 || _program.length == 0) {
        LTLog(@"POT challenge missing program");
        @synchronized (self) { _started = NO; }
        return;
    }
    LTLog(@"POT challenge ok program=%lu script=%lu global=%@", (unsigned long)_program.length, (unsigned long)_safeScript.length, _globalName);
    _stage = @"challenge-ok";
    dispatch_async(dispatch_get_main_queue(), ^{ [self startProgram]; });
}

- (void)startProgram {
    NSString *script = nil; NSString *program = nil; NSString *globalName = nil;
    @synchronized (self) { script = _safeScript; program = _program; globalName = _globalName; _safeScript = nil; _program = nil; }
    if (!script.length) return;
    [_web stringByEvaluatingJavaScriptFromString:script];
    NSString *run = [NSString stringWithFormat:@"(function(){try{runBotguardChallenge(\"%@\",\"%@\");return 'ok';}catch(e){return 'err:'+e;}})()",
                     LTJsEscape(program), LTJsEscape(globalName)];
    NSString *result = [_web stringByEvaluatingJavaScriptFromString:run];
    LTLog(@"POT runBotguardChallenge: %@", result);
}

- (void)askBotguard {
    NSString *result = [_web stringByEvaluatingJavaScriptFromString:@"(function(){try{createPOSignalOutput();return 'ok';}catch(e){return 'err:'+e;}})()"];
    LTLog(@"POT createPOSignalOutput: %@", result);
}

- (void)requestIntegrityToken:(NSString *)botguardResponse {
    NSDictionary *json = [self askAttestation:@"GenerateIT" body:@{@"request_key": kPOTRequestKey, @"botguard_response": botguardResponse ?: @""}];
    NSString *token = nil;
    id it = [json objectForKey:@"integrityToken"];
    if ([it isKindOfClass:[NSString class]]) token = it;
    if (!token.length) { LTLog(@"POT no integrity token"); return; }
    NSInteger ttl = 3600;
    id ttlObj = [json objectForKey:@"estimatedTtlSecs"];
    if ([ttlObj respondsToSelector:@selector(integerValue)]) ttl = [ttlObj integerValue];
    @synchronized (self) {
        _integrityToken = [token copy];
        _renewAfter = [NSDate dateWithTimeIntervalSinceNow:ttl * 0.8];
    }
    LTLog(@"POT integrity token len=%lu ttl=%ld", (unsigned long)token.length, (long)ttl);
    _stage = @"integrity-ok";
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *start = [NSString stringWithFormat:@"(function(){try{processIntegrityToken(\"%@\");return 'ok';}catch(e){return 'err:'+e;}})()",
                           LTJsEscape(token)];
        LTLog(@"POT processIntegrityToken: %@", [_web stringByEvaluatingJavaScriptFromString:start]);
    });
}

#pragma mark - Helpers

- (NSString *)jsStringLiteral:(NSString *)s {
    if (!s) return @"\"\"";
    NSMutableString *o = [NSMutableString stringWithCapacity:s.length + 2];
    [o appendString:@"\""];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        switch (c) {
            case '\\': [o appendString:@"\\\\"]; break;
            case '"': [o appendString:@"\\\""]; break;
            case '\n': [o appendString:@"\\n"]; break;
            case '\r': [o appendString:@"\\r"]; break;
            case '\t': [o appendString:@"\\t"]; break;
            default:
                if (c < 0x20) [o appendFormat:@"\\u%04x", (unsigned)c];
                else [o appendFormat:@"%C", c];
        }
    }
    [o appendString:@"\""];
    return o;
}

- (NSString *)evalJS:(NSString *)js {
    if (!_web || !js.length) return nil;
    if ([NSThread isMainThread]) {
        return [_web stringByEvaluatingJavaScriptFromString:js];
    }
    __block NSString *r = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        r = [_web stringByEvaluatingJavaScriptFromString:js];
    });
    return r;
}

- (void)ensureNReadyWithCompletion:(void (^)(BOOL))completion {
    if (!completion) completion = ^(BOOL ok) {};
    if (_nReady) { completion(YES); return; }
    if (_nFailed) { completion(NO); return; }
    if (_nStarted) {
        // Poll until ready/failed.
        __unsafe_unretained LTPOToken *ws = self;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            for (int i = 0; i < 120; i++) {
                [NSThread sleepForTimeInterval:0.25];
                LTPOToken *ss = ws;
                if (!ss) { dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); }); return; }
                if (ss->_nReady) { dispatch_async(dispatch_get_main_queue(), ^{ completion(YES); }); return; }
                if (ss->_nFailed) { dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); }); return; }
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
        });
        return;
    }
    _nStarted = YES;
    __unsafe_unretained LTPOToken *ws = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        LTPOToken *ss = ws;
        if (!ss) { dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); }); return; }
        // Fetch web player JS (ias) for n-transform.
        NSString *watchUrl = @"https://www.youtube.com/watch?v=dQw4w9WgXcQ&hl=en";
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:watchUrl]
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:20.0];
        [req setValue:@"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36" forHTTPHeaderField:@"User-Agent"];
        NSURLResponse *resp = nil; NSError *err = nil;
        NSData *data = [NSURLConnection sendSynchronousRequest:req returningResponse:&resp error:&err];
        NSString *html = data.length ? ([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"") : @"";
        html = [html stringByReplacingOccurrencesOfString:@"\\/" withString:@"/"];
        NSString *jsUrl = nil;
        NSRange sr = [html rangeOfString:@"/s/player/"];
        if (sr.location != NSNotFound) {
            NSRange endr = [html rangeOfString:@".js" options:0 range:NSMakeRange(sr.location, html.length - sr.location)];
            if (endr.location != NSNotFound) jsUrl = [html substringWithRange:NSMakeRange(sr.location, endr.location + 3 - sr.location)];
        }
        if (jsUrl.length) {
            NSRegularExpression *pre = [NSRegularExpression regularExpressionWithPattern:@"/s/player/([^/]+)/" options:0 error:nil];
            NSTextCheckingResult *pm = [pre firstMatchInString:jsUrl options:0 range:NSMakeRange(0, jsUrl.length)];
            if (pm && pm.numberOfRanges > 1) {
                NSString *pid = [jsUrl substringWithRange:[pm rangeAtIndex:1]];
                NSString *webUrl = [NSString stringWithFormat:@"/s/player/%@/player_ias.vflset/en_US/base.js", pid];
                if (![webUrl isEqualToString:jsUrl]) { LTLog(@"POT n using web player js %@ (was %@)", webUrl, jsUrl); jsUrl = webUrl; }
            }
        }
        if (!jsUrl.length) { LTLog(@"POT n jsUrl not found"); ss->_nFailed = YES; dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); }); return; }
        NSMutableURLRequest *jreq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://www.youtube.com%@", jsUrl]]
                                                            cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30.0];
        [jreq setValue:@"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36" forHTTPHeaderField:@"User-Agent"];
        NSData *d2 = [NSURLConnection sendSynchronousRequest:jreq returningResponse:nil error:nil];
        NSString *js = d2.length ? ([[NSString alloc] initWithData:d2 encoding:NSUTF8StringEncoding] ?: @"") : @"";
        LTLog(@"POT base.js %lu bytes url=%@", (unsigned long)js.length, jsUrl);
        if (!js.length) { ss->_nFailed = YES; dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); }); return; }
        BOOL ok = [ss installNFunctionFromBaseJs:js];
        if (ok) ss->_nReady = YES; else ss->_nFailed = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ok); });
    });
}

- (NSString *)captureBalanced:(NSString *)text from:(NSUInteger)start {
    if (start >= text.length) return nil;
    NSMutableArray *stack = [NSMutableArray array];
    unichar quote = 0;
    for (NSUInteger i = start; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (quote) {
            if (c == '\\') i++;
            else if (c == quote) quote = 0;
            continue;
        }
        if (c == '"' || c == '\'') { quote = c; continue; }
        if (c == '{' || c == '[') {
            [stack addObject:[NSNumber numberWithUnsignedInt:c]];
        } else if (c == '}' || c == ']') {
            if (!stack.count) return nil;
            [stack removeLastObject];
            if (!stack.count) return [text substringWithRange:NSMakeRange(start, i - start + 1)];
        }
    }
    return nil;
}

#pragma mark - Minting

- (NSString *)tokenStringForBinding:(NSString *)binding {
    if (![self isReady] || binding.length == 0) return nil;
    __block NSString *token = nil;
    dispatch_block_t mint = ^{
        token = [_web stringByEvaluatingJavaScriptFromString:
            [NSString stringWithFormat:@"(function(){try{return mintPOToken(\"%@\")||'';}catch(e){return '';}})()",
             LTJsEscape(binding)]];
    };
    if ([NSThread isMainThread]) mint();
    else dispatch_sync(dispatch_get_main_queue(), mint);
    if (token.length == 0) {
        LTLog(@"POT mint empty for binding %@", binding);
        return nil;
    }
    return token;
}

- (void)mintPOTForVideoId:(NSString *)videoId completion:(void (^)(NSData *))completion {
    [self mintPOTStringForVideoId:videoId completion:^(NSString *tok) {
        if (!tok.length) { completion(nil); return; }
        NSData *data = LTDataFromBase64UrlString(tok);
        if (!data.length) data = LTBase64DecodeString(tok);
        LTLog(@"POT mint tokenLen=%lu bytes=%lu for %@", (unsigned long)tok.length, (unsigned long)data.length, videoId);
        completion(data.length ? data : nil);
    }];
}

- (void)mintPOTStringForVideoId:(NSString *)videoId completion:(void (^)(NSString *))completion {
    if (!completion) completion = ^(NSString *s) {};
    if (![[self class] isSupported] || videoId.length == 0) { completion(nil); return; }
    __unsafe_unretained LTPOToken *ws = self;
    [self ensureMinterWithCompletion:^(BOOL ok) {
        LTPOToken *ss = ws;
        if (!ss || !ok) { completion(nil); return; }
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSString *tok = [ss tokenStringForBinding:videoId];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(tok.length ? tok : nil); });
        });
    }];
}

- (NSData *)mintPOTForVideoIdSync:(NSString *)videoId {
    if (![[self class] isSupported]) return nil;
    __block NSData *result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [self mintPOTForVideoId:videoId completion:^(NSData *token) {
        result = token;
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_SEC)));
    return result;
}

- (NSString *)mintPOTStringForVideoIdSync:(NSString *)videoId {
    if (![[self class] isSupported]) return nil;
    __block NSString *result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [self mintPOTStringForVideoId:videoId completion:^(NSString *token) {
        result = token;
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_SEC)));
    return result;
}


static NSString *const kLTURLPolyfill =
    @"(function(){ if (typeof URL !== 'undefined' && typeof URLSearchParams !== 'undefined') return;"
    "function mkURL(u){ this._p=[]; var s=String(u); var qi=s.indexOf('?'); this._base = qi>=0 ? s.slice(0,qi) : s;"
    " var self=this; this.searchParams={ get:function(k){for(var i=0;i<self._p.length;i++)if(self._p[i][0]===k)return self._p[i][1];return null;},"
    " set:function(k,v){var f=false;for(var i=0;i<self._p.length;i++)if(self._p[i][0]===k){self._p[i][1]=String(v);f=true;}if(!f)self._p.push([k,String(v)]);},"
    " has:function(k){return this.get(k)!==null;}, append:function(k,v){self._p.push([k,String(v)]);},"
    " delete:function(k){self._p=self._p.filter(function(p){return p[0]!==k;});},"
    " toString:function(){return self._p.map(function(p){return encodeURIComponent(p[0])+'='+encodeURIComponent(p[1]);}).join('&');} };"
    " if(qi>=0){ var q=s.slice(qi+1); var pairs=q.split('&'); for(var i=0;i<pairs.length;i++){ if(!pairs[i])continue; var eq=pairs[i].indexOf('='); var k=eq<0?pairs[i]:pairs[i].slice(0,eq); var v=eq<0?'':pairs[i].slice(eq+1); try{k=decodeURIComponent(k);v=decodeURIComponent(v);}catch(e){} this._p.push([k,v]); } } }"
    " mkURL.prototype.set=function(k,v){this.searchParams.set(k,v);}; mkURL.prototype.get=function(k){return this.searchParams.get(k);};"
    " mkURL.prototype.toString=function(){var q=this.searchParams.toString(); return q?this._base+'?'+q:this._base;};"
    " if (typeof URL==='undefined') window.URL=mkURL;"
    " if (typeof URLSearchParams==='undefined') window.URLSearchParams=function(init){ var u=new mkURL('https://x/?'+(init||'')); return u.searchParams; };"
    "})()";

#pragma mark - QuickJS engine (n solver)

#if LT_HAS_QUICKJS
- (BOOL)ensureQjsEngine {
    if (_qjsCtx) return YES;
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) return NO;
    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) { JS_FreeRuntime(rt); return NO; }
    JS_SetMaxStackSize(rt, 32 * 1024 * 1024);
    _qjsRt = rt;
    _qjsCtx = ctx;
    return YES;
}

- (NSString *)qjsEval:(NSString *)js {
    JSContext *ctx = (JSContext *)_qjsCtx;
    if (!ctx || !js) return nil;
    JSValue v = JS_Eval(ctx, [js UTF8String], [js lengthOfBytesUsingEncoding:NSUTF8StringEncoding], "<eval>", JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(v)) {
        JSValue ex = JS_GetException(ctx);
        const char *s = JS_ToCString(ctx, ex);
        LTLog(@"QJS eval exception: %s", s ? s : "?");
        if (s) JS_FreeCString(ctx, s);
        JS_FreeValue(ctx, ex);
        return nil;
    }
    if (JS_IsUndefined(v) || JS_IsNull(v)) { JS_FreeValue(ctx, v); return nil; }
    const char *s = JS_ToCString(ctx, v);
    NSString *r = s ? [NSString stringWithUTF8String:s] : nil;
    if (s) JS_FreeCString(ctx, s);
    JS_FreeValue(ctx, v);
    return r;
}

- (void)_qjsEvalThread:(NSMutableDictionary *)box {
    @autoreleasepool {
        NSString *js = [box objectForKey:@"js"];
        NSString *r = [self qjsEval:js];
        if (r) [box setObject:r forKey:@"result"];
        [box setObject:@YES forKey:@"done"];
    }
}

- (NSString *)qjsEvalOnBigStack:(NSString *)js {
    NSMutableDictionary *box = [NSMutableDictionary dictionary];
    if (js) [box setObject:js forKey:@"js"];
    NSThread *t = [[NSThread alloc] initWithTarget:self selector:@selector(_qjsEvalThread:) object:box];
    [t setStackSize:4 * 1024 * 1024];
    [t start];
    while (![box objectForKey:@"done"]) {
        [NSThread sleepForTimeInterval:0.01];
    }
    return [box objectForKey:@"result"];
}

- (NSString *)qjsLoadBundleJs:(NSString *)name {
    NSString *path = [[NSBundle mainBundle] pathForResource:name ofType:@"js"];
    if (!path.length) return nil;
    NSError *err = nil;
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&err];
    if (!s.length) LTLog(@"POT QJS failed to load %@: %@", name, err);
    return s;
}
#endif

#if LT_HAS_QUICKJS
- (BOOL)installNFunctionQjs:(NSString *)js {
    NSString *env = [self qjsLoadBundleJs:@"nsig-env"];
    NSString *solver = [self qjsLoadBundleJs:@"nsig"];
    if (!env.length || !solver.length) {
        LTLog(@"POT QJS missing nsig resources env=%lu solver=%lu", (unsigned long)env.length, (unsigned long)solver.length);
        return NO;
    }
    // Minimal console/ytcfg stubs the modern player expects during boot.
    [self qjsEval:@"var g=Function('return this')(); if(typeof globalThis==='undefined') g.globalThis=g; if(typeof console==='undefined') g.console={log:function(){},warn:function(){},error:function(){},info:function(){},debug:function(){}}; if(typeof ytcfg==='undefined') g.ytcfg={data_:{EXPERIMENT_FLAGS:{}},get:function(k,d){if(this.data_&&k in this.data_)return this.data_[k]; if(k==='EXPERIMENT_FLAGS') return this.data_.EXPERIMENT_FLAGS||{}; return d;},set:function(k,v){this.data_=this.data_||{};this.data_[k]=v;}}; if(typeof yt==='undefined') g.yt={config_:{},player:{}}; if(typeof window!=='undefined'){window.ytcfg=g.ytcfg; window.yt=g.yt; window.yterr=window.yterr||function(){}; }"]; 
    [self qjsEval:env];
    [self qjsEval:kLTURLPolyfill];
    [self qjsEval:solver];
    // Pass player JS via a global in chunks (3MB string literal is unsafe).
    [self qjsEval:@"var __ltPlayerJs = ''; var __ltBoot = null;"];
    NSUInteger chunkSize = 200000;
    for (NSUInteger off = 0; off < js.length; off += chunkSize) {
        NSUInteger len = MIN(chunkSize, js.length - off);
        NSString *piece = [js substringWithRange:NSMakeRange(off, len)];
        NSString *assign = [NSString stringWithFormat:@"__ltPlayerJs += %@;", [self jsStringLiteral:piece]];
        [self qjsEval:assign];
    }
    NSString *boot = [self qjsEval:@"(function(){ try { __ltBoot = YTSolver.boot(__ltPlayerJs); return String(__ltBoot||''); } catch(e) { return 'boot-exception:'+String(e); } })()"];
    LTLog(@"POT QJS nsig boot=%@", boot);
    [self qjsEval:@"__ltPlayerJs = null;"]; // free big source from JS heap
    if (![boot hasPrefix:@"ok"]) {
        NSString *notes = [self qjsEval:@"(function(){ try { return (YTSolver.notes||[]).join('|').slice(0,800); } catch(e){ return ''; } })()"];
        if (notes.length) LTLog(@"POT QJS nsig notes=%@", notes);
        // Debug: reproduce first candidate to capture stack.
        NSString *dbg = [self qjsEval:@"(function(){ try { var names=(typeof YTSolver!=='undefined'&&YTSolver._lastNames)||[]; return 'no-names'; } catch(e){ return String(e); } })()"];
        // Try to manually run candidates with stack capture
        NSString *stack = [self qjsEval:@"(function(){ try {"
            "var g=Function('return this')();"
            "var cands=g.__ytCands?g.__ytCands():[];"
            "if(!cands.length) return 'no-cands';"
            "var f=cands[0];"
            "try { f('https://www.youtube.com/watch?v=yt-dlp-wins','s','sig'); return 'called-ok'; }"
            "catch(e){ return String(e)+'\\n'+String(e&&e.stack||''); }"
            "} catch(e){ return 'outer:'+String(e); } })()"];
        LTLog(@"POT QJS n debug stack=%@", stack);
        (void)dbg;
        return NO;
    }
    NSString *probe = [self qjsEval:@"(function(){ try { var r = (typeof YTn==='function') ? YTn('DhpWuaCJRFiGbHK') : ''; return (r && r !== 'DhpWuaCJRFiGbHK') ? ('ok:'+r) : ('bad:'+String(r)); } catch(e) { return 'probe-exception:'+String(e); } })()"];
    LTLog(@"POT QJS n solver probe=%@", probe);
    return [probe hasPrefix:@"ok:"];
}
#endif

- (BOOL)installNFunctionFromBaseJs:(NSString *)js {
#if LT_HAS_QUICKJS
    if ([self ensureQjsEngine]) {
        BOOL ok = [self installNFunctionQjs:js];
        if (ok) {
            _nEngineQjs = YES;
            return YES;
        }
        LTLog(@"POT QJS n install failed, falling back to WebView");
    }
#endif
    return [self installNFunctionWebView:js];
}

- (BOOL)installNFunctionWebView:(NSString *)js {
    // WebView fallback not used when QuickJS is available.
    (void)js;
    return NO;
}
- (NSString *)decipherSignatureSync:(NSString *)sig {
    if (sig.length == 0) return nil;
    if ([[self class] isSupported] == NO) return nil;
#if LT_HAS_QUICKJS
    if (_nReady && !_nFailed && _nEngineQjs) {
        NSString *sjs = [self jsStringLiteral:sig];
        NSString *call = [NSString stringWithFormat:@"(function(){ try { var r=(typeof YTsig==='function')?YTsig(%@):((typeof YTSolver!=='undefined'&&YTSolver.sig)?YTSolver.sig(%@):''); return (typeof r==='string')?r:''; } catch(e){ return ''; } })()", sjs, sjs];
        __block NSString *out = nil;
        @synchronized (self) { out = [self qjsEvalOnBigStack:call]; }
        if (out.length > 0 && ![out isEqualToString:sig]) return out;
    }
#endif
    return nil;
}

- (NSString *)_transformUrlOnMain:(NSString *)url nValue:(NSString *)value prefix:(NSString *)prefix {
    NSString *njs = [self jsStringLiteral:value];
    __block NSString *fixed = nil;
#if LT_HAS_QUICKJS
    if (_nEngineQjs) {
        NSString *qjsCall = [NSString stringWithFormat:
            @"(function(){ try { var r = (typeof YTn==='function') ? YTn(%@) : ''; return (typeof r==='string')?r:''; } catch(e){ return ''; } })()",
            njs];
        @synchronized (self) {
            fixed = [self qjsEvalOnBigStack:qjsCall];
        }
    }
#endif
    if (!fixed) {
        NSString *js = [NSString stringWithFormat:
            @"(function(){try{return window.__ytTransform ? String(window.__ytTransform(%@)) : '';}catch(e){return '';}})()",
            njs];
        fixed = [self evalJS:js];
    }
    if (fixed.length && ![fixed isEqualToString:value]) {
        LTLog(@"POT n transformed %@ -> %@", value, fixed);
        return [url stringByReplacingOccurrencesOfString:
                [NSString stringWithFormat:@"%@%@", prefix, value]
                                           withString:
                [NSString stringWithFormat:@"%@%@", prefix, fixed]];
    }
    LTLog(@"POT n transform produced no change (ready=%d qjs=%d) n=%@", _nReady, _nEngineQjs, value);
    return url;
}

- (NSString *)transformUrlSync:(NSString *)url {
    if (!url.length) return url;
    NSRange m = [url rangeOfString:@"&n="];
    NSString *prefix = @"&n=";
    if (m.location == NSNotFound) {
        m = [url rangeOfString:@"?n="];
        prefix = @"?n=";
    }
    if (m.location == NSNotFound) {
        LTLog(@"POT n transform: no n param in URL host=%@", [[NSURL URLWithString:url] host] ?: @"?");
        return url;
    }
    NSString *tail = [url substringFromIndex:m.location + prefix.length];
    NSRange stop = [tail rangeOfString:@"&"];
    NSString *value = (stop.location == NSNotFound) ? tail : [tail substringToIndex:stop.location];
    if (!value.length) return url;

    // Fast path: QJS n-solver already ready. Run on a background thread to
    // avoid iOS main-thread stack limits (QuickJS uses C stack).
    if (_nReady && !_nFailed) {
        if ([NSThread isMainThread]) {
            __block NSString *r = nil;
            dispatch_sync(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                r = [self _transformUrlOnMain:url nValue:value prefix:prefix];
            });
            return r.length ? r : url;
        }
        return [self _transformUrlOnMain:url nValue:value prefix:prefix];
    }
    if (_nFailed) return url;
    if ([NSThread isMainThread]) {
        // Not ready on main thread: kick off async prep and return original.
        [self ensureNReadyWithCompletion:^(BOOL ok) { (void)ok; }];
        return url;
    }

    __block NSString *result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [self ensureNReadyWithCompletion:^(BOOL ok) {
        if (ok) {
            result = [self _transformUrlOnMain:url nValue:value prefix:prefix];
        } else {
            result = url;
        }
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20.0 * NSEC_PER_SEC)));
    return result.length ? result : url;
}

@end
