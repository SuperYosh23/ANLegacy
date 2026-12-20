#import <Foundation/Foundation.h>

// Mints YouTube PO tokens on-device by running the BotGuard VM inside a
// hidden UIWebView (real WebKit: genuine canvas/WebGL/navigator signals,
// which the stream-protection attestation appears to require -- the same
// flow in desktop JSDOM mints tokens the server keeps in "pending").
//
// Flow (mirrors bgutil-ytdlp-pot-provider):
//   homepage HTML -> ytcfg + ytAtN challenge -> fetch interpreter JS ->
//   eval in webview -> VM init -> snapshot -> GenerateIT -> minter ->
//   mint(videoId) -> raw POT bytes for StreamerContext.poToken.
//
// Requires iOS 7+ (modern WebKit JS). Callers on older systems get NO/empty
// results and should fall back to capped plain fetching.
@interface LTPOToken : NSObject

+ (instancetype)shared;
+ (BOOL)isSupported;

// Ensures the BotGuard minter is ready. Completion fires on the main queue.
- (void)ensureMinterWithCompletion:(void (^)(BOOL ok))completion;

// Ensures the n-sig/decipher solver is ready.
- (void)ensureNReadyWithCompletion:(void (^)(BOOL ok))completion;

// Mints a raw (decoded) PO token bound to videoId. Serialized internally.
// Completion fires on the main queue with nil on failure.
- (void)mintPOTForVideoId:(NSString *)videoId completion:(void (^)(NSData *poToken))completion;
- (void)mintPOTStringForVideoId:(NSString *)videoId completion:(void (^)(NSString *poToken))completion;

// Synchronous mint for use from background threads (SABR provider): waits on
// a semaphore for the async mint. Returns nil on failure/timeout (~30 s).
- (NSData *)mintPOTForVideoIdSync:(NSString *)videoId;
- (NSString *)mintPOTStringForVideoIdSync:(NSString *)videoId;

// Transforms the `n` query parameter of a googlevideo URL using the current
// player JS (extracted function evaluated in the hidden webview). Returns
// the original URL unchanged when no transform is available/needed.
// Synchronous; call from a background queue.
- (NSString *)transformUrlSync:(NSString *)url;

// Deciphers a YouTube signature cipher `s` value using the current player JS.
// Returns nil when unavailable.
- (NSString *)decipherSignatureSync:(NSString *)sig;

@end
