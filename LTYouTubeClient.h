#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

extern NSString *const LTAPIKey;
extern NSString *const LTBrowserUserAgent;

@interface LTYouTubeClient : NSObject

+ (instancetype)sharedClient;

@property (nonatomic, copy) NSString *visitorData;

// Populated when a stream format is successfully selected by
// streamURLForVideo:completion:. Keys: videoId, clientName, itag,
// mimeType, bitrate (bps), audioSampleRate, muxed.
@property (nonatomic, copy) NSDictionary *lastFormatInfo;

- (void)searchWithQuery:(NSString *)query type:(NSString *)type
             completion:(void (^)(NSArray *items, NSError *error))completion;

- (void)searchVideosWithQuery:(NSString *)query
                   completion:(void (^)(NSArray *tracks, NSError *error))completion;

- (void)browseAlbum:(NSString *)browseId
         completion:(void (^)(NSDictionary *info, NSArray *tracks, NSError *error))completion;

- (void)browsePlaylist:(NSString *)browseId
            completion:(void (^)(NSDictionary *info, NSArray *tracks, NSError *error))completion;

- (void)browseArtist:(NSString *)browseId
          completion:(void (^)(NSDictionary *info, NSArray *topSongs, NSArray *albums, NSError *error))completion
          avatarURL:(void (^)(NSString *avatarURL))avatarBlock;

- (void)channelAvatarURLForBrowseId:(NSString *)browseId
                         completion:(void (^)(NSString *avatarURL))completion;

- (void)resolveArtistAvatarForName:(NSString *)name
                        completion:(void (^)(NSString *avatarURL))completion;

- (void)fetchTrendingSongsWithCompletion:(void (^)(NSArray *tracks, NSError *error))completion;

- (void)streamURLForVideo:(NSString *)videoId
               completion:(void (^)(NSString *streamURL, BOOL muxedStream, NSInteger audioBitrateKbps, NSError *error))completion;

- (void)trackMetadataForVideoId:(NSString *)videoId
                     completion:(void (^)(NSString *title, NSString *artist, NSTimeInterval duration, NSString *thumbnailURL, NSError *error))completion;

- (void)loadImageWithURL:(NSString *)urlString
              completion:(void (^)(UIImage *image))completion;

- (void)fetchLyricsForVideo:(NSString *)videoId
                 completion:(void (^)(NSString *lyricsText, NSError *error))completion;

// Fetches YouTube Music lyrics for a video. Yields either timestamped lines
// (NSArray of @{"text", "start", "end"} in ms, "hasTimestamps"=YES) or a raw
// plain-text lyric blob ({"lyrics":..., "hasTimestamps"=NO}). "source" carries
// the attribution string ("Source: LyricFind"). Falls back gracefully.
- (void)fetchTimedLyricsForVideoId:(NSString *)videoId
                        completion:(void (^)(NSDictionary *result, NSError *error))completion;

// Descriptive facts about a video for the player's General page. Yields a
// dictionary that may contain title, uploader, channelId, viewCount, likeCount,
// avatarURL and durationSeconds; absent keys mean the field was not returned.
- (void)fetchVideoGeneralInfoForVideoId:(NSString *)videoId
                              completion:(void (^)(NSDictionary *info, NSError *error))completion;

- (NSString *)highResThumbnailURL:(NSString *)urlString;

- (NSString *)channelAvatarURL:(NSString *)urlString size:(NSInteger)size;

@end
