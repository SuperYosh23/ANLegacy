#import <Foundation/Foundation.h>

// Minimal SABR (Server-Driven Adaptive Bitrate Request) downloader for a
// single AAC/MP4 audio format: the piece of googlevideo's SabrStream needed
// to fetch a whole track after googlevideo started capping plain HTTP
// range fetches at ~1 MiB per video/IP. Synchronous and meant to run on a
// background queue; progress and completion are reported via blocks
// (completion on the calling queue's next main-thread hop is the caller's
// job -- this client invokes it on whatever queue download runs on).
@interface LTSabrClient : NSObject

@property (nonatomic, copy) NSString *videoId;
@property (nonatomic, copy) NSString *serverAbrStreamingUrl;
@property (nonatomic, strong) NSData *ustreamerConfig; // decoded bytes
@property (nonatomic, assign) NSInteger audioItag;
@property (nonatomic, copy) NSString *audioLastModified; // numeric string, may be nil
@property (nonatomic, copy) NSString *audioXtags;        // may be nil
@property (nonatomic, copy) NSString *clientVersion;     // WEB Innertube clientVersion string
// Client identity matching the response that minted sabrUrl/ustreamerConfig
// (the ustreamer config is client-specific; mixing it with another client's
// identity is rejected as malformed_config).
@property (nonatomic, assign) NSInteger sabrClientName;    // Innertube client id (IOS=5, ANDROID_VR=28)
@property (nonatomic, copy) NSString *sabrClientVersion;
// Remaining ClientInfo fields, matching the client that minted the SABR
// endpoint/config (server validates the whole description).
@property (nonatomic, copy) NSString *sabrDeviceMake;
@property (nonatomic, copy) NSString *sabrDeviceModel;
@property (nonatomic, copy) NSString *sabrOsName;
@property (nonatomic, copy) NSString *sabrOsVersion;
// ALL adaptive formats from the player response (dictionaries with
// itag/lastModified/xtags). Listed on the first request only, like the
// real clients: the server picks, and re-listing every time makes it
// re-decide and withhold media.
@property (nonatomic, strong) NSArray *audioFormats;
@property (nonatomic, strong) NSArray *videoFormats;
// Playback nonce (cpn URL param), generated per download when nil. Callers
// that minted the SABR info with a nonce should pass the same one here.
@property (nonatomic, copy) NSString *cpnNonce;

// Raw PO token bytes for StreamerContext.poToken. Called before the first
// request and again whenever the server answers stream-protection pending.
// May be nil (requests then go out tokenless and will stall at SPS).
@property (nonatomic, copy) NSData *(^poTokenProvider)(void);
// On a RELOAD_PLAYER_RESPONSE part: fetch a fresh player response for the
// token and update serverAbrStreamingUrl/ustreamerConfig. Return NO to abort.
@property (nonatomic, copy) BOOL (^reloadBlock)(NSString *token);
// Polled between requests; returning YES aborts the download as cancelled.
@property (nonatomic, copy) BOOL (^cancelCheckBlock)(void);
// Transforms the streaming URL before the first request (the `n` parameter
// must be deciphered or the endpoint answers 403). Applied once.
@property (nonatomic, copy) NSString *(^urlFixBlock)(NSString *url);
@property (nonatomic, copy) void (^progressBlock)(NSInteger bytesReceived, NSInteger totalBytes);

- (BOOL)downloadAudioToFile:(NSString *)path error:(NSError **)error;

@end
