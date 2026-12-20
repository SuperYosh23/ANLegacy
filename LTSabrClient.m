#import "LTSabrClient.h"
#import "YTProto.h"
#import "LTYouTubeAuth.h"
#import "LTLog.h"
#import <unistd.h>

// Minimal SABR client: single-format VOD audio download via UMP parts.
// Protocol shape follows googlevideo (LuanRT) SabrStream, validated against
// the live server from Node before porting.

static void LTAppendVarint(NSMutableData *d, uint64_t v) {
    do {
        uint8_t b = (uint8_t)(v & 127);
        v >>= 7;
        if (v) b |= 128;
        [d appendBytes:&b length:1];
    } while (v);
}
static void LTAppendTag(NSMutableData *d, NSUInteger field, NSUInteger wire) {
    LTAppendVarint(d, ((uint64_t)field << 3) | wire);
}
static void LTAppendLenField(NSMutableData *d, NSUInteger field, NSData *bytes) {
    LTAppendTag(d, field, 2);
    LTAppendVarint(d, bytes.length);
    [d appendData:bytes];
}
static void LTAppendVarField(NSMutableData *d, NSUInteger field, uint64_t v) {
    LTAppendTag(d, field, 0);
    LTAppendVarint(d, v);
}
static void LTAppendStringField(NSMutableData *d, NSUInteger field, NSString *s) {
    NSData *b = [s dataUsingEncoding:NSUTF8StringEncoding];
    LTAppendLenField(d, field, b ?: [NSData data]);
}


// --- decoding cursor ---
typedef struct {
    const uint8_t *p;
    const uint8_t *end;
} LTCursor;

static BOOL LTReadVarint(LTCursor *c, uint64_t *out) {
    uint64_t result = 0;
    int shift = 0;
    while (c->p < c->end) {
        uint8_t b = *c->p++;
        result |= (uint64_t)(b & 127) << shift;
        if (!(b & 128)) { *out = result; return YES; }
        shift += 7;
        if (shift > 63) return NO;
    }
    return NO;
}
// UMP part framing uses QUIC-style varints (leading-bits length), NOT
// protobuf LEB128: 1B <128 value; 2B (b1&0x3f)|(b2<<6); 3B (b1&0x1f)|(b2<<5)|(b3<<13);
// 4B (b1&0x0f)|(b2<<4)|(b3<<12)|(b4<<20); 5B marker + LE uint32.
static BOOL LTReadUMPVarint(LTCursor *c, uint64_t *out) {
    if (c->p >= c->end) return NO;
    uint8_t b1 = *c->p;
    if (b1 < 128) {
        *out = b1;
        c->p += 1;
        return YES;
    } else if (b1 < 192) {
        if (c->end - c->p < 2) return NO;
        uint8_t b2 = c->p[1];
        *out = (b1 & 0x3f) | ((uint64_t)b2 << 6);
        c->p += 2;
        return YES;
    } else if (b1 < 224) {
        if (c->end - c->p < 3) return NO;
        *out = (b1 & 0x1f) | ((uint64_t)c->p[1] << 5) | ((uint64_t)c->p[2] << 13);
        c->p += 3;
        return YES;
    } else if (b1 < 240) {
        if (c->end - c->p < 4) return NO;
        *out = (b1 & 0x0f) | ((uint64_t)c->p[1] << 4) | ((uint64_t)c->p[2] << 12) | ((uint64_t)c->p[3] << 20);
        c->p += 4;
        return YES;
    } else {
        if (c->end - c->p < 5) return NO;
        const uint8_t *q = c->p + 1;
        *out = (uint64_t)q[0] | ((uint64_t)q[1] << 8) | ((uint64_t)q[2] << 16) | ((uint64_t)q[3] << 24);
        c->p += 5;
        return YES;
    }
}
static BOOL LTReadTag(LTCursor *c, NSUInteger *field, NSUInteger *wire) {
    uint64_t t;
    if (!LTReadVarint(c, &t)) return NO;
    *field = (NSUInteger)(t >> 3);
    *wire = (NSUInteger)(t & 7);
    return YES;
}
static BOOL LTReadBytes(LTCursor *c, NSData **out) {
    uint64_t len;
    if (!LTReadVarint(c, &len)) return NO;
    if ((uint64_t)(c->end - c->p) < len) return NO;
    *out = [NSData dataWithBytes:c->p length:(NSUInteger)len];
    c->p += len;
    return YES;
}
// Advances past one field value. Returns the varint value for wire 0.
static BOOL LTSkipValue(LTCursor *c, NSUInteger wire, uint64_t *varOut, NSData **bytesOut) {
    if (wire == 0) return LTReadVarint(c, varOut);
    if (wire == 2) return LTReadBytes(c, bytesOut);
    if (wire == 5) { if (c->end - c->p < 4) return NO; c->p += 4; return YES; }
    if (wire == 1) { if (c->end - c->p < 8) return NO; c->p += 8; return YES; }
    return NO;
}

// Minimal MP4 box walking for tfdt (segment start) and mdhd timescale.
// VR segment headers carry no start/duration, so exact segment times come
// from the fragments themselves (this is what Troubadour does).
static uint32_t LTReadU32BE(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}
static uint64_t LTReadU64BE(const uint8_t *p) {
    return ((uint64_t)LTReadU32BE(p) << 32) | LTReadU32BE(p + 4);
}
// Finds first box of type boxType inside [start,end) at this level. Returns
// payload range via out params; box size 1 => 64-bit size, 0 => to end.
static BOOL LTFindBox(const uint8_t *start, const uint8_t *end, const char *boxType,
                      const uint8_t **payloadOut, NSUInteger *payloadLenOut) {
    const uint8_t *p = start;
    while ((NSUInteger)(end - p) >= 8) {
        uint32_t size32 = LTReadU32BE(p);
        const uint8_t *payload = p + 8;
        uint64_t size = size32;
        if (size32 == 1) {
            if ((NSUInteger)(end - p) < 16) return NO;
            size = LTReadU64BE(p + 8);
            payload = p + 16;
        } else if (size32 == 0) {
            size = (uint64_t)(end - p);
        }
        if (size < (uint64_t)(payload - p)) return NO;
        if (p + size > end) size = (uint64_t)(end - p);
        if (memcmp(p + 4, boxType, 4) == 0) {
            *payloadOut = payload;
            *payloadLenOut = (NSUInteger)(p + size - payload);
            return YES;
        }
        if (size == 0) break;
        p += size;
    }
    return NO;
}
// mdhd timescale from init segment (first trak). Returns 0 when not found.
static uint32_t LTInitTimescale(NSData *initData) {
    if (!initData.length) return 0;
    const uint8_t *base = (const uint8_t *)[initData bytes];
    const uint8_t *end = base + initData.length;
    const uint8_t *moov = NULL; NSUInteger moovLen = 0;
    if (!LTFindBox(base, end, "moov", &moov, &moovLen)) return 0;
    const uint8_t *trak = NULL; NSUInteger trakLen = 0;
    if (!LTFindBox(moov, moov + moovLen, "trak", &trak, &trakLen)) return 0;
    const uint8_t *mdia = NULL; NSUInteger mdiaLen = 0;
    if (!LTFindBox(trak, trak + trakLen, "mdia", &mdia, &mdiaLen)) return 0;
    const uint8_t *mdhd = NULL; NSUInteger mdhdLen = 0;
    if (!LTFindBox(mdia, mdia + mdiaLen, "mdhd", &mdhd, &mdhdLen) || mdhdLen < 12) return 0;
    uint8_t version = mdhd[0];
    if (version == 1) {
        if (mdhdLen < 24) return 0;
        return LTReadU32BE(mdhd + 20);
    }
    return LTReadU32BE(mdhd + 12);
}
// tfdt decode time (ticks) from a media segment. Returns NO when absent.
static BOOL LTTfdtTicks(NSData *segment, uint64_t *ticksOut) {
    if (!segment.length) return NO;
    const uint8_t *base = (const uint8_t *)[segment bytes];
    const uint8_t *end = base + segment.length;
    const uint8_t *moof = NULL; NSUInteger moofLen = 0;
    if (!LTFindBox(base, end, "moof", &moof, &moofLen)) return NO;
    const uint8_t *traf = NULL; NSUInteger trafLen = 0;
    if (!LTFindBox(moof, moof + moofLen, "traf", &traf, &trafLen)) return NO;
    const uint8_t *tfdt = NULL; NSUInteger tfdtLen = 0;
    if (!LTFindBox(traf, traf + trafLen, "tfdt", &tfdt, &tfdtLen) || tfdtLen < 4) return NO;
    uint8_t version = tfdt[0];
    if (version == 1) {
        if (tfdtLen < 12) return NO;
        *ticksOut = LTReadU64BE(tfdt + 4);
    } else {
        if (tfdtLen < 8) return NO;
        *ticksOut = LTReadU32BE(tfdt + 4);
    }
    return YES;
}

static NSData *LTEncodeFormatId(NSInteger itag, NSString *lastModified, NSString *xtags) {
    NSMutableData *d = [NSMutableData data];
    LTAppendVarField(d, 1, (uint64_t)itag);
    if (lastModified.length) {
        LTAppendVarField(d, 2, strtoull([lastModified UTF8String], NULL, 10));
    }
    if (xtags.length) LTAppendStringField(d, 3, xtags);
    return d;
}

@interface LTSabrClient () {
    NSData *_poToken;
    NSData *_playbackCookie;
    NSMutableDictionary *_sabrContexts; // NSNumber(type) -> NSData(value)
    NSMutableSet *_activeContextTypes;
    BOOL _initialized;
    NSInteger _endSegmentNum;
    NSInteger _endTimeMs;
    NSData *_initData;
    NSMutableDictionary *_segments; // NSNumber(segNum) -> NSMutableData
    NSMutableDictionary *_pending;  // NSNumber(headerId) -> NSMutableDictionary
    NSInteger _totalDurationMs;
    NSInteger _nextSegmentToAppend;
    NSMutableData *_fileData;
    NSInteger _requestNumber;
    NSDate *_startDate;
    BOOL _toldFormats;
    NSString *_cpnNonce;
    uint32_t _initTimescale;
    NSInteger _lastSegStartMs;
    NSInteger _prevSegStartMs;
}
@end


static NSString *LTBase64EncodeData(NSData *data) {
    if (!data.length) return nil;
    static const char table[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    const unsigned char *bytes = (const unsigned char *)[data bytes];
    NSUInteger len = [data length];
    NSMutableString *out = [NSMutableString stringWithCapacity:((len + 2) / 3) * 4];
    for (NSUInteger i = 0; i < len; i += 3) {
        unsigned long n = ((unsigned long)bytes[i] << 16);
        n |= (i + 1 < len) ? ((unsigned long)bytes[i + 1] << 8) : 0;
        n |= (i + 2 < len) ? (unsigned long)bytes[i + 2] : 0;
        [out appendFormat:@"%c", table[(n >> 18) & 63]];
        [out appendFormat:@"%c", table[(n >> 12) & 63]];
        [out appendFormat:@"%c", (i + 1 < len) ? table[(n >> 6) & 63] : '='];
        [out appendFormat:@"%c", (i + 2 < len) ? table[n & 63] : '='];
    }
    return out;
}

__attribute__((unused)) static NSString *LTBase64UrlFromData(NSData *data) {
    if (!data.length) return nil;
    NSString *b64 = LTBase64EncodeData(data);
    if (!b64.length) return nil;
    b64 = [b64 stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    b64 = [b64 stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    b64 = [b64 stringByReplacingOccurrencesOfString:@"=" withString:@""];
    return b64;
}
@implementation LTSabrClient

- (NSData *)encodeBufferedRange {
    if (_segments.count == 0) return nil;
    NSInteger endSeg = 0;
    for (NSNumber *n in _segments) if ([n integerValue] > endSeg) endSeg = [n integerValue];
    YTProtoWriter *d = [YTProtoWriter writer];
    [d putData:LTEncodeFormatId(self.audioItag, self.audioLastModified, self.audioXtags) field:1];
    if (_totalDurationMs) [d putVarint:(uint64_t)_totalDurationMs field:3];
    [d putVarint:1 field:4];
    [d putVarint:(uint64_t)endSeg field:5];
    YTProtoWriter *tr = [YTProtoWriter writer];
    [tr putVarint:(uint64_t)_totalDurationMs field:2];
    [tr putVarint:1000 field:3];
    [d putMessage:tr field:6];
    return [d data];
}

- (NSData *)encodeStreamerContext {
    YTProtoWriter *d = [YTProtoWriter writer];
    YTProtoWriter *ci = [YTProtoWriter writer];
    BOOL fullInfo = self.sabrDeviceMake.length > 0;
    if (fullInfo) [ci putString:@"en_US" field:1];
    if (self.sabrDeviceMake.length) [ci putString:self.sabrDeviceMake field:12];
    if (self.sabrDeviceModel.length) [ci putString:self.sabrDeviceModel field:13];
    [ci putVarint:(uint64_t)(self.sabrClientName ? self.sabrClientName : 1) field:16];
    [ci putString:self.sabrClientVersion.length ? self.sabrClientVersion : (self.clientVersion ?: @"2.20241112.00.00") field:17];
    if (self.sabrOsName.length) [ci putString:self.sabrOsName field:18];
    if (self.sabrOsVersion.length) [ci putString:self.sabrOsVersion field:19];
    [d putMessage:ci field:1];
    if (_poToken.length) [d putData:_poToken field:2];
    if (_playbackCookie) [d putData:_playbackCookie field:3];
    {
        YTProtoWriter *inner = [YTProtoWriter writer];
        [inner putVarint:5 field:1];
        YTProtoWriter *four = [YTProtoWriter writer];
        [four putMessage:inner field:3];
        [d putMessage:four field:4];
    }
    NSMutableArray *unsent = [NSMutableArray array];
    for (NSNumber *type in _sabrContexts) {
        NSData *value = [_sabrContexts objectForKey:type];
        if ([_activeContextTypes containsObject:type]) {
            YTProtoWriter *sc = [YTProtoWriter writer];
            [sc putVarint:[type unsignedLongLongValue] field:1];
            [sc putData:value field:2];
            [d putMessage:sc field:5];
        } else {
            [unsent addObject:type];
        }
    }
    for (NSNumber *type in unsent) [d putVarint:[type unsignedLongLongValue] field:6];
    return [d data];
}

- (NSData *)encodeRequestWithElapsedMs:(NSInteger)elapsedMs {
    // Built with YTProtoWriter to match Troubadour's request encoding.
    YTProtoWriter *state = [YTProtoWriter writer];
    int64_t playerMs = 0; // VOD start

    [state putVarint:1280 field:18];
    [state putVarint:720 field:19];
    [state putVarint:720 field:21];

    // VOD (Troubadour-style): do not send live-only session fields 13/16/23/29/36.
    [state putVarint:(uint64_t)playerMs field:28];
    [state putVarint:1 field:34];

    YTProtoWriter *videoCap = [YTProtoWriter writer];
    [videoCap putVarint:2 field:1];
    [videoCap putVarint:1 field:2];
    [videoCap putVarint:1280 field:3];
    [videoCap putVarint:720 field:4];
    [videoCap putVarint:30 field:11];
    [videoCap putVarint:0 field:12];
    [videoCap putVarint:0 field:15];
    YTProtoWriter *audioCap = [YTProtoWriter writer];
    [audioCap putVarint:1 field:1];
    [audioCap putVarint:2 field:2];
    [audioCap putVarint:0 field:6];
    YTProtoWriter *caps = [YTProtoWriter writer];
    [caps putMessage:videoCap field:1];
    [caps putMessage:audioCap field:2];
    [caps putVarint:249 field:4];
    [caps putVarint:350 field:4];
    [caps putVarint:278 field:4];
    [caps putVarint:3 field:5];
    [state putMessage:caps field:38];

    [state putVarint:3 field:40];
    [state putVarint:1 field:44];
    [state putVarint:0 field:46];
    [state putVarint:1 field:56];
    [state putBool:NO field:58];
    [state putVarint:720 field:59];
    [state putVarint:1 field:60];
    [state putVarint:0 field:62];
    [state putVarint:(uint64_t)25000000 field:64];

    YTProtoWriter *quality = [YTProtoWriter writer];
    [quality putVarint:0 field:1];
    [quality putVarint:720 field:2];
    [quality putVarint:0 field:3];
    [quality putVarint:0 field:4];
    [quality putVarint:0 field:5];
    [quality putVarint:0 field:6];
    [state putMessage:quality field:72];
    [state putVarint:2 field:73];
    [state putBool:NO field:76];
    static const uint8_t flags[18] = {
        0x0a,0x04,0x08,0x01,0x10,0x00, 0x0a,0x04,0x08,0x02,0x10,0x00,
        0x0a,0x04,0x08,0x02,0x10,0x01 };
    [state putData:[NSData dataWithBytes:flags length:sizeof(flags)] field:79];
    if (_requestNumber == 0) {
        [state putVarint:1 field:80];
    }

    YTProtoWriter *request = [YTProtoWriter writer];
    [request putMessage:state field:1];

    NSData *br = [self encodeBufferedRange];
    if (br) [request putData:br field:3];
    if (self.ustreamerConfig.length) [request putData:self.ustreamerConfig field:5];

    BOOL tellFormats = !_toldFormats;
    _toldFormats = YES;
    if (tellFormats) {
        NSArray *audios = self.audioFormats;
        if ([audios isKindOfClass:[NSArray class]] && audios.count > 0) {
            for (NSDictionary *f in audios) {
                NSInteger itag = [[f objectForKey:@"itag"] integerValue];
                NSString *lm = [f objectForKey:@"lastModified"]; if (![lm isKindOfClass:[NSString class]]) lm = @"";
                NSString *xt = [f objectForKey:@"xtags"]; if (![xt isKindOfClass:[NSString class]]) xt = @"";
                if (itag > 0) [request putData:LTEncodeFormatId(itag, lm, xt) field:16];
            }
        } else {
            [request putData:LTEncodeFormatId(self.audioItag, self.audioLastModified, self.audioXtags) field:16];
        }
        NSArray *videos = self.videoFormats;
        if ([videos isKindOfClass:[NSArray class]]) {
            for (NSDictionary *f in videos) {
                NSInteger itag = [[f objectForKey:@"itag"] integerValue];
                NSString *lm = [f objectForKey:@"lastModified"]; if (![lm isKindOfClass:[NSString class]]) lm = @"";
                NSString *xt = [f objectForKey:@"xtags"]; if (![xt isKindOfClass:[NSString class]]) xt = @"";
                if (itag > 0) [request putData:LTEncodeFormatId(itag, lm, xt) field:17];
            }
        }
    }

    [request putData:[self encodeStreamerContext] field:19];
    return [request data];
}

- (NSError *)sabrErrorWithMessage:(NSString *)msg code:(NSInteger)code {
    return [NSError errorWithDomain:@"LTSabrErrorDomain" code:code userInfo:@{NSLocalizedDescriptionKey: msg ?: @"SABR download failed"}];
}

- (BOOL)downloadAudioToFile:(NSString *)path error:(NSError **)error {
    _sabrContexts = [NSMutableDictionary dictionary];
    _activeContextTypes = [NSMutableSet set];
    _segments = [NSMutableDictionary dictionary];
    _pending = [NSMutableDictionary dictionary];
    _fileData = [NSMutableData data];
    _initData = nil;
    _totalDurationMs = 0;
    _endSegmentNum = -1;
    _initialized = NO;
    _nextSegmentToAppend = 1;
    _requestNumber = 0;
    _toldFormats = NO;
    _cpnNonce = nil;
    _initTimescale = 0;
    _lastSegStartMs = -1;
    _prevSegStartMs = -1;
    _poToken = nil;
    if (self.poTokenProvider) _poToken = self.poTokenProvider();
    if (self.urlFixBlock && self.serverAbrStreamingUrl.length) {
        NSString *fixed = self.urlFixBlock(self.serverAbrStreamingUrl);
        if (fixed.length) self.serverAbrStreamingUrl = fixed;
    }
    // Session clock starts at the first request (after any initial token
    // mint): the reference client sends elapsedWallTimeMs=0 on request 1,
    // and nonzero elapsed there is rejected as malformed.
    _startDate = [NSDate date];

    NSInteger stallRounds = 0;
    NSInteger lastSegCount = 0;
    BOOL done = NO;
    NSError *failure = nil;

    while (!done) {
        if (self.cancelCheckBlock && self.cancelCheckBlock()) {
            failure = [self sabrErrorWithMessage:@"Cancelled" code:-999];
            break;
        }
        // First request must report elapsedWallTimeMs=0 (matches reference/Troubadour behavior).
        NSInteger elapsedMs = (_requestNumber == 0) ? 0 : (NSInteger)([[NSDate date] timeIntervalSinceDate:_startDate] * 1000);
        NSData *body = [self encodeRequestWithElapsedMs:elapsedMs];
        if (_requestNumber == 0) {
            // Debug aid: first request bytes for offline diffing vs reference.
            [body writeToFile:@"/tmp/lm_sabr_req1.bin" atomically:YES];
            LTLog(@"SABR req1 dumped %lu bytes poToken=%d url=%@", (unsigned long)body.length, _poToken.length > 0,
                  [[NSURL URLWithString:self.serverAbrStreamingUrl] host] ?: @"?");
        }

        NSString *urlString = self.serverAbrStreamingUrl;
        NSString *sep = [urlString rangeOfString:@"?"].location != NSNotFound ? @"&" : @"?";
        if (!_cpnNonce) {
            static NSString *const alphabet = @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
            NSMutableString *nonce = [NSMutableString stringWithCapacity:16];
            for (NSUInteger i = 0; i < 16; i++) {
                [nonce appendFormat:@"%C", [alphabet characterAtIndex:(arc4random() % 64)]];
            }
            _cpnNonce = [NSString stringWithString:nonce];
        }
        // Use the SABR stream client's version (must match the stream source).
        NSString *cver = self.sabrClientVersion.length ? self.sabrClientVersion : (self.clientVersion ?: @"2.20241112.00.00");
        NSString *reqUrlString = [NSString stringWithFormat:@"%@%@alr=yes&cpn=%@&cver=%@&rn=%ld",
                                  urlString, sep, _cpnNonce, cver, (long)_requestNumber];
        // POT is sent in the protobuf body (StreamerContext field 2), matching
        // Troubadour. Do NOT also append &pot= to URL; it can cause 403.
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:reqUrlString]
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:30.0];
        [req setHTTPMethod:@"POST"];
        // Match Troubadour/yt web SABR: no Content-Type, Accept */*
        [req setValue:@"*/*" forHTTPHeaderField:@"Accept"];
        [req setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
        NSString *ua = @"com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip";
        if (self.sabrClientName == 28) {
            ua = @"com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip";
        } else if (self.sabrClientName == 5) {
            ua = @"com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";
        } else if (self.sabrClientName == 1) {
            ua = @"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
        } else if (self.sabrClientName == 7 || self.sabrClientName == 85) {
            ua = @"Mozilla/5.0 (SMART-TV; LINUX; Tizen 5.0) AppleWebKit/537.36 (KHTML, like Gecko) Version/5.0 TV Safari/537.36";
        }
        [req setValue:ua forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"https://www.youtube.com" forHTTPHeaderField:@"Origin"];
        [req setValue:@"https://www.youtube.com/" forHTTPHeaderField:@"Referer"];
        [req setValue:@"stable" forHTTPHeaderField:@"X-Browser-Channel"];
        [req setValue:@"2026" forHTTPHeaderField:@"X-Browser-Year"];
        [req setValue:@"Copyright 2026 Google LLC. All Rights Reserved." forHTTPHeaderField:@"X-Browser-Copyright"];
        // No Authorization on googlevideo SABR POST (matches Troubadour).
        [req setHTTPShouldHandleCookies:NO];
        [req setHTTPBody:body];
        if (_requestNumber == 0) {
            LTLog(@"SABR POST url=%.220s", [reqUrlString UTF8String]);
            LTLog(@"SABR POST urlLen=%lu hasN=%d hasPot=%d hasRn=%d", (unsigned long)reqUrlString.length,
                  [reqUrlString rangeOfString:@"&n="].location != NSNotFound,
                  [reqUrlString rangeOfString:@"&pot="].location != NSNotFound,
                  [reqUrlString rangeOfString:@"&rn="].location != NSNotFound);
        }
        _requestNumber++;

        NSURLResponse *resp = nil;
        NSError *connErr = nil;
        NSData *respData = [NSURLConnection sendSynchronousRequest:req returningResponse:&resp error:&connErr];
        if (connErr || !respData) {
            failure = connErr ?: [self sabrErrorWithMessage:@"SABR request failed" code:0];
            break;
        }
        NSInteger status = 0;
        if ([resp isKindOfClass:[NSHTTPURLResponse class]]) status = [(NSHTTPURLResponse *)resp statusCode];
        if (_requestNumber <= 1 || (status < 200 || status >= 300)) {
            [respData writeToFile:@"/tmp/lm_sabr_resp.bin" atomically:YES];
            NSString *ct = [[(NSHTTPURLResponse *)resp allHeaderFields] objectForKey:@"Content-Type"] ?: @"?";
            NSMutableString *hex = [NSMutableString string];
            const uint8_t *rb = (const uint8_t *)[respData bytes];
            for (NSUInteger i = 0; i < MIN((NSUInteger)96, respData.length); i++) [hex appendFormat:@"%02x", rb[i]];
            LTLog(@"SABR resp status=%ld ct=%@ len=%lu head=%@", (long)status, ct, (unsigned long)respData.length, hex);
        }
        if (status < 200 || status >= 300) {
            failure = [self sabrErrorWithMessage:[NSString stringWithFormat:@"SABR HTTP %ld", (long)status] code:status];
            break;
        }

        NSInteger newBytes = [self processUMPData:respData error:&failure];
        if (failure) break;
        LTLog(@"SABR req=%ld bytes=%ld segs=%lu durMs=%ld", (long)_requestNumber, (long)respData.length,
              (unsigned long)_segments.count, (long)_totalDurationMs);
        if (self.progressBlock) self.progressBlock(_fileData.length, _totalDurationMs > 0 ? _fileData.length : 0);

        if (_initialized && _endSegmentNum > 0 && (NSInteger)_segments.count >= _endSegmentNum && _initData) {
            done = YES;
            break;
        }
        if (!done) {
            // Progress means new segments, not bytes: the server resends the
            // init segment every round while withholding media, and counting
            // those bytes as progress looped forever.
            NSInteger segCount = (NSInteger)_segments.count;
            if (segCount <= lastSegCount) {
                if (++stallRounds > 8) {
                    failure = [self sabrErrorWithMessage:@"SABR stalled (no progress)" code:-2];
                    break;
                }
            } else {
                stallRounds = 0;
            }
            lastSegCount = segCount;
            (void)newBytes;
        }
    }

    if (!failure && done) {
        // Assemble: init segment first, then media segments in order.
        NSMutableData *out = [NSMutableData data];
        if (_initData) [out appendData:_initData];
        for (NSInteger i = 1; i <= _endSegmentNum; i++) {
            NSData *seg = [_segments objectForKey:[NSNumber numberWithInteger:i]];
            if (!seg) {
                failure = [self sabrErrorWithMessage:[NSString stringWithFormat:@"Missing segment %ld", (long)i] code:-3];
                break;
            }
            [out appendData:seg];
        }
        if (!failure) {
            if (![out writeToFile:path atomically:YES]) {
                failure = [self sabrErrorWithMessage:@"Could not write SABR output file" code:-4];
            }
        }
    }
    if (failure && error) *error = failure;
    return failure == nil;
}

// Parses one UMP response body. Returns media bytes appended this round.
- (NSInteger)processUMPData:(NSData *)data error:(NSError **)error {
    // Onesie-wrapped responses (native-app SABR endpoints): outer parts are
    // ONESIE_HEADER (10) / ONESIE_DATA (11) transport; the inner UMP stream
    // is the concatenation of ONESIE_DATA payloads. Unwrap when present.
    {
        LTCursor probe;
        probe.p = (const uint8_t *)[data bytes];
        probe.end = probe.p + data.length;
        uint64_t t0 = 0, s0 = 0;
        if (LTReadUMPVarint(&probe, &t0) && LTReadUMPVarint(&probe, &s0) && (t0 == 10 || t0 == 11)) {
            NSMutableData *inner = [NSMutableData data];
            LTCursor c;
            c.p = (const uint8_t *)[data bytes];
            c.end = c.p + data.length;
            BOOL sawEncrypted = NO;
            while (c.p < c.end) {
                uint64_t type = 0, size = 0;
                if (!LTReadUMPVarint(&c, &type)) break;
                if (!LTReadUMPVarint(&c, &size)) break;
                if ((uint64_t)(c.end - c.p) < size) break;
                if (type == 11) {
                    [inner appendBytes:c.p length:(NSUInteger)size];
                } else if (type == 12) {
                    sawEncrypted = YES;
                }
                c.p += size;
            }
            LTLog(@"SABR onesie unwrap: inner=%lu encrypted=%d", (unsigned long)inner.length, sawEncrypted);
            if (sawEncrypted || inner.length == 0) return 0;
            return [self processUMPData:inner error:error];
        }
    }
    NSInteger newBytes = 0;
    NSInteger nInit = 0, nHeader = 0, nMedia = 0, nPolicy = 0, nSps = 0, nCtx = 0, nOther = 0;
    NSMutableDictionary *typeCounts = [NSMutableDictionary dictionary];
    LTCursor c;
    c.p = (const uint8_t *)[data bytes];
    c.end = c.p + data.length;
    while (c.p < c.end) {
        uint64_t type = 0, size = 0;
        if (!LTReadUMPVarint(&c, &type)) break;
        if (!LTReadUMPVarint(&c, &size)) break;
        if ((uint64_t)(c.end - c.p) < size) break;
        NSData *part = [data subdataWithRange:NSMakeRange((NSUInteger)(c.p - (const uint8_t *)[data bytes]), (NSUInteger)size)];
        c.p += size;
        NSNumber *tn = [NSNumber numberWithUnsignedLongLong:type];
        typeCounts[tn] = [NSNumber numberWithInteger:([typeCounts[tn] integerValue] + 1)];
        if (type == 42) nInit++;
        else if (type == 20) nHeader++;
        else if (type == 21) nMedia++;
        else if (type == 35) nPolicy++;
        else if (type == 58) nSps++;
        else if (type == 57 || type == 59) nCtx++;
        else nOther++;
        newBytes += [self handleUMPPartType:(NSUInteger)type data:part error:error];
        if (*error) break;
    }
    if (_requestNumber <= 2 || data.length < 10000) {
        NSMutableString *hist = [NSMutableString string];
        for (NSNumber *tn in [[typeCounts allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [hist appendFormat:@" %ld:%ld", (long)[tn integerValue], (long)[typeCounts[tn] integerValue]];
        }
        LTLog(@"SABR resp types:%@", hist);
    }
    LTLog(@"SABR parts init=%ld hdr=%ld media=%ld policy=%ld sps=%ld ctx=%ld other=%ld bytes=%ld",
          (long)nInit, (long)nHeader, (long)nMedia, (long)nPolicy, (long)nSps, (long)nCtx, (long)nOther, (long)newBytes);
    return newBytes;
}

- (NSInteger)handleUMPPartType:(NSUInteger)type data:(NSData *)part error:(NSError **)error {
    LTCursor c;
    c.p = (const uint8_t *)[part bytes];
    c.end = c.p + part.length;
    NSUInteger field, wire;
    uint64_t v;
    NSData *bytes = nil;
    switch (type) {
        case 20: { // MEDIA_HEADER
            NSMutableDictionary *h = [NSMutableDictionary dictionary];
            while (LTReadTag(&c, &field, &wire)) {
                if (!LTSkipValue(&c, wire, &v, &bytes)) break;
                if (wire == 0) {
                    if (field == 1) [h setObject:[NSNumber numberWithUnsignedLongLong:v] forKey:@"headerId"];
                    else if (field == 3) [h setObject:[NSNumber numberWithUnsignedLongLong:v] forKey:@"itag"];
                    else if (field == 8) [h setObject:[NSNumber numberWithBool:(v != 0)] forKey:@"isInit"];
                    else if (field == 9) [h setObject:[NSNumber numberWithUnsignedLongLong:v] forKey:@"segNum"];
                    else if (field == 11) [h setObject:[NSNumber numberWithUnsignedLongLong:v] forKey:@"startMs"];
                    else if (field == 12) [h setObject:[NSNumber numberWithUnsignedLongLong:v] forKey:@"durationMs"];
                    else if (field == 14) [h setObject:[NSNumber numberWithUnsignedLongLong:v] forKey:@"len"];
                }
            }
            NSNumber *hid = [h objectForKey:@"headerId"];
            if (hid) {
                [h setObject:[NSMutableArray array] forKey:@"chunks"];
                [_pending setObject:h forKey:hid];
                if (_requestNumber <= 3) {
                    LTLog(@"SABR hdr id=%@ itag=%@ init=%@ seg=%@ startMs=%@ durMs=%@ len=%@",
                          hid, [h objectForKey:@"itag"], [h objectForKey:@"isInit"], [h objectForKey:@"segNum"],
                          [h objectForKey:@"startMs"], [h objectForKey:@"durationMs"], [h objectForKey:@"len"]);
                }
            }
            return 0;
        }
        case 21: { // MEDIA: first byte headerId, rest data
            if (part.length < 1) return 0;
            const uint8_t *raw = (const uint8_t *)[part bytes];
            NSNumber *hid = [NSNumber numberWithUnsignedInt:raw[0]];
            NSMutableDictionary *seg = [_pending objectForKey:hid];
            if (seg) {
                NSData *chunk = [part subdataWithRange:NSMakeRange(1, part.length - 1)];
                [[seg objectForKey:@"chunks"] addObject:chunk];
                return (NSInteger)chunk.length;
            }
            return 0;
        }
        case 22: { // MEDIA_END: first byte headerId
            if (part.length < 1) return 0;
            const uint8_t *raw = (const uint8_t *)[part bytes];
            NSNumber *hid = [NSNumber numberWithUnsignedInt:raw[0]];
            NSMutableDictionary *seg = [_pending objectForKey:hid];
            if (seg) {
                NSMutableData *segData = [NSMutableData data];
                for (NSData *chunk in [seg objectForKey:@"chunks"]) [segData appendData:chunk];
                if ([[seg objectForKey:@"isInit"] boolValue]) {
                    if (!_initData) {
                        _initData = [NSData dataWithData:segData];
                        [_fileData appendData:segData];
                        _initTimescale = LTInitTimescale(_initData);
                    }
                } else {
                    NSInteger segNum = [[seg objectForKey:@"segNum"] integerValue];
                    if (segNum > 0) {
                        BOOL isNewSegment = [_segments objectForKey:[NSNumber numberWithInteger:segNum]] == nil;
                        [_segments setObject:[NSData dataWithData:segData] forKey:[NSNumber numberWithInteger:segNum]];
                        if (isNewSegment) {
                            // Exact segment start from the fragment's tfdt
                            // when available (VR headers omit durations, and
                            // averaging drifts playerTimeMs past the server
                            // edge, where it withholds everything). The
                            // player time tracks the end of the newest
                            // segment: its start plus the previous segment's
                            // span (or the format average for the first).
                            uint64_t ticks = 0;
                            NSInteger segStartMs = -1;
                            if (_initTimescale > 0 && LTTfdtTicks(segData, &ticks)) {
                                segStartMs = (NSInteger)(ticks * 1000 / _initTimescale);
                            }
                            if (segStartMs >= 0) {
                                NSInteger span = (_prevSegStartMs >= 0 && _lastSegStartMs > _prevSegStartMs)
                                    ? (_lastSegStartMs - _prevSegStartMs) : 0;
                                if (span <= 0 && _endSegmentNum > 0 && _endTimeMs > 0) {
                                    span = _endTimeMs / _endSegmentNum;
                                }
                                _prevSegStartMs = _lastSegStartMs;
                                _lastSegStartMs = segStartMs;
                                _totalDurationMs = segStartMs + span;
                            } else {
                                NSInteger durMs = [[seg objectForKey:@"durationMs"] integerValue];
                                if (durMs <= 0 && _endSegmentNum > 0 && _endTimeMs > 0) {
                                    durMs = _endTimeMs / _endSegmentNum;
                                }
                                _totalDurationMs += durMs;
                            }
                        }
                        // Append contiguously received segments to the running file.
                        while ([_segments objectForKey:[NSNumber numberWithInteger:_nextSegmentToAppend]]) {
                            [_fileData appendData:[_segments objectForKey:[NSNumber numberWithInteger:_nextSegmentToAppend]]];
                            _nextSegmentToAppend++;
                        }
                    }
                }
                [_pending removeObjectForKey:hid];
            }
            return 0;
        }
        case 35: { // NEXT_REQUEST_POLICY
            NSInteger backoffMs = 0;
            while (LTReadTag(&c, &field, &wire)) {
                if (!LTSkipValue(&c, wire, &v, &bytes)) break;
                if (field == 7 && wire == 2) _playbackCookie = bytes;
                else if (field == 4 && wire == 0) backoffMs = (NSInteger)v;
            }
            if (backoffMs > 0) {
                NSInteger sleepMs = backoffMs > 15000 ? 15000 : backoffMs;
                usleep((useconds_t)sleepMs * 1000);
            }
            return 0;
        }
        case 42: { // FORMAT_INITIALIZATION_METADATA
            NSInteger fidItag = -1;
            NSInteger endSeg = -1;
            NSInteger endTimeMs = -1;
            while (LTReadTag(&c, &field, &wire)) {
                if (field == 2 && wire == 2) {
                    NSData *fb = nil;
                    if (LTReadBytes(&c, &fb)) {
                        LTCursor fc; fc.p = (const uint8_t *)[fb bytes]; fc.end = fc.p + fb.length;
                        NSUInteger ff, fw; uint64_t fv; NSData *fbyt = nil;
                        while (LTReadTag(&fc, &ff, &fw)) {
                            if (!LTSkipValue(&fc, fw, &fv, &fbyt)) break;
                            if (ff == 1 && fw == 0) fidItag = (NSInteger)fv;
                        }
                    }
                } else if (field == 4 && wire == 0) {
                    if (LTReadVarint(&c, &v)) endSeg = (NSInteger)v;
                } else if (field == 3 && wire == 0) {
                    if (LTReadVarint(&c, &v)) endTimeMs = (NSInteger)v;
                } else {
                    if (!LTSkipValue(&c, wire, &v, &bytes)) break;
                }
            }
            if (fidItag == self.audioItag) {
                _initialized = YES;
                if (endSeg > 0) _endSegmentNum = endSeg;
                if (endTimeMs > 0) _endTimeMs = endTimeMs;
                LTLog(@"SABR FORMAT_INIT itag=%ld endSeg=%ld endTimeMs=%ld", (long)fidItag, (long)endSeg, (long)endTimeMs);
            }
            return 0;
        }
        case 43: { // SABR_REDIRECT
            while (LTReadTag(&c, &field, &wire)) {
                if (field == 1 && wire == 2) {
                    NSData *usb = nil;
                    if (LTReadBytes(&c, &usb)) {
                        self.serverAbrStreamingUrl = [[NSString alloc] initWithData:usb encoding:NSUTF8StringEncoding];
                    }
                } else if (!LTSkipValue(&c, wire, &v, &bytes)) break;
            }
            return 0;
        }
        case 44: { // SABR_ERROR
            NSString *etype = @"";
            NSInteger ecode = 0;
            while (LTReadTag(&c, &field, &wire)) {
                if (field == 1 && wire == 2) {
                    NSData *sb = nil;
                    if (LTReadBytes(&c, &sb)) etype = [[NSString alloc] initWithData:sb encoding:NSUTF8StringEncoding] ?: @"";
                } else if (field == 2 && wire == 0) {
                    if (LTReadVarint(&c, &v)) ecode = (NSInteger)v;
                } else if (!LTSkipValue(&c, wire, &v, &bytes)) break;
            }
            if (error) *error = [self sabrErrorWithMessage:[NSString stringWithFormat:@"SABR error %@ (%ld)", etype, (long)ecode] code:ecode];
            LTLog(@"SABR ERROR %@ code=%ld", etype, (long)ecode);
            return 0;
        }
        case 46: { // RELOAD_PLAYER_RESPONSE
            NSString *token = nil;
            while (LTReadTag(&c, &field, &wire)) {
                if (field == 1 && wire == 2) {
                    NSData *inner = nil;
                    if (LTReadBytes(&c, &inner)) {
                        LTCursor ic; ic.p = (const uint8_t *)[inner bytes]; ic.end = ic.p + inner.length;
                        NSUInteger inf, inw; uint64_t inv; NSData *inb = nil;
                        while (LTReadTag(&ic, &inf, &inw)) {
                            if (inf == 1 && inw == 2) {
                                NSData *tb = nil;
                                if (LTReadBytes(&ic, &tb)) token = [[NSString alloc] initWithData:tb encoding:NSUTF8StringEncoding];
                            } else if (!LTSkipValue(&ic, inw, &inv, &inb)) break;
                        }
                    }
                } else if (!LTSkipValue(&c, wire, &v, &bytes)) break;
            }
            if (self.reloadBlock && !self.reloadBlock(token ?: @"")) {
                if (error) *error = [self sabrErrorWithMessage:@"SABR reload failed" code:-5];
            }
            return 0;
        }
        case 57: { // SABR_CONTEXT_UPDATE
            NSInteger ctype = -1, wpolicy = 0;
            NSData *value = nil;
            BOOL sendDef = NO;
            while (LTReadTag(&c, &field, &wire)) {
                if (field == 1 && wire == 0) { if (LTReadVarint(&c, &v)) ctype = (NSInteger)v; }
                else if (field == 3 && wire == 2) { if (!LTReadBytes(&c, &value)) break; }
                else if (field == 4 && wire == 0) { if (LTReadVarint(&c, &v)) sendDef = (v != 0); }
                else if (field == 5 && wire == 0) { if (LTReadVarint(&c, &v)) wpolicy = (NSInteger)v; }
                else if (!LTSkipValue(&c, wire, &v, &bytes)) break;
            }
            if (ctype >= 0 && value.length) {
                NSNumber *key = [NSNumber numberWithInteger:ctype];
                if (!(wpolicy == 2 && [_sabrContexts objectForKey:key])) {
                    [_sabrContexts setObject:value forKey:key];
                    if (sendDef) [_activeContextTypes addObject:key];
                }
            }
            return 0;
        }
        case 58: { // STREAM_PROTECTION_STATUS
            NSInteger status = 0;
            while (LTReadTag(&c, &field, &wire)) {
                if (field == 1 && wire == 0) { if (LTReadVarint(&c, &v)) status = (NSInteger)v; }
                else if (!LTSkipValue(&c, wire, &v, &bytes)) break;
            }
            LTLog(@"SABR SPS status=%ld", (long)status);
            if ((status == 2 || status == 3) && self.poTokenProvider) {
                _poToken = self.poTokenProvider();
            }
            return 0;
        }
        case 59: { // SABR_CONTEXT_SENDING_POLICY
            while (LTReadTag(&c, &field, &wire)) {
                if (wire == 0) {
                    if (!LTReadVarint(&c, &v)) break;
                    NSNumber *t = [NSNumber numberWithUnsignedLongLong:v];
                    if (field == 1) [_activeContextTypes addObject:t];
                    else if (field == 2) [_activeContextTypes removeObject:t];
                    else if (field == 3) [_sabrContexts removeObjectForKey:t];
                } else if (wire == 2) {
                    NSData *packed = nil;
                    if (!LTReadBytes(&c, &packed)) break;
                    LTCursor pc; pc.p = (const uint8_t *)[packed bytes]; pc.end = pc.p + packed.length;
                    uint64_t pv;
                    while (LTReadVarint(&pc, &pv)) {
                        NSNumber *t = [NSNumber numberWithUnsignedLongLong:pv];
                        if (field == 1) [_activeContextTypes addObject:t];
                        else if (field == 2) [_activeContextTypes removeObject:t];
                        else if (field == 3) [_sabrContexts removeObjectForKey:t];
                    }
                } else if (!LTSkipValue(&c, wire, &v, &bytes)) break;
            }
            return 0;
        }
        case 62: { // END_OF_TRACK
            LTLog(@"SABR END_OF_TRACK");
            return 0;
        }
        default:
            return 0;
    }
}

@end
