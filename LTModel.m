#import "LTModel.h"

@implementation LTTrack

- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    if (self.title.length) [dict setObject:self.title forKey:@"title"];
    if (self.artist.length) [dict setObject:self.artist forKey:@"artist"];
    if (self.album.length) [dict setObject:self.album forKey:@"album"];
    if (self.videoId.length) [dict setObject:self.videoId forKey:@"videoId"];
    if (self.thumbnailURL.length) [dict setObject:self.thumbnailURL forKey:@"thumbnail"];
    if (self.duration > 0) [dict setObject:@(self.duration) forKey:@"duration"];
    return dict;
}

static NSString *LTStringFromDict(NSDictionary *dict, NSString *key) {
    id v = [dict objectForKey:key];
    return [v isKindOfClass:[NSString class]] ? v : @"";
}

+ (instancetype)trackWithDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    LTTrack *track = [[LTTrack alloc] init];
    track.title = LTStringFromDict(dict, @"title");
    track.artist = LTStringFromDict(dict, @"artist");
    track.album = LTStringFromDict(dict, @"album");
    track.videoId = LTStringFromDict(dict, @"videoId");
    // Desktop sync payloads use "thumbnail", our own format uses "thumbnailURL".
    NSString *thumb = LTStringFromDict(dict, @"thumbnailURL");
    if (!thumb.length) thumb = LTStringFromDict(dict, @"thumbnail");
    track.thumbnailURL = thumb;
    id dur = [dict objectForKey:@"duration"];
    track.duration = [dur respondsToSelector:@selector(doubleValue)] ? [dur doubleValue] : 0;
    return track;
}

@end

@implementation LTBrowseItem
@end

@implementation LTLocalPlaylist

- (id)init {
    self = [super init];
    if (self) {
        _tracks = [NSMutableArray array];
    }
    return self;
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableArray *trackDicts = [NSMutableArray array];
    for (LTTrack *track in self.tracks) {
        [trackDicts addObject:[track dictionaryRepresentation]];
    }
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithDictionary:@{
        @"identifier": self.identifier ?: @"",
        @"name": self.name ?: @"",
        @"tracks": trackDicts,
    }];
    if (self.coverPath.length) [dict setObject:self.coverPath forKey:@"coverPath"];
    return dict;
}

+ (instancetype)playlistWithDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    LTLocalPlaylist *playlist = [[LTLocalPlaylist alloc] init];
    playlist.identifier = LTStringFromDict(dict, @"identifier");
    playlist.name = LTStringFromDict(dict, @"name");
    playlist.coverPath = LTStringFromDict(dict, @"coverPath");
    [playlist.tracks removeAllObjects];
    NSArray *trackDicts = [dict objectForKey:@"tracks"];
    if ([trackDicts isKindOfClass:[NSArray class]]) {
        for (id td in trackDicts) {
            if (![td isKindOfClass:[NSDictionary class]]) continue;
            LTTrack *track = [LTTrack trackWithDictionary:td];
            if (track.videoId.length) [playlist.tracks addObject:track];
        }
    }
    return playlist;
}

@end

@implementation LTStationSeed
- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (self.type) [d setObject:self.type forKey:@"type"];
    if (self.videoId) [d setObject:self.videoId forKey:@"videoId"];
    if (self.artist) [d setObject:self.artist forKey:@"artist"];
    if (self.album) [d setObject:self.album forKey:@"album"];
    if (self.title) [d setObject:self.title forKey:@"title"];
    if (self.thumbnailURL) [d setObject:self.thumbnailURL forKey:@"thumbnailURL"];
    if (self.browseId) [d setObject:self.browseId forKey:@"browseId"];
    return d;
}
+ (instancetype)seedWithDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    LTStationSeed *s = [[LTStationSeed alloc] init];
    s.type = LTStringFromDict(dict, @"type");
    s.videoId = LTStringFromDict(dict, @"videoId");
    s.artist = LTStringFromDict(dict, @"artist");
    s.album = LTStringFromDict(dict, @"album");
    s.title = LTStringFromDict(dict, @"title");
    s.thumbnailURL = LTStringFromDict(dict, @"thumbnailURL");
    s.browseId = LTStringFromDict(dict, @"browseId");
    return s;
}
@end

@implementation LTStation
- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (self.identifier) [d setObject:self.identifier forKey:@"identifier"];
    if (self.name) [d setObject:self.name forKey:@"name"];
    if (self.coverPath) [d setObject:self.coverPath forKey:@"coverPath"];
    NSMutableArray *arr = [NSMutableArray array];
    for (id s in self.seeds) {
        if ([s respondsToSelector:@selector(dictionaryRepresentation)]) [arr addObject:[s dictionaryRepresentation]];
    }
    if (arr.count) [d setObject:arr forKey:@"seeds"];
    return d;
}
+ (instancetype)stationWithDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    LTStation *st = [[LTStation alloc] init];
    st.identifier = LTStringFromDict(dict, @"identifier");
    st.name = LTStringFromDict(dict, @"name");
    st.coverPath = LTStringFromDict(dict, @"coverPath");
    NSMutableArray *arr = [NSMutableArray array];
    NSArray *seeds = [dict objectForKey:@"seeds"];
    if ([seeds isKindOfClass:[NSArray class]]) {
        for (id s in seeds) {
            if (![s isKindOfClass:[NSDictionary class]]) continue;
            LTStationSeed *seed = [LTStationSeed seedWithDictionary:s];
            if (seed) [arr addObject:seed];
        }
    }
    st.seeds = arr;
    return st;
}
@end
