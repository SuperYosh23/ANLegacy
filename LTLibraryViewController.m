#import "LTPeekCoordinator.h"
#import "LTPlaylistPeekViewController.h"
#import "LTArtworkPeekViewController.h"
#import "LTLibraryViewController.h"
#import "LTLibrarySongsViewController.h"
#import "LTPlaylistStore.h"
#import "LTPlayerController.h"
#import "LTTabBarController.h"
#import "LTMediaCell.h"
#import "LTYouTubeClient.h"
#import "LTLocalPlaylistDetailViewController.h"
#import "LTGraphics.h"
#import "LTModel.h"
#import "LTLog.h"
#import "LTSimpleCell.h"
#import "LTTheme.h"

typedef NS_ENUM(NSInteger, LTLibrarySegment) {
    LTLibrarySegmentPlaylists = 0,
    LTLibrarySegmentSongs,
    LTLibrarySegmentArtists,
    LTLibrarySegmentAlbums,
};

@interface LTLibraryViewController () <UITableViewDataSource, UITableViewDelegate, UIAlertViewDelegate>
@property (nonatomic, strong) UISegmentedControl *segControl;
@property (nonatomic, strong) LTPeekCoordinator *peekCoordinator;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, assign) NSInteger currentSegment;
@property (nonatomic, strong) NSMutableArray *playlists;
@property (nonatomic, strong) NSMutableArray *songs;
@property (nonatomic, strong) NSArray *artists;
@property (nonatomic, strong) NSArray *albums;
// Sorted once per -reloadModels rather than per row; see -currentItems.
@property (nonatomic, strong) NSArray *sortedArtists;
@property (nonatomic, strong) NSArray *sortedAlbums;
@property (nonatomic, strong) LTTrack *pendingRemoveTrack;
@property (nonatomic, assign) BOOL ignorePlaylistChanges;
// Tracks whether this tab has been shown before, so the first appearance does
// not repeat the model rebuild -viewDidLoad just did. See -viewWillAppear:.
@property (nonatomic, assign) BOOL hasAppearedOnce;
@property (nonatomic, strong) NSMutableSet *attemptedArtistAvatars;
// Artist avatars resolve in bursts; reload rows once, coalesced, on the next
// runloop turn rather than once per callback (reloading mid-reload throws).
@property (nonatomic, strong) NSMutableIndexSet *pendingAvatarRows;
@property (nonatomic, assign) BOOL avatarReloadScheduled;
@end

@implementation LTLibraryViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;
    if (width < 1.0f) return;

    CGFloat tableY = 42.0f;

    UIFont *font = (width < 360.0f) ? [UIFont boldSystemFontOfSize:9]
                                    : [UIFont boldSystemFontOfSize:11];
    [self.segControl setTitleTextAttributes:@{UITextAttributeFont: font}
                                   forState:UIControlStateNormal];

    self.segControl.frame = CGRectMake(8, 6, width - 28, 30);
    self.tableView.frame = CGRectMake(0, tableY, width, bounds.size.height - tableY);
    self.emptyLabel.frame = CGRectMake(24, tableY + 150, width - 48, 60);
}

- (void)viewDidLoad {
    // TEMP instrumentation: see LTTabBarController -snapshotContentOfView.
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    [super viewDidLoad];
    if ([self respondsToSelector:@selector(setEdgesForExtendedLayout:)]) {
        self.edgesForExtendedLayout = UIRectEdgeNone;
    }
    self.title = @"Library";
    self.view.backgroundColor = [LTTheme background];
    self.currentSegment = LTLibrarySegmentPlaylists;
    self.attemptedArtistAvatars = [NSMutableSet set];

    CGRect bounds = self.view.bounds;
    self.segControl = [[UISegmentedControl alloc] initWithItems:@[@"Playlists", @"Songs", @"Artists", @"Albums"]];
    self.segControl.selectedSegmentIndex = 0;
    [self.segControl setTitleTextAttributes:@{UITextAttributeFont: [UIFont boldSystemFontOfSize:11]}
                                   forState:UIControlStateNormal];
    [self.segControl addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    self.segControl.frame = CGRectMake(8, 6, bounds.size.width - 16, 30);
    self.segControl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [self.view addSubview:self.segControl];

    CGFloat tableY = 42.0f;
    self.tableView = [[UITableView alloc] initWithFrame:CGRectMake(0, tableY, bounds.size.width, bounds.size.height - tableY)
                                                  style:UITableViewStylePlain];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.backgroundColor = [LTTheme background];
    [self.view addSubview:self.tableView];

    self.emptyLabel = [[UILabel alloc] initWithFrame:CGRectMake(24, tableY + 100, bounds.size.width - 48, 60)];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.font = [UIFont systemFontOfSize:15];
    self.emptyLabel.textColor = [LTTheme secondaryText];
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.hidden = YES;
    [self.view addSubview:self.emptyLabel];

    [self reloadModels];
    [self reloadForSegment];
    // 3D Touch peek on playlist rows; a no-op below iOS 9.
    __weak LTLibraryViewController *peekSelf = self;
    self.peekCoordinator = [[LTPeekCoordinator alloc] initWithOwner:self
                                                      sourceView:self.tableView
                                                   peekProvider:^UIViewController *(CGPoint point) {
        return [peekSelf peekViewControllerAtPoint:point];
    } commit:^(UIViewController *peek) {
        [peekSelf handlePeekCommit:peek];
    }];
    [self.peekCoordinator registerPreview];
    LTLog(@"TABPROF library viewDidLoad=%.0fms", (CFAbsoluteTimeGetCurrent() - t0) * 1000.0);
}

- (void)viewWillAppear:(BOOL)animated {
    // TEMP instrumentation: see LTTabBarController -snapshotContentOfView.
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    [super viewWillAppear:animated];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(storeDidChange:)
                                                 name:LTPlaylistsDidChangeNotification
                                               object:nil];
    // -viewDidLoad has already built the models and reloaded on the very first
    // appearance, and UIKit calls it immediately before this. Re-running the
    // full disk scan here meant the first visit to this tab did the work twice,
    // back to back, with nothing able to have changed in between.
    if (_hasAppearedOnce) {
        [self reloadModels];
    }
    _hasAppearedOnce = YES;
    CFAbsoluteTime t1 = CFAbsoluteTimeGetCurrent();
    [self reloadForSegment];
    LTLog(@"TABPROF library viewWillAppear models=%.0fms reloadData=%.0fms total=%.0fms",
          (t1 - t0) * 1000.0,
          (CFAbsoluteTimeGetCurrent() - t1) * 1000.0,
          (CFAbsoluteTimeGetCurrent() - t0) * 1000.0);
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    self.view.backgroundColor = [LTTheme background];
    self.tableView.backgroundColor = [LTTheme background];
    self.emptyLabel.textColor = [LTTheme secondaryText];
    [self.tableView reloadData];
}

#pragma mark - Data

- (void)reloadModels {
    // TEMP instrumentation: see LTTabBarController -snapshotContentOfView.
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    self.playlists = [[[LTPlaylistStore sharedStore] playlists] mutableCopy] ?: [NSMutableArray array];
    CFAbsoluteTime t1 = CFAbsoluteTimeGetCurrent();
    // libraryTracks, not downloadedTracks: a song you put in a playlist belongs
    // to you even when it is not on the device, and downloads already feed the
    // library, so this is a superset rather than a swap.
    self.songs = [[[LTPlaylistStore sharedStore] libraryTracks] mutableCopy] ?: [NSMutableArray array];
    CFAbsoluteTime t2 = CFAbsoluteTimeGetCurrent();

    NSMutableDictionary *artistMap = [NSMutableDictionary dictionary];
    for (LTTrack *track in self.songs) {
        NSString *name = (track.artist.length ? track.artist : @"Unknown Artist");
        NSString *key = [name lowercaseString];
        NSMutableDictionary *bucket = [artistMap objectForKey:key];
        if (!bucket) {
            bucket = [NSMutableDictionary dictionaryWithObjectsAndKeys:name, @"name",
                                                             [NSMutableArray array], @"tracks", nil];
            [artistMap setObject:bucket forKey:key];
        }
        [[bucket objectForKey:@"tracks"] addObject:track];
    }
    self.artists = [artistMap allValues];
    CFAbsoluteTime t3 = CFAbsoluteTimeGetCurrent();

    NSMutableDictionary *albumMap = [NSMutableDictionary dictionary];
    for (LTTrack *track in self.songs) {
        NSString *rawAlbum = (track.album.length ? track.album : (track.title.length ? track.title : @"Unknown Album"));
        NSString *album = [self isUnknownAlbumPlaceholder:rawAlbum] ? @"Unknown Album" : rawAlbum;
        NSString *artist = (track.artist.length ? track.artist : @"Unknown Artist");
        NSString *key = [NSString stringWithFormat:@"%@|%@", [artist lowercaseString], [album lowercaseString]];
        NSMutableDictionary *bucket = [albumMap objectForKey:key];
        if (!bucket) {
            bucket = [NSMutableDictionary dictionaryWithObjectsAndKeys:album, @"name",
                                                             artist, @"artist",
                                                             [NSMutableArray array], @"tracks", nil];
            [albumMap setObject:bucket forKey:key];
        }
        [[bucket objectForKey:@"tracks"] addObject:track];
    }
    self.albums = [albumMap allValues];
    [self rebuildSortedCache];
    LTLog(@"TABPROF reloadModels playlists=%.0fms downloaded=%.0fms(%d) artists=%.0fms",
          (t1 - t0) * 1000.0, (t2 - t1) * 1000.0, (int)self.songs.count,
          (t3 - t2) * 1000.0);
}

- (NSArray *)sortedByName:(NSArray *)buckets {
    return [buckets sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        return [[a objectForKey:@"name"] caseInsensitiveCompare:[b objectForKey:@"name"]];
    }];
}

// Sorting is done once per model rebuild and cached, rather than inside
// -currentItems. -currentItems is called from -numberOfRowsInSection AND from
// every -cellForRowAtIndexPath:, so the old arrangement re-sorted the entire
// artist or album list once per visible row on every reload: O(rows * n log n)
// of case-insensitive string compares just to draw a list. Switching to the
// Artists or Albums subtab paid the full N+1 sorts before the first cell drew.
- (void)rebuildSortedCache {
    _sortedArtists = self.artists.count ? [self sortedByName:self.artists] : @[];
    _sortedAlbums = self.albums.count ? [self sortedByName:self.albums] : @[];
}

- (NSArray *)currentItems {
    switch (self.currentSegment) {
        case LTLibrarySegmentPlaylists: return self.playlists;
        case LTLibrarySegmentSongs: return self.songs;
        case LTLibrarySegmentArtists: return self.sortedArtists;
        case LTLibrarySegmentAlbums: return self.sortedAlbums;
    }
    return nil;
}

- (BOOL)isUnknownAlbumPlaceholder:(NSString *)name {
    if (name.length != 1) return NO;
    unichar character = [name characterAtIndex:0];
    NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    if ([letters characterIsMember:character]) return NO;
    if ([digits characterIsMember:character]) return NO;
    return YES;
}

- (void)reloadForSegment {
    [self updateRightBarButton];
    [self.tableView reloadData];
    [self refreshEmptyState];
}

- (void)updateRightBarButton {
    if (self.currentSegment == LTLibrarySegmentPlaylists) {
        self.navigationItem.leftBarButtonItem = nil;
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                               target:self
                                                                                               action:@selector(newPlaylistTapped:)];
        self.navigationItem.rightBarButtonItem.style = UIBarButtonItemStyleBordered;
    } else if (self.currentSegment == LTLibrarySegmentSongs) {
        UIBarButtonItem *shuffleItem = [[UIBarButtonItem alloc] initWithTitle:@"Shuffle"
                                                                        style:UIBarButtonItemStyleBordered
                                                                       target:self
                                                                       action:@selector(shuffleAllTapped)];
        UIBarButtonItem *playItem = [[UIBarButtonItem alloc] initWithTitle:@"Play All"
                                                                     style:UIBarButtonItemStyleBordered
                                                                    target:self
                                                                    action:@selector(playAllTapped)];
        shuffleItem.enabled = self.songs.count > 0;
        playItem.enabled = self.songs.count > 0;
        self.navigationItem.leftBarButtonItem = shuffleItem;
        self.navigationItem.rightBarButtonItem = playItem;
    } else {
        self.navigationItem.leftBarButtonItem = nil;
        self.navigationItem.rightBarButtonItem = nil;
    }
}

- (void)shuffleAllTapped {
    if (!self.songs.count) return;
    LTPlayerController *player = [LTPlayerController sharedController];
    player.repeatMode = LTRepeatModeAll;
    player.queueSourceName = @"Library";
    [player playQueue:self.songs shuffle:YES];
    [(LTTabBarController *)self.tabBarController showNowPlaying];
}

- (void)playAllTapped {
    if (!self.songs.count) return;
    LTPlayerController *player = [LTPlayerController sharedController];
    player.repeatMode = LTRepeatModeAll;
    player.queueSourceName = @"Library";
    [player playQueue:self.songs atIndex:0];
    [(LTTabBarController *)self.tabBarController showNowPlaying];
}

- (void)refreshEmptyState {
    NSArray *items = [self currentItems];
    if (items.count) {
        self.emptyLabel.hidden = YES;
        return;
    }
    switch (self.currentSegment) {
        case LTLibrarySegmentPlaylists:
            self.emptyLabel.text = @"No playlists yet.\nTap + to create one.";
            break;
        case LTLibrarySegmentSongs:
            // Songs is your library, not just what is on the device: a song you
            // added to a playlist belongs here whether or not it was downloaded.
            self.emptyLabel.text = @"No songs yet.\nAdd songs to a playlist, or download them, to build your library.";
            break;
        case LTLibrarySegmentArtists:
        case LTLibrarySegmentAlbums:
        default:
            self.emptyLabel.text = @"Download songs to build your library.";
            break;
    }
    self.emptyLabel.hidden = NO;
}

#pragma mark - Actions

- (void)segmentChanged:(id)sender {
    self.currentSegment = self.segControl.selectedSegmentIndex;
    [self reloadForSegment];
}

- (void)newPlaylistTapped:(id)sender {
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"New Playlist"
                                                    message:@"Enter a name for the playlist."
                                                   delegate:self
                                          cancelButtonTitle:@"Cancel"
                                          otherButtonTitles:@"Create", nil];
    alert.tag = 700;
    alert.alertViewStyle = UIAlertViewStylePlainTextInput;
    [alert show];
}

- (void)storeDidChange:(NSNotification *)notification {
    if (self.ignorePlaylistChanges) return;
    [self reloadModels];
    [self reloadForSegment];
}

- (void)showToast:(NSString *)text {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 220, 36)];
    label.center = CGPointMake(self.view.bounds.size.width / 2.0f, self.view.bounds.size.height - 80);
    label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75f];
    label.textColor = [UIColor whiteColor];
    label.textAlignment = NSTextAlignmentCenter;
    label.font = [UIFont systemFontOfSize:13];
    label.layer.cornerRadius = 6.0f;
    label.clipsToBounds = YES;
    label.text = text;
    [self.view addSubview:label];
    [UIView animateWithDuration:1.4 delay:1.0 options:UIViewAnimationOptionCurveEaseIn
                     animations:^{ label.alpha = 0.0f; }
                     completion:^(BOOL finished) { [label removeFromSuperview]; }];
}

#pragma mark - UIAlertViewDelegate

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    if (alertView.tag == 620 && buttonIndex == 1) {
        if (self.pendingRemoveTrack) {
            LTTrack *track = self.pendingRemoveTrack;
            self.pendingRemoveTrack = nil;
            LTLog(@"LIB remove download %@ title=%@", track.videoId, track.title);
            [[LTPlaylistStore sharedStore] removeDownloadsForTracks:@[track]];
        }
        return;
    }
    if (alertView.tag == 621 && buttonIndex == 1) {
        // Removal from the library posts its own change notification, so
        // -storeDidChange: refreshes the list; do not touch the model here.
        if (self.pendingRemoveTrack) {
            LTTrack *track = self.pendingRemoveTrack;
            self.pendingRemoveTrack = nil;
            LTLog(@"LIB remove from library %@ title=%@", track.videoId, track.title);
            [[LTPlaylistStore sharedStore] removeTrackFromLibrary:track];
        }
        return;
    }
    if (alertView.tag == 700 && buttonIndex == 1) {
        NSString *name = [[alertView textFieldAtIndex:0] text];
        name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length) {
            [[LTPlaylistStore sharedStore] createPlaylistWithName:name];
            [self showToast:@"Playlist created"];
        }
    }
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[[self currentItems] count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *TrackCellId = @"LTLibraryTrackCell";
    static NSString *BucketCellId = @"LTLibraryBucketCell";
    // TEMP instrumentation: see LTTabBarController -snapshotContentOfView.
    CFAbsoluteTime tRow = CFAbsoluteTimeGetCurrent();
    NSArray *items = [self currentItems];
    id item = [items objectAtIndex:(NSUInteger)indexPath.row];

    if (self.currentSegment == LTLibrarySegmentSongs) {
        LTMediaCell *cell = [tableView dequeueReusableCellWithIdentifier:TrackCellId];
        if (!cell) {
            cell = [[LTMediaCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:TrackCellId];
            cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
            cell.detailTextLabel.textColor = [UIColor grayColor];
            cell.accessoryType = UITableViewCellAccessoryNone;
        }
        LTTrack *track = item;
        cell.textLabel.text = track.title;
        NSMutableString *detail = [NSMutableString string];
        if (track.artist.length) [detail appendString:track.artist];
        if (track.duration > 0) {
            if (detail.length) [detail appendString:@"   "];
            [detail appendString:[self formatDuration:track.duration]];
        }
        cell.detailTextLabel.text = detail;
        if (track.thumbnailURL.length) {
            [cell setImageFromURL:track.thumbnailURL];
        } else {
            cell.imageView.image = nil;
        }
        cell.accessoryView = [self accessoryButtonForRow:indexPath.row];
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:BucketCellId];
    if (!cell) {
        cell = [[LTSimpleCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:BucketCellId];
        cell.textLabel.font = [UIFont boldSystemFontOfSize:16];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
        cell.detailTextLabel.textColor = [UIColor grayColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.imageView.image = nil;

    if ([item isKindOfClass:[LTLocalPlaylist class]]) {
        LTLocalPlaylist *playlist = item;
        cell.textLabel.text = playlist.name;
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%d track%@", (int)playlist.tracks.count, playlist.tracks.count == 1 ? @"" : @"s"];
        if (playlist.coverPath.length) {
            cell.imageView.image = [UIImage imageWithContentsOfFile:playlist.coverPath];
        } else if (playlist.tracks.count) {
            LTTrack *first = [playlist.tracks objectAtIndex:0];
            if (first.thumbnailURL.length) {
                NSString *artURL = [[LTYouTubeClient sharedClient] highResThumbnailURL:first.thumbnailURL];
                __weak UITableViewCell *weakCell = cell;
                [[LTYouTubeClient sharedClient] loadImageWithURL:artURL completion:^(UIImage *image) {
                    if (image) weakCell.imageView.image = image;
                }];
            }
        }
    } else {
        NSDictionary *bucket = item;
        NSArray *tracks = [bucket objectForKey:@"tracks"];
        NSString *name = [bucket objectForKey:@"name"];
        BOOL isArtist = (self.currentSegment == LTLibrarySegmentArtists);
        if (isArtist) {
            cell.textLabel.text = name;
            cell.accessibilityIdentifier = name;
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%d song%@", (int)tracks.count, tracks.count == 1 ? @"" : @"s"];
        } else {
            cell.textLabel.text = name;
            NSString *artist = [bucket objectForKey:@"artist"];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@   %d song%@",
                                         artist, (int)tracks.count, tracks.count == 1 ? @"" : @"s"];
        }
        NSString *avatarURL = isArtist ? [[LTPlaylistStore sharedStore] artistAvatarURLForName:name] : nil;
        if (avatarURL.length) {
            NSString *artURL = [[LTYouTubeClient sharedClient] channelAvatarURL:avatarURL size:120];
            __weak UITableViewCell *weakCell = cell;
            [[LTYouTubeClient sharedClient] loadImageWithURL:artURL completion:^(UIImage *image) {
                UITableViewCell *strongCell = weakCell;
                if (image && [strongCell.accessibilityIdentifier isEqualToString:name]) strongCell.imageView.image = image;
            }];
        } else {
            if (isArtist) [self resolveAvatarForArtistName:name];
            if (tracks.count) {
                LTTrack *first = [tracks objectAtIndex:0];
                if (first.thumbnailURL.length) {
                    NSString *artURL = [[LTYouTubeClient sharedClient] highResThumbnailURL:first.thumbnailURL];
                    __weak UITableViewCell *weakCell = cell;
                    [[LTYouTubeClient sharedClient] loadImageWithURL:artURL completion:^(UIImage *image) {
                        if (image) weakCell.imageView.image = image;
                    }];
                }
            }
        }
    }
    LTLog(@"TABPROF cell row=%d %.0fms", (int)indexPath.row, (CFAbsoluteTimeGetCurrent() - tRow) * 1000.0);
    return cell;
}

- (void)queueAvatarRowReload:(NSInteger)row {
    if (!self.pendingAvatarRows) self.pendingAvatarRows = [NSMutableIndexSet indexSet];
    [self.pendingAvatarRows addIndex:(NSUInteger)row];
    if (self.avatarReloadScheduled) return;
    self.avatarReloadScheduled = YES;
    __weak LTLibraryViewController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LTLibraryViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.avatarReloadScheduled = NO;
        [strongSelf flushAvatarRowReloads];
    });
}

- (void)flushAvatarRowReloads {
    NSIndexSet *pending = [self.pendingAvatarRows copy];
    [self.pendingAvatarRows removeAllIndexes];
    if (!pending.count) return;
    NSInteger rows = [self.tableView numberOfRowsInSection:0];
    NSMutableArray *paths = [NSMutableArray array];
    // The segment can change under us while avatars are in flight, so re-check
    // every index against what the table currently has.
    [pending enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
        if ((NSInteger)idx < rows) {
            [paths addObject:[NSIndexPath indexPathForRow:(NSInteger)idx inSection:0]];
        }
    }];
    if (!paths.count) return;
    [self.tableView reloadRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationNone];
}

- (void)resolveAvatarForArtistName:(NSString *)name {
    if (!name.length) return;
    NSString *key = [name lowercaseString];
    if ([self.attemptedArtistAvatars containsObject:key]) return;
    [self.attemptedArtistAvatars addObject:key];
    __weak LTLibraryViewController *weakSelf = self;
    [[LTYouTubeClient sharedClient] resolveArtistAvatarForName:name completion:^(NSString *avatarURL) {
        LTLibraryViewController *strongSelf = weakSelf;
        if (!strongSelf || !avatarURL.length) return;
        if (strongSelf.currentSegment != LTLibrarySegmentArtists) return;
        NSArray *items = [strongSelf currentItems];
        for (NSUInteger i = 0; i < items.count; i++) {
            id candidate = [items objectAtIndex:i];
            if (![candidate isKindOfClass:[NSDictionary class]]) continue;
            if (![[candidate objectForKey:@"name"] isEqualToString:name]) continue;
            [strongSelf queueAvatarRowReload:(NSInteger)i];
            break;
        }
    }];
}

// The row accessory has to reflect whether the song is actually on the device.
// This used to be an unconditional checkmark meaning "downloaded", which was
// true when the list was built from downloadedTracks alone but became a lie
// once playlist songs were admitted: a song you had merely put in a playlist
// got the same green tick, and tapping it did nothing because
// -rowRemoveTapped: is gated on isTrackDownloaded:.
//
// Now it is a tick that removes a download, and a bin that removes the song
// from the library. The bin is the important one: the library gains entries
// from downloads, from adding a song to a playlist, and from peer sync, and
// until now it could only grow - so a song removed from a playlist stayed in
// the library forever with no way out.
- (UIButton *)accessoryButtonForRow:(NSInteger)row {
    LTTrack *track = nil;
    NSArray *items = [self currentItems];
    if (row >= 0 && row < (NSInteger)items.count) {
        id candidate = [items objectAtIndex:(NSUInteger)row];
        if ([candidate isKindOfClass:[LTTrack class]]) track = candidate;
    }
    BOOL downloaded = track && [[LTPlaylistStore sharedStore] isTrackDownloaded:track];

    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(0, 0, 40, 32);
    UIImage *icon = downloaded ? [LTGraphics checkmarkIcon] : [LTGraphics removeIcon];
    [button setImage:[self scaledIcon:icon] forState:UIControlStateNormal];
    button.imageView.contentMode = UIViewContentModeCenter;
    button.tag = row;
    [button addTarget:self
                  action:downloaded ? @selector(rowRemoveTapped:) : @selector(rowRemoveFromLibraryTapped:)
        forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIImage *)scaledIcon:(UIImage *)image {
    if (!image) return nil;
    CGSize target = CGSizeMake(22.0f, 22.0f);
    UIGraphicsBeginImageContextWithOptions(target, NO, image.scale);
    CGFloat scale = MIN(target.width / image.size.width, target.height / image.size.height);
    CGFloat dw = image.size.width * scale;
    CGFloat dh = image.size.height * scale;
    CGRect rect = CGRectMake((target.width - dw) / 2.0f, (target.height - dh) / 2.0f, dw, dh);
    [image drawInRect:rect];
    UIImage *scaled = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return scaled;
}

- (void)rowRemoveFromLibraryTapped:(id)sender {
    UIButton *button = (UIButton *)sender;
    NSInteger row = button.tag;
    NSArray *items = [self currentItems];
    if (row < 0 || row >= (NSInteger)items.count) return;
    LTTrack *track = [items objectAtIndex:(NSUInteger)row];
    if (![track isKindOfClass:[LTTrack class]]) return;
    if ([[LTPlaylistStore sharedStore] isTrackDownloaded:track]) return;
    self.pendingRemoveTrack = track;
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Remove from Library"
                                                    message:[NSString stringWithFormat:@"Remove \"%@\" from your library? Playlists it is in are not affected.", track.title]
                                                   delegate:self
                                          cancelButtonTitle:@"Cancel"
                                          otherButtonTitles:@"Remove", nil];
    alert.tag = 621;
    [alert show];
}

- (void)rowRemoveTapped:(id)sender {
    UIButton *button = (UIButton *)sender;
    NSInteger row = button.tag;
    NSArray *items = [self currentItems];
    if (row < 0 || row >= (NSInteger)items.count) return;
    LTTrack *track = [items objectAtIndex:(NSUInteger)row];
    if (![[LTPlaylistStore sharedStore] isTrackDownloaded:track]) return;
    self.pendingRemoveTrack = track;
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Remove Download"
                                                    message:[NSString stringWithFormat:@"Remove \"%@\" from your offline downloads?", track.title]
                                                   delegate:self
                                          cancelButtonTitle:@"Cancel"
                                          otherButtonTitles:@"Remove", nil];
    alert.tag = 620;
    [alert show];
}

- (NSString *)formatDuration:(NSTimeInterval)duration {
    NSInteger seconds = (NSInteger)duration;
    return [NSString stringWithFormat:@"%d:%02d", (int)(seconds / 60), (int)(seconds % 60)];
}

#pragma mark - UITableViewDelegate

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return 58.0f;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return self.currentSegment == LTLibrarySegmentPlaylists;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.currentSegment != LTLibrarySegmentPlaylists) return UITableViewCellEditingStyleNone;
    if (indexPath.row >= (NSInteger)self.playlists.count) return UITableViewCellEditingStyleNone;
    return UITableViewCellEditingStyleDelete;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    if (indexPath.row >= (NSInteger)self.playlists.count) return;
    LTLocalPlaylist *playlist = [self.playlists objectAtIndex:(NSUInteger)indexPath.row];
    // Let the store drive the refresh. -deletePlaylist: broadcasts the change
    // and -storeDidChange: rebuilds the model from it, so that is the only path
    // that can be right.
    //
    // The previous version suppressed that notification across the prompt and
    // hand-patched self.playlists instead. Suppressing it is what left the row
    // on screen: the manual reload redrew from an array that still held the
    // playlist, and it only vanished on the next launch, when reloadModels read
    // the store afresh. Two refresh paths cannot both be right.
    __weak LTLibraryViewController *weakSelf = self;
    [LTPlaylistStore confirmDeletePlaylist:playlist presenting:self completion:^(BOOL deleted) {
        if (!deleted) return;
        [weakSelf refreshEmptyState];
    }];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSArray *items = [self currentItems];
    if (indexPath.row >= (NSInteger)items.count) return;
    id item = [items objectAtIndex:(NSUInteger)indexPath.row];

    if (self.currentSegment == LTLibrarySegmentSongs) {
        [LTPlayerController sharedController].queueSourceName = @"Library";
        [[LTPlayerController sharedController] playQueue:[self currentItems] atIndex:indexPath.row];
        [(LTTabBarController *)self.tabBarController showNowPlaying];
    } else if (self.currentSegment == LTLibrarySegmentPlaylists && [item isKindOfClass:[LTLocalPlaylist class]]) {
        LTLocalPlaylistDetailViewController *detail = [[LTLocalPlaylistDetailViewController alloc] initWithPlaylist:item];
        [self.navigationController pushViewController:detail animated:YES];
    } else if ([item isKindOfClass:[NSDictionary class]]) {
        NSDictionary *bucket = item;
        NSArray *tracks = [bucket objectForKey:@"tracks"];
        NSString *name = [bucket objectForKey:@"name"];
        LTLibrarySongsViewController *detail = [[LTLibrarySongsViewController alloc] initWithTracks:tracks title:name];
        [self.navigationController pushViewController:detail animated:YES];
    }}
#pragma mark - 3D Touch peek

// Only meaningful on the Playlists segment, so the segment is checked at peek
// time rather than when the coordinator is registered.
- (LTLocalPlaylist *)peekPlaylistAtIndexPath:(NSIndexPath *)indexPath {
    if (self.currentSegment != LTLibrarySegmentPlaylists) return nil;
    if ((NSUInteger)indexPath.row >= self.playlists.count) return nil;
    return [self.playlists objectAtIndex:(NSUInteger)indexPath.row];
}

- (void)peekCommitPlaylist:(LTLocalPlaylist *)playlist {
    if (!playlist.identifier.length) return;
    LTLocalPlaylistDetailViewController *detail = [[LTLocalPlaylistDetailViewController alloc] initWithPlaylist:playlist];
    [self.navigationController pushViewController:detail animated:YES];
}
- (void)showPlaylistsSegment {
    self.segControl.selectedSegmentIndex = LTLibrarySegmentPlaylists;
    self.currentSegment = LTLibrarySegmentPlaylists;
    [self reloadForSegment];
}
- (LTTrack *)peekSongAtIndexPath:(NSIndexPath *)indexPath {
    NSArray *rows = self.songs;
    if ((NSUInteger)indexPath.row >= rows.count) return nil;
    id item = [rows objectAtIndex:(NSUInteger)indexPath.row];
    return [item isKindOfClass:[LTTrack class]] ? (LTTrack *)item : nil;
}
// A table can show playlists (Playlists segment) and songs (Songs segment), so
// one preview serves both: playlist rows peek the playlist, everything else
// falls through to the artwork peek. Two coordinators on one table view would
// leave UIKit to choose between them.
- (UIViewController *)peekViewControllerAtPoint:(CGPoint)point {
    NSIndexPath *indexPath = [self.tableView indexPathForRowAtPoint:point];
    if (!indexPath) return nil;

    LTLocalPlaylist *playlist = [self peekPlaylistAtIndexPath:indexPath];
    if (playlist) return [[LTPlaylistPeekViewController alloc] initWithPlaylist:playlist];

    LTTrack *track = [self peekSongAtIndexPath:indexPath];
    if (track) {
        UIImage *art = [LTPeekCoordinator artworkForRowAtIndexPath:indexPath inTableView:self.tableView];
        return [[LTArtworkPeekViewController alloc] initWithTrack:track image:art];
    }
    return nil;
}

- (void)handlePeekCommit:(UIViewController *)peek {
    if (![peek isKindOfClass:[LTPlaylistPeekViewController class]]) return;
    [self peekCommitPlaylist:[(LTPlaylistPeekViewController *)peek playlist]];
}

@end