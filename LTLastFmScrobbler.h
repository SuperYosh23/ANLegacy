#import <Foundation/Foundation.h>

// Tiny Last.fm scrobbler. Stores its own credentials in NSUserDefaults.
// Call +sharedScrobbler; it self-registers for playback notifications.
@interface LTLastFmScrobbler : NSObject

+ (instancetype)sharedScrobbler;

@property (nonatomic, copy) NSString *apiKey;
@property (nonatomic, copy) NSString *apiSecret;
@property (nonatomic, copy) NSString *sessionKey;
@property (nonatomic, copy) NSString *username;

@property (nonatomic, readonly) BOOL isConfigured;   // has apiKey+secret
@property (nonatomic, readonly) BOOL isConnected;    // has sessionKey

// Auth flow
- (void)requestTokenWithCompletion:(void (^)(NSString *token, NSError *error))completion;
- (NSURL *)authorizationURLForToken:(NSString *)token;
- (void)fetchSessionForToken:(NSString *)token completion:(void (^)(BOOL ok, NSError *error))completion;

- (void)disconnect;
- (void)flushPendingScrobbles;
- (void)fetchRecommendedArtistsWithCompletion:(void (^)(NSArray *artistNames, NSError *error))completion;
- (void)saveCredentials;

// Playback hooks (called by notification observers automatically)
- (void)handleTrackChange:(NSNotification *)note;

@end
