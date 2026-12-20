#import "LTStreamRelay.h"
#import "S6HTTPRequest.h"
#import "LTLog.h"

#import <netinet/in.h>
#import <sys/socket.h>
#import <unistd.h>
#import <errno.h>
#import <string.h>
#import <signal.h>

typedef NSString *(^LTStreamRefreshBlock)(NSString **outUserAgent);

/** One registered remote stream. */
@interface LTStreamRelaySession : NSObject
@property (nonatomic, copy) NSString *remote;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic, copy) NSString *contentType;
@property (nonatomic, copy) LTStreamRefreshBlock refreshBlock;
@property (nonatomic, copy) NSString *localFilePath;
@end
@implementation LTStreamRelaySession
@end

@implementation LTStreamRelay {
    int _listenSocket;
    NSInteger _port;
    BOOL _running;
    NSThread *_acceptThread;
    NSMutableDictionary *_sessions;   // sessionId -> LTStreamRelaySession
    NSUInteger _nextSession;
}

+ (instancetype)sharedRelay {
    static LTStreamRelay *relay = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ relay = [[LTStreamRelay alloc] init]; });
    return relay;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listenSocket = -1;
        _sessions = [[NSMutableDictionary alloc] init];
    }
    return self;
}

- (void)dealloc {
    [self stopAll];
}

#pragma mark - Listener

- (BOOL)ensureListening {
    signal(SIGPIPE, SIG_IGN);
    if (_running && _listenSocket >= 0) return YES;

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        LTLog(@"RELAY socket failed: %s", strerror(errno));
        return NO;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);   // never reachable off-device
    addr.sin_port = 0;                              // let the OS pick a port
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        LTLog(@"RELAY bind failed: %s", strerror(errno));
        close(fd);
        return NO;
    }
    if (listen(fd, 8) != 0) {
        LTLog(@"RELAY listen failed: %s", strerror(errno));
        close(fd);
        return NO;
    }

    struct sockaddr_in bound;
    socklen_t boundLen = sizeof(bound);
    if (getsockname(fd, (struct sockaddr *)&bound, &boundLen) == 0) {
        _port = ntohs(bound.sin_port);
    }
    _listenSocket = fd;
    _running = YES;

    _acceptThread = [[NSThread alloc] initWithTarget:self
                                            selector:@selector(acceptLoop)
                                              object:nil];
    [_acceptThread setName:@"com.legacymusic.streamrelay"];
    [_acceptThread start];
    LTLog(@"RELAY listening on 127.0.0.1:%ld", (long)_port);
    return YES;
}

- (void)acceptLoop {
    while (_running) {
        int client = accept(_listenSocket, NULL, NULL);
        if (client < 0) {
            if (!_running) break;
            if (errno == EINTR) continue;
            break;
        }
        NSThread *thread = [[NSThread alloc] initWithTarget:self
                                                   selector:@selector(handleConnection:)
                                                     object:[NSNumber numberWithInt:client]];
        [thread setName:@"com.legacymusic.streamrelay.conn"];
        [thread start];
    }
}

#pragma mark - Session registration

- (NSString *)relayURLForRemote:(NSString *)remote
                      userAgent:(NSString *)userAgent
                    contentType:(NSString *)contentType {
    return [self relayURLForRemote:remote userAgent:userAgent contentType:contentType refreshBlock:nil];
}

- (NSString *)relayURLForRemote:(NSString *)remote
                      userAgent:(NSString *)userAgent
                    contentType:(NSString *)contentType
                   refreshBlock:(NSString *(^)(NSString **outUserAgent))refreshBlock {
    if (!remote.length) return nil;
    if (![self ensureListening]) return nil;

    _nextSession++;
    NSString *sessionId = [NSString stringWithFormat:@"%lu", (unsigned long)_nextSession];
    LTStreamRelaySession *session = [[LTStreamRelaySession alloc] init];
    session.remote = remote;
    session.userAgent = userAgent.length ? userAgent : @"";
    session.contentType = contentType.length ? contentType : @"video/mp4";
    session.refreshBlock = refreshBlock;

    @synchronized (_sessions) {
        [_sessions setObject:session forKey:sessionId];
    }

    LTLog(@"RELAY registered session=%@ host=%@", sessionId,
          [[NSURL URLWithString:remote] host] ?: @"?");
    return [NSString stringWithFormat:@"http://127.0.0.1:%ld/%@/stream.mp4",
            (long)_port, sessionId];
}

- (NSString *)relayURLForLocalFile:(NSString *)path contentType:(NSString *)contentType {
    if (!path.length) return nil;
    if (![self ensureListening]) return nil;
    _nextSession++;
    NSString *sessionId = [NSString stringWithFormat:@"%lu", (unsigned long)_nextSession];
    LTStreamRelaySession *session = [[LTStreamRelaySession alloc] init];
    session.localFilePath = path;
    session.contentType = contentType.length ? contentType : @"video/mp2t";
    @synchronized (_sessions) { [_sessions setObject:session forKey:sessionId]; }
    return [NSString stringWithFormat:@"http://127.0.0.1:%ld/%@/stream.ts", (long)_port, sessionId];
}

- (void)stopSessionForURL:(NSString *)localURL {
    NSString *sessionId = [self sessionIdFromURL:localURL];
    if (!sessionId.length) return;
    @synchronized (_sessions) {
        [_sessions removeObjectForKey:sessionId];
    }
    LTLog(@"RELAY stopped session=%@", sessionId);
}

- (void)stopAll {
    @synchronized (_sessions) {
        [_sessions removeAllObjects];
    }
    if (_running) {
        _running = NO;
        if (_listenSocket >= 0) {
            shutdown(_listenSocket, SHUT_RDWR);
            close(_listenSocket);
            _listenSocket = -1;
        }
        _acceptThread = nil;
    }
}

- (NSString *)sessionIdFromURL:(NSString *)localURL {
    if (!localURL.length) return nil;
    NSURL *url = [NSURL URLWithString:localURL];
    NSArray *parts = [[url path] componentsSeparatedByString:@"/"];
    if (parts.count >= 2) return [parts objectAtIndex:1];
    return nil;
}

#pragma mark - HTTP request parsing

- (void)handleConnection:(NSNumber *)clientNumber {
    @autoreleasepool {
        int client = [clientNumber intValue];

        struct timeval tv;
        tv.tv_sec = 30;
        tv.tv_usec = 0;
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        int one = 1;
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));

        // Read just the request line + headers; AVPlayer GETs carry no body.
        NSMutableData *buffer = [NSMutableData data];
        char chunk[4096];
        NSUInteger headerEnd = NSNotFound;
        while (buffer.length < 64 * 1024) {
            ssize_t n = recv(client, chunk, sizeof(chunk), 0);
            if (n <= 0) break;
            [buffer appendBytes:chunk length:(NSUInteger)n];
            NSString *text = [[NSString alloc] initWithData:buffer
                                                    encoding:NSISOLatin1StringEncoding];
            NSRange split = [text rangeOfString:@"\r\n\r\n"];
            if (split.location != NSNotFound) {
                headerEnd = split.location + split.length;
                break;
            }
        }
        if (headerEnd == NSNotFound) {
            close(client);
            return;
        }

        NSString *text = [[NSString alloc] initWithData:buffer
                                                encoding:NSISOLatin1StringEncoding];
        NSString *head = [text substringToIndex:headerEnd];
        NSArray *lines = [head componentsSeparatedByString:@"\r\n"];
        NSString *requestLine = lines.count ? [lines objectAtIndex:0] : nil;
        NSArray *parts = [requestLine componentsSeparatedByString:@" "];
        NSString *target = parts.count > 1 ? [parts objectAtIndex:1] : @"/";

        NSString *range = nil;
        for (NSString *line in lines) {
            if ([[line lowercaseString] hasPrefix:@"range:"]) {
                range = [[line substringFromIndex:6]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                break;
            }
        }

        NSString *sessionId = [self sessionIdFromURL:target];
        LTStreamRelaySession *session = nil;
        @synchronized (_sessions) {
            session = [_sessions objectForKey:sessionId];
        }
        if (!session) {
            LTLog(@"RELAY no session for %@", sessionId ?: @"(none)");
            [self sendSimpleError:client status:404];
            close(client);
            return;
        }

        long long start = 0;
        long long end = -1;
        [self parseRange:range start:&start end:&end];
        if (start < 0) start = 0;

        if (session.localFilePath.length) {
            [self streamLocalFile:session.localFilePath contentType:session.contentType from:start to:end socket:client];
        } else {
            [self streamRemote:session.remote
                    userAgent:session.userAgent
                   contentType:session.contentType
                  refreshBlock:session.refreshBlock
                          from:start
                            to:end
                        socket:client];
        }
        close(client);
    }
}

- (void)parseRange:(NSString *)range start:(long long *)start end:(long long *)end {
    *start = 0;
    *end = -1;
    if (![range hasPrefix:@"bytes="]) return;
    NSString *spec = [range substringFromIndex:6];
    NSArray *pieces = [spec componentsSeparatedByString:@"-"];
    if (pieces.count < 2) return;
    NSString *a = [[pieces objectAtIndex:0]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSString *b = [[pieces objectAtIndex:1]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (a.length) *start = [a longLongValue];
    if (b.length) *end = [b longLongValue];
}

#pragma mark - Local file

- (void)streamLocalFile:(NSString *)path contentType:(NSString *)contentType from:(long long)start to:(long long)requestedEnd socket:(int)client {
    @try {
        NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
        if (!fh) { [self sendSimpleError:client status:404]; return; }
        unsigned long long fileSize = [fh seekToEndOfFile];
        long long total = (long long)fileSize;
        if (total <= 0) { [fh closeFile]; [self sendSimpleError:client status:404]; return; }
        long long end = requestedEnd;
        if (end < 0 || end >= total) end = total - 1;
        if (start < 0) start = 0;
        if (start > end || start >= total) { [fh closeFile]; [self sendSimpleError:client status:416]; return; }
        long long length = end - start + 1;
        NSString *head = [NSString stringWithFormat:
            @"HTTP/1.1 206 Partial Content\r\n"
            @"Content-Type: %@\r\n"
            @"Content-Range: bytes %lld-%lld/%lld\r\n"
            @"Content-Length: %lld\r\n"
            @"Accept-Ranges: bytes\r\n"
            @"Connection: close\r\n"
            @"\r\n",
            contentType ?: @"video/mp2t", start, end, total, length];
        if (![self writeAll:client data:[head dataUsingEncoding:NSUTF8StringEncoding]]) { [fh closeFile]; return; }
        [fh seekToFileOffset:(unsigned long long)start];
        long long remaining = length;
        while (remaining > 0) {
            @autoreleasepool {
                NSUInteger chunk = remaining > 65536 ? 65536 : (NSUInteger)remaining;
                NSData *data = [fh readDataOfLength:chunk];
                if (!data.length) break;
                if (![self writeAll:client data:data]) break;
                remaining -= (long long)data.length;
            }
        }
        [fh closeFile];
    }
    @catch (NSException *e) {
        LTLog(@"RELAY local file error: %@", e);
    }
}

#pragma mark - Streaming

/**
 * Fetches the remote in bounded pieces and writes them straight to the
 * socket. The CDN can cut a signed URL off after ~1 MB; re-requesting the
 * next range with the matching User-Agent keeps the stream alive, which is
 * exactly how the download path in LTPlaylistStore resumes too.
 */
- (void)streamRemote:(NSString *)remote
           userAgent:(NSString *)userAgent
          contentType:(NSString *)contentType
         refreshBlock:(LTStreamRefreshBlock)refreshBlock
                 from:(long long)start
                   to:(long long)requestedEnd
               socket:(int)client {
    const long long step = 1024 * 1024;   // small chunks: 3GS has 256 MB RAM
    long long total = 0;
    long long at = start;
    long long end = requestedEnd;
    BOOL wroteHeader = NO;
    NSInteger consecutiveFailures = 0;
    NSInteger refreshCount = 0;

    while (_running && consecutiveFailures < 4) {
        @autoreleasepool {
            if (end >= 0 && at > end) break;

            long long wantEnd = at + step - 1;
            if (end >= 0 && wantEnd > end) wantEnd = end;

            NSInteger status = 0;
            long long pieceTotal = 0;
            NSData *piece = [self fetchRemote:remote
                                    userAgent:userAgent
                                         from:at
                                           to:wantEnd
                                       status:&status
                                        total:&pieceTotal];

            if (!piece.length) {
                // googlevideo commonly serves the first ~1MB then 403s the next
                // range on the same signed URL. Re-resolve to get a fresh URL.
                if (status == 403 && refreshBlock && refreshCount < 6) {
                    refreshCount++;
                    LTLog(@"RELAY 403 at %lld, refreshing URL (%ld/6)", at, (long)refreshCount);
                    NSString *fresh = nil;
                    NSString *newUA = nil;
                    @try { fresh = refreshBlock(&newUA); }
                    @catch (NSException *e) { LTLog(@"RELAY refresh threw: %@", e); }
                    if (newUA.length) userAgent = newUA;
                    if (fresh.length && ![fresh isEqualToString:remote]) {
                        remote = [fresh copy];
                        consecutiveFailures = 0;
                        continue;
                    } else if (fresh.length) {
                        // Same URL came back; retry once after a short pause.
                        remote = [fresh copy];
                        consecutiveFailures++;
                        usleep(300000);
                        continue;
                    }
                }
                if (status == 403 && !refreshBlock) {
                    // Let the caller (slice downloader) handle 403 refresh.
                    if (!wroteHeader) [self sendSimpleError:client status:403];
                    return;
                }
                consecutiveFailures++;
                LTLog(@"RELAY fetch %lld-%lld failed status=%ld attempt=%ld",
                      at, wantEnd, (long)status, (long)consecutiveFailures);
                usleep(200000);
                continue;
            }
            consecutiveFailures = 0;

            if (pieceTotal > 0) total = pieceTotal;

            if (!wroteHeader) {
                if (end < 0 || end >= total) end = total > 0 ? total - 1 : at + (long long)piece.length - 1;
                if (end < at) end = at + (long long)piece.length - 1;

                NSString *head = [NSString stringWithFormat:
                    @"HTTP/1.1 206 Partial Content\r\n"
                    @"Content-Type: %@\r\n"
                    @"Content-Range: bytes %lld-%lld/%lld\r\n"
                    @"Content-Length: %lld\r\n"
                    @"Accept-Ranges: bytes\r\n"
                    @"Cache-Control: no-store\r\n"
                    @"Connection: close\r\n"
                    @"\r\n",
                    contentType, at, end, (total > 0 ? total : end + 1), end - at + 1];
                if (![self writeAll:client data:[head dataUsingEncoding:NSUTF8StringEncoding]]) return;
                wroteHeader = YES;
            }

            // Never send more than the range we promised in the header.
            NSData *out = piece;
            if (total > 0 && at + (long long)piece.length - 1 >= total) {
                long long allowed = total - at;
                if (allowed < (long long)piece.length) {
                    out = [piece subdataWithRange:NSMakeRange(0, (NSUInteger)allowed)];
                }
            }
            if (![self writeAll:client data:out]) return;

            at += (long long)out.length;
            if (total > 0 && at >= total) break;
        }
    }

    if (!wroteHeader) {
        [self sendSimpleError:client status:502];
    }
}

/** One range fetch with the matching client User-Agent. */
- (NSData *)fetchRemote:(NSString *)remote
              userAgent:(NSString *)userAgent
                   from:(long long)from
                     to:(long long)to
                 status:(NSInteger *)status
                  total:(long long *)total {
    *status = 0;
    *total = 0;

    S6HTTPRequest *request = [[S6HTTPRequest alloc] initWithMethod:@"GET"
                                                              URL:[NSURL URLWithString:remote]];
    NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithObject:
        [NSString stringWithFormat:@"bytes=%lld-%lld", from, to] forKey:@"Range"];
    if (userAgent.length) [headers setObject:userAgent forKey:@"User-Agent"];
    request.headers = headers;
    request.noCompression = YES;
    request.highPriority = YES;
    request.connectTimeout = 15;
    request.readTimeout = 30;

    __block NSInteger code = 0;
    __block long long resourceTotal = 0;
    request.onHeaders = ^(NSInteger s, NSDictionary *h) {
        code = s;
        if (s != 200 && s != 206) return;
        NSString *cr = [h objectForKey:@"content-range"];
        NSRange slash = [cr rangeOfString:@"/" options:NSBackwardsSearch];
        if (slash.location != NSNotFound) {
            resourceTotal = [[cr substringFromIndex:slash.location + 1] longLongValue];
        }
    };
    [request runSynchronously];

    *status = code;
    *total = resourceTotal;
    if (code != 200 && code != 206) return nil;
    return request.responseBody;
}

#pragma mark - Socket helpers

- (BOOL)writeAll:(int)client data:(NSData *)data {
    NSUInteger sent = 0;
    const uint8_t *bytes = [data bytes];
    while (sent < data.length) {
        ssize_t n = send(client, bytes + sent, data.length - sent, 0);
        if (n <= 0) {
            if (errno == EINTR) continue;
            LTLog(@"RELAY write failed: %s", strerror(errno));
            return NO;
        }
        sent += (NSUInteger)n;
    }
    return YES;
}

- (void)sendSimpleError:(int)client status:(NSInteger)status {
    NSString *reason = status == 404 ? @"Not Found" : @"Bad Gateway";
    NSString *head = [NSString stringWithFormat:
        @"HTTP/1.1 %ld %@\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        (long)status, reason];
    [self writeAll:client data:[head dataUsingEncoding:NSUTF8StringEncoding]];
}

@end
