#import <Foundation/Foundation.h>

/**
 * In-app HTTP relay for signed googlevideo URLs.
 *
 * YouTube signs each stream address for the client that requested it
 * (the `c=ANDROID_VR` parameter is right in the URL). The CDN checks the
 * User-Agent on every fetch. AVPlayer uses its own system agent
 * ("YouTube/1.0 CFNetwork/..."), so it gets 403 and the track never starts.
 *
 * The relay is a tiny HTTP server bound to 127.0.0.1. AVPlayer talks to it
 * over loopback; it fetches the real bytes with the exact User-Agent that
 * matches the signature and streams them back with Range support. Nothing
 * leaves the device and no file is written — this is not an external
 * resolver, just the same trick Troubadour uses to hand signed CDN URLs to
 * AVFoundation.
 */
@interface LTStreamRelay : NSObject

+ (instancetype)sharedRelay;

/**
 * Registers a remote stream and returns a loopback URL for AVPlayer.
 * `userAgent` must be the client agent that signed the remote URL.
 * `refreshBlock`, when non-nil, is called (on a relay thread, never main)
 * after the CDN rejects a follow-up range (googlevideo 1MB cap / 403). It
 * should return a fresh signed URL, or nil to give up.
 * Returns nil when the listener could not be started.
 */
- (NSString *)relayURLForRemote:(NSString *)remote
                      userAgent:(NSString *)userAgent
                    contentType:(NSString *)contentType
                   refreshBlock:(NSString *(^)(NSString **outUserAgent))refreshBlock;

- (NSString *)relayURLForRemote:(NSString *)remote
                      userAgent:(NSString *)userAgent
                    contentType:(NSString *)contentType;

- (NSString *)relayURLForLocalFile:(NSString *)path contentType:(NSString *)contentType;

/** Drops a session. Pending requests for it get a 404. */
- (void)stopSessionForURL:(NSString *)localURL;

/** Drops every session (e.g. when the app backgrounds). */
- (void)stopAll;

@end
