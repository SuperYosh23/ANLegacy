#import "LTSettingsViewController.h"
#import "LTDohResolver.h"
#import "LTLocalSocksProxy.h"
#import "LTWarpRegister.h"
#import "LTWarpProbe.h"
#import "LTLog.h"
#import "LTPlaylistStore.h"
#import "LTPlayerController.h"
#import "LTP2PSync.h"
#import "LTDownloadQueueViewController.h"
#import "LTTransitionSettings.h"
#import "LTTransitionSpeedViewController.h"
#import "LTRecentsTileSizeViewController.h"
#import "LTOneHandedMode.h"
#import "LTAppIcon.h"
#import "LTSleepTimer.h"
#import "LTLyricsSettings.h"
#import "LTLyricsOffsetViewController.h"
#import "LTTheme.h"
#import "LTOneHandedModeViewController.h"
#import "LTWebExporter.h"
#import "LTPlaylistSelectViewController.h"
#import "LTHomeViewController.h"
#import "LTDebugMenuViewController.h"
#import "LTiPodViewController.h"
#import "LTHaptics.h"
#import "LTHapticStrengthViewController.h"
#import "LTLog.h"

typedef NS_ENUM(NSInteger, LTSettingsSection) {
    LTSettingsSectionPlayback = 0,
    LTSettingsSectionAppearance,
    LTSettingsSectionData,
    LTSettingsSectionNetwork,
    LTSettingsSectionAbout,
    LTSettingsSectionCredits,
};

@interface LTSettingsViewController () <UITableViewDataSource, UITableViewDelegate, UIAlertViewDelegate, UIActionSheetDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UISwitch *awakeSwitch;
@property (nonatomic, strong) UISwitch *kbpsSwitch;
@property (nonatomic, strong) UISwitch *bgSwitch;
@property (nonatomic, strong) UISwitch *animSwitch;
@property (nonatomic, strong) UISwitch *ipodSwitch;
@property (nonatomic, strong) UISwitch *dohSwitch;
@property (nonatomic, strong) UIAlertView *progressAlert;
@property (nonatomic, assign) BOOL refreshingMetadata;
@property (nonatomic, assign) NSInteger versionTapCount;
@end

@implementation LTSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self respondsToSelector:@selector(setEdgesForExtendedLayout:)]) {
        self.edgesForExtendedLayout = UIRectEdgeNone;
    }
    self.title = @"Settings";
    self.view.backgroundColor = [LTTheme groupedBackground];

    CGRect bounds = self.view.bounds;
    self.tableView = [[UITableView alloc] initWithFrame:CGRectMake(0, 0, bounds.size.width, bounds.size.height)
                                                  style:UITableViewStyleGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.backgroundColor = [LTTheme groupedBackground];
    [self.view addSubview:self.tableView];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTheme];
    [self.tableView reloadData];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self applyTheme];
    [self.tableView reloadData];
}

- (void)applyTheme {
    self.view.backgroundColor = [LTTheme groupedBackground];
    self.tableView.backgroundColor = [LTTheme groupedBackground];
}

#pragma mark - Controls

- (UISwitch *)awakeSwitch {
    if (!_awakeSwitch) {
        _awakeSwitch = [[UISwitch alloc] init];
        _awakeSwitch.on = [[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepAwake"];
        [_awakeSwitch addTarget:self action:@selector(awakeChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _awakeSwitch;
}

- (void)awakeChanged:(id)sender {
    [[NSUserDefaults standardUserDefaults] setBool:self.awakeSwitch.on forKey:@"LTKeepAwake"];
    BOOL playing = [[LTPlayerController sharedController] isPlaying];
    [[UIApplication sharedApplication] setIdleTimerDisabled:(self.awakeSwitch.on && playing)];
}

- (UISwitch *)kbpsSwitch {
    if (!_kbpsSwitch) {
        _kbpsSwitch = [[UISwitch alloc] init];
        _kbpsSwitch.on = [[NSUserDefaults standardUserDefaults] boolForKey:@"LTShowKbpsCounter"];
        [_kbpsSwitch addTarget:self action:@selector(kbpsChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _kbpsSwitch;
}

- (void)kbpsChanged:(id)sender {
    [[NSUserDefaults standardUserDefaults] setBool:self.kbpsSwitch.on forKey:@"LTShowKbpsCounter"];
}

- (UISwitch *)bgSwitch {
    if (!_bgSwitch) {
        _bgSwitch = [[UISwitch alloc] init];
        _bgSwitch.on = [self artworkBackgroundEnabled];
        [_bgSwitch addTarget:self action:@selector(bgChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _bgSwitch;
}

- (void)bgChanged:(id)sender {
    [[NSUserDefaults standardUserDefaults] setBool:self.bgSwitch.on forKey:@"LTPlayerArtworkBackground"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (BOOL)artworkBackgroundEnabled {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:@"LTPlayerArtworkBackground"] == nil) {
        BOOL modern = ([UIDevice currentDevice].systemVersion.intValue >= 7);
        [defaults setBool:modern forKey:@"LTPlayerArtworkBackground"];
        [defaults synchronize];
        return modern;
    }
    return [defaults boolForKey:@"LTPlayerArtworkBackground"];
}

- (UISwitch *)animSwitch {
    if (!_animSwitch) {
        _animSwitch = [[UISwitch alloc] init];
        _animSwitch.on = [LTTransitionSettings animationsEnabled];
        [_animSwitch addTarget:self action:@selector(animChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _animSwitch;
}

- (void)animChanged:(id)sender {
    [LTTransitionSettings setAnimationsEnabled:self.animSwitch.on];
}

- (UISwitch *)ipodSwitch {
    if (!_ipodSwitch) {
        _ipodSwitch = [[UISwitch alloc] init];
        _ipodSwitch.on = [LTiPodViewController isEnabled];
        [_ipodSwitch addTarget:self action:@selector(ipodChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _ipodSwitch;
}

- (void)ipodChanged:(id)sender {
    [LTiPodViewController setEnabled:self.ipodSwitch.on];
    [LTiPodViewController applyiPodModeAnimated:YES];
}

#pragma mark - Network (DoH unblock)

- (UISwitch *)dohSwitch {
    if (!_dohSwitch) {
        _dohSwitch = [[UISwitch alloc] init];
        _dohSwitch.on = [LTDohResolver isEnabled];
        [_dohSwitch addTarget:self action:@selector(dohChanged:) forControlEvents:UIControlEventValueChanged];
    }
    return _dohSwitch;
}

- (void)dohChanged:(id)sender {
    BOOL on = self.dohSwitch.on;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:on forKey:[LTDohResolver enabledDefaultsKey]];
    [ud setBool:on forKey:[LTLocalSocksProxy enabledDefaultsKey]];
    if (on) {
        [LTLocalSocksProxy start];
        LTLog(@"DoH toggled ON; socks running=%d port=%u", [LTLocalSocksProxy isRunning], [LTLocalSocksProxy port]);
    } else {
        [LTLocalSocksProxy stop];
        LTLog(@"DoH toggled OFF");
    }
    [self.tableView reloadData];
}

// Runs off the main thread: both gethostbyname and the DoH request block.
- (void)runNetworkDiagnostics {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // googlevideo.com is the host that actually streams media, so it is the
        // one whose resolution decides whether DoH can help playback at all.
        // youtube.com is only the API/metadata host. cloudflare-dns.com tells us
        // whether the DoH endpoint itself is reachable from this network.
        NSArray *hosts = @[@"googlevideo.com", @"youtube.com", @"cloudflare-dns.com"];
        NSMutableArray *lines = [NSMutableArray array];
        for (NSString *h in hosts) {
            [lines addObject:[LTDohResolver diagnose:h]];
        }
        [lines addObject:[NSString stringWithFormat:@"SOCKS relay: %@",
                          [LTLocalSocksProxy isRunning]
                              ? [NSString stringWithFormat:@"running on 127.0.0.1:%u", [LTLocalSocksProxy port]]
                              : @"stopped"]];
        NSString *verdict = [lines componentsJoinedByString:@"\n\n"];
        LTLog(@"DIAG RESULT\n%@", verdict);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertView *v = [[UIAlertView alloc] init];
            v.title = @"Network Diagnostics";
            v.message = verdict;
            [v addButtonWithTitle:@"OK"];
            [v show];
        });
    });
}

// Real WARP registration over pinned TLS. Unlike the old reachability probe --
// which sent a handshake to an unregistered peer and read the silence as a
// verdict -- this actually talks to Cloudflare and gets a real config back, so a
// success here means the TLS trust fix and the endpoint both work on iOS 6.
//
// Runs on a background queue and shows the verdict on screen, because on a
// blocking network the log cannot be pulled over SSH.
- (void)runWarpRegistrationTest {
    UIAlertView *busy = [[UIAlertView alloc] init];
    busy.title = @"WARP Registration";
    busy.message = @"Registering with Cloudflare WARP over pinned TLS (up to 30s)...";
    [busy addButtonWithTitle:@"Cancel"];
    [busy show];

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSError *err = nil;
        LTWarpConfig *cfg = [LTWarpRegister registerOrLoadExisting:&err];
        NSString *verdict;
        if (cfg) {
            verdict = [NSString stringWithFormat:
                       @"Registered OK\n\nclient: %@\npeer: %@\nendpoint: %@:%ld\ninterface: %@\naccount: %@",
                       cfg.clientId, cfg.peerPublicKeyB64, cfg.endpointV4,
                       (long)cfg.port, cfg.interfaceV4, cfg.accountId];
        } else {
            verdict = [NSString stringWithFormat:@"Registration failed:\n%@",
                       err ? [err localizedDescription] : @"unknown error"];
        }
        LTLog(@"WARP REGISTRATION\n%@", verdict);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertView *v = [[UIAlertView alloc] init];
            v.title = @"WARP Registration";
            v.message = verdict;
            [v addButtonWithTitle:@"OK"];
            [v show];
        });
    });
}

// Measures what this device can actually do on the network it is currently on.
// Everything measured from the Linux host was measured on a different network,
// so these results are the ones that count. Shows the verdict on screen because
// on a blocking network SSH is unavailable and the log cannot be pulled.
- (void)runWarpProbe {
    UIAlertView *busy = [[UIAlertView alloc] init];
    busy.title = @"WARP Network Probe";
    busy.message = @"Testing UDP, WireGuard handshake and TCP control (up to ~20s)...";
    [busy addButtonWithTitle:@"Cancel"];
    [busy show];

    [LTWarpProbe runAllWithCompletion:^(NSString *report) {
        UIAlertView *v = [[UIAlertView alloc] init];
        v.title = @"WARP Network Probe";
        v.message = report;
        [v addButtonWithTitle:@"OK"];
        [v show];
    }];
}

#pragma mark - Storage

- (void)clearDownloadsTapped {
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Clear Offline Downloads"
                                                    message:@"This removes all downloaded tracks from the device. Streaming is not affected."
                                                   delegate:self
                                          cancelButtonTitle:@"Cancel"
                                          otherButtonTitles:@"Clear", nil];
    alert.tag = 900;
    [alert show];
}

- (void)clearOfflineFiles {
    LTPlaylistStore *store = [LTPlaylistStore sharedStore];
    NSError *error = nil;
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[store audioDirectory] error:&error];
    if ([files isKindOfClass:[NSArray class]]) {
        for (NSString *name in files) {
            if (![name hasSuffix:@".m4a"] && ![name hasSuffix:@".mp4"]) continue;
            NSString *path = [[store audioDirectory] stringByAppendingPathComponent:name];
            [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        }
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LTPlaylistsDidChangeNotification object:store];
    [self.tableView reloadData];
}

- (void)clearSearchHistoryTapped {
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Clear Search History"
                                                    message:@"Remove all saved search terms?"
                                                   delegate:self
                                          cancelButtonTitle:@"Cancel"
                                          otherButtonTitles:@"Clear", nil];
    alert.tag = 903;
    [alert show];
}

- (void)resetStatsTapped {
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Reset Listening Stats"
                                                    message:@"This clears the Stats screen, the most-played list, the listening counter, any stats synced from other devices, and listening history. This cannot be undone."
                                                   delegate:self
                                          cancelButtonTitle:@"Cancel"
                                          otherButtonTitles:@"Reset", nil];
    alert.tag = 902;
    [alert show];
}

- (void)resetListeningStats {
    LTPlaylistStore *store = [LTPlaylistStore sharedStore];
    [store clearListeningStats];
    [self.tableView reloadData];
}

#pragma mark - Metadata refresh

- (void)refreshMetadataTapped {
    if (self.refreshingMetadata) return;
    NSInteger count = [[LTPlaylistStore sharedStore] offlineTrackCount];
    if (!count) {
        UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"No Offline Songs"
                                                        message:@"Download some tracks to a playlist first."
                                                       delegate:nil
                                              cancelButtonTitle:@"OK"
                                              otherButtonTitles:nil];
        [alert show];
        return;
    }
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Refresh Metadata"
                                                    message:[NSString stringWithFormat:@"Re-fetch titles, artists, durations and full-res album art for %d offline track(s)?", (int)count]
                                                   delegate:self
                                          cancelButtonTitle:@"Cancel"
                                          otherButtonTitles:@"Refresh", nil];
    alert.tag = 901;
    [alert show];
}

- (void)startMetadataRefresh {
    self.refreshingMetadata = YES;
    LTPlaylistStore *store = [LTPlaylistStore sharedStore];
    NSInteger total = [store offlineTrackCount];
    __weak LTSettingsViewController *weakSelf = self;
    [store refreshOfflineMetadataWithProgress:^(NSInteger done, NSInteger totalItems) {
        LTSettingsViewController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.progressAlert) return;
        strongSelf.progressAlert.message = [NSString stringWithFormat:@"Updating %d of %d…", (int)done, (int)totalItems];
    } completion:^(NSInteger updated, NSInteger failed) {
        LTSettingsViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.refreshingMetadata = NO;
        [strongSelf.progressAlert dismissWithClickedButtonIndex:0 animated:NO];
        strongSelf.progressAlert = nil;
        [strongSelf.tableView reloadData];
        NSString *message = failed
            ? [NSString stringWithFormat:@"Updated %d track(s). %d failed — try again later.", (int)updated, (int)failed]
            : [NSString stringWithFormat:@"Updated %d track(s), including full-res album art.", (int)updated];
        UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Refresh Complete"
                                                        message:message
                                                       delegate:nil
                                              cancelButtonTitle:@"OK"
                                              otherButtonTitles:nil];
        [alert show];
    }];
    UIAlertView *progress = [[UIAlertView alloc] initWithTitle:@"Refreshing"
                                                       message:[NSString stringWithFormat:@"Updating 0 of %d…", (int)total]
                                                      delegate:nil
                                             cancelButtonTitle:nil
                                             otherButtonTitles:nil];
    [progress show];
    self.progressAlert = progress;
}

#pragma mark - Web export

- (void)exportToWebTapped {
    LTPlaylistStore *store = [LTPlaylistStore sharedStore];
    NSInteger count = [store offlineFileCount];
    if (!count) {
        UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Nothing to Export"
                                                        message:@"Download some tracks to a playlist first, then you can create an AN Mini instance."
                                                       delegate:nil
                                              cancelButtonTitle:@"OK"
                                              otherButtonTitles:nil];
        [alert show];
        return;
    }

    // Only offer playlists that actually contain downloaded tracks.
    NSMutableArray *eligible = [NSMutableArray array];
    for (LTLocalPlaylist *p in store.playlists) {
        BOOL hasDownloaded = NO;
        for (LTTrack *t in p.tracks) {
            if ([store isTrackDownloaded:t]) { hasDownloaded = YES; break; }
        }
        if (hasDownloaded) [eligible addObject:p];
    }
    if (!eligible.count) {
        UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Nothing to Export"
                                                        message:@"Download some tracks to a playlist first, then you can create an AN Mini instance."
                                                       delegate:nil
                                              cancelButtonTitle:@"OK"
                                              otherButtonTitles:nil];
        [alert show];
        return;
    }

    __weak LTSettingsViewController *weakSelf = self;
    LTPlaylistSelectViewController *picker =
        [[LTPlaylistSelectViewController alloc] initWithPlaylists:eligible
                                                       completion:^(NSArray *identifiers, BOOL cancelled) {
        LTSettingsViewController *strongSelf = weakSelf;
        [strongSelf dismissViewControllerAnimated:YES completion:NULL];
        if (!strongSelf || cancelled) return;
        [strongSelf startWebExportWithPlaylists:identifiers];
    }];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
    [self presentViewController:nav animated:YES completion:NULL];
}

- (void)startWebExportWithPlaylists:(NSArray *)identifiers {
    UIAlertView *progress = [[UIAlertView alloc] initWithTitle:@"Creating AN Mini"
                                                       message:@"Downloading missing artwork, then packaging your tracks…"
                                                      delegate:nil
                                             cancelButtonTitle:nil
                                             otherButtonTitles:nil];
    [progress show];
    self.progressAlert = progress;

    __weak LTSettingsViewController *weakSelf = self;
    [[LTWebExporter sharedExporter] exportWithSelectedPlaylists:identifiers
        completion:^(NSString *outDir, NSError *error) {
            LTSettingsViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf.progressAlert dismissWithClickedButtonIndex:0 animated:NO];
            strongSelf.progressAlert = nil;
            NSString *title;
            NSString *message;
            if (outDir) {
                title = @"AN Mini Created";
                message = [NSString stringWithFormat:@"Your audioNINJA Mini was written to:\n%@\n\nCopy that folder to any computer or phone, then open its index.html to listen. It works fully offline.", outDir];
            } else {
                title = @"Create Failed";
                message = error.localizedDescription ?: @"Something went wrong while creating your AN Mini.";
            }
            UIAlertView *alert = [[UIAlertView alloc] initWithTitle:title
                                                            message:message
                                                           delegate:nil
                                                  cancelButtonTitle:@"OK"
                                                  otherButtonTitles:nil];
            [alert show];
        }];
}

#pragma mark - UIAlertViewDelegate

- (void)presentIconPicker {
    UIAlertView *sheet = [[UIAlertView alloc] initWithTitle:@"App Icon"
                                                   message:@"Pick which icon revision shows on the Home Screen. iOS will confirm the change."
                                                  delegate:self
                                         cancelButtonTitle:@"Cancel"
                                         otherButtonTitles:@"Classic", @"Rounded", @"Modern", nil];
    sheet.tag = 950;
    [sheet show];
}

- (NSString *)lyricsOffsetLabel {
    double seconds = LTLyricsOffset();
    if (fabs(seconds) < 0.05) return @"Synced";
    return [NSString stringWithFormat:@"%+.1fs", seconds];
}

- (NSString *)sleepTimerLabel {
    NSInteger left = [[LTSleepTimer shared] remainingMinutes];
    if (left <= 0) return @"Off";
    return [NSString stringWithFormat:@"%ld min left", (long)left];
}

- (void)presentSleepTimerPicker {
    NSInteger left = [[LTSleepTimer shared] remainingMinutes];
    UIAlertView *sheet = [[UIAlertView alloc] initWithTitle:@"Sleep Timer"
                                                   message:@"Playback will pause when the timer runs out."
                                                  delegate:self
                                         cancelButtonTitle:@"Cancel"
                                         otherButtonTitles:@"Off", @"15 min", @"30 min", @"45 min", @"60 min", @"90 min", nil];
    sheet.tag = 951;
    (void)left;
    [sheet show];
}

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    if (alertView.tag == 951) {
        // Buttons: 0 Cancel, then Off / 15 / 30 / 45 / 60 / 90 minutes.
        static const NSInteger minutes[] = {0, 15, 30, 45, 60, 90};
        if (buttonIndex >= 1 && buttonIndex <= 6) {
            [[LTSleepTimer shared] startWithMinutes:minutes[buttonIndex - 1]];
            [self.tableView reloadData];
        }
        return;
    }
    if (alertView.tag == 950) {
        NSString *name = nil;
        if (buttonIndex == 1) name = [LTAppIcon classicIconName];
        else if (buttonIndex == 2) name = [LTAppIcon roundedIconName];
        else if (buttonIndex == 3) name = [LTAppIcon modernIconName];
        if (buttonIndex >= 1) {
            [LTAppIcon applyIconNamed:name];
            [self.tableView reloadData];
        }
        return;
    }
    if (alertView.tag == 900 && buttonIndex == 1) {
        [self clearOfflineFiles];
    }
    if (alertView.tag == 901 && buttonIndex == 1) {
        [self startMetadataRefresh];
    }
    if (alertView.tag == 902 && buttonIndex == 1) {
        [self resetListeningStats];
    }
    if (alertView.tag == 903 && buttonIndex == 1) {
        [[LTPlaylistStore sharedStore] clearSearchHistory];
        [self.tableView reloadData];
    }
}

- (NSString *)speedLabel {
    CGFloat multiplier = [LTTransitionSettings speedMultiplier];
    return [NSString stringWithFormat:@"%.1fx", multiplier];
}

- (NSString *)tileSizeLabel {
    CGFloat width = [[NSUserDefaults standardUserDefaults] floatForKey:@"LTHomeTileSize"];
    if (width < kHomeTileMinWidth || width > kHomeTileMaxWidth) {
        width = kHomeTileMinWidth;
    }
    return [NSString stringWithFormat:@"%.0f pt", width];
}

- (void)handleVersionTap {
    self.versionTapCount++;
    if (self.versionTapCount >= 5) {
        self.versionTapCount = 0;
        LTDebugMenuViewController *vc = [[LTDebugMenuViewController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
    }
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

// The icon picker is appended after whatever the last appearance row happens to
// be, so it never shifts the indices of the existing rows.
- (NSInteger)appearanceRowCount {
    NSInteger count = [LTOneHandedMode isSupported] ? 6 : 5;
    if ([LTAppIcon isPickerSupported]) count += 1;
    return count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case LTSettingsSectionPlayback: return @"Playback options";
        case LTSettingsSectionAppearance: return @"Appearance options";
        case LTSettingsSectionData: return @"Data management";
        case LTSettingsSectionNetwork: return @"Network";
        case LTSettingsSectionAbout: return @"About";
        case LTSettingsSectionCredits: return @"Credits";
        default: return @"";
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case LTSettingsSectionPlayback: return 5;
        case LTSettingsSectionAppearance: return [self appearanceRowCount];
        case LTSettingsSectionData: return 8;
        case LTSettingsSectionNetwork: return 4;
        case LTSettingsSectionAbout: return 2;
        case LTSettingsSectionCredits: return 2;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *CellId = @"LTSettingsCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:CellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:CellId];
    }
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.textColor = [LTTheme text];

    switch (indexPath.section) {
        case LTSettingsSectionPlayback: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"Keep Screen Awake";
                cell.accessoryView = [self awakeSwitch];
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Show kbps Counter";
                cell.accessoryView = [self kbpsSwitch];
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"Sleep Timer";
                cell.detailTextLabel.text = [self sleepTimerLabel];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 3) {
                cell.textLabel.text = @"Lyrics Offset";
                cell.detailTextLabel.text = [self lyricsOffsetLabel];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else {
                cell.textLabel.text = @"Haptic Strength";
                cell.detailTextLabel.text = [LTHaptics currentStrengthLabel];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            }
            break;
        }
        case LTSettingsSectionAppearance: {
            if ([LTAppIcon isPickerSupported] && indexPath.row == [self appearanceRowCount] - 1) {
                cell.textLabel.text = @"App Icon";
                cell.detailTextLabel.text = [LTAppIcon currentIconLabel];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 0) {
                cell.textLabel.text = @"Album Art Background";
                cell.detailTextLabel.text = @"";
                cell.accessoryView = [self bgSwitch];
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Enable Animations";
                cell.detailTextLabel.text = @"";
                cell.accessoryView = [self animSwitch];
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"Transition Speed";
                cell.detailTextLabel.text = [self speedLabel];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 3) {
                cell.textLabel.text = @"iPod Mode";
                cell.detailTextLabel.text = @"";
                cell.accessoryView = [self ipodSwitch];
            } else if (indexPath.row == 4) {
                cell.textLabel.text = @"Recents Tile Size";
                cell.detailTextLabel.text = [self tileSizeLabel];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else {
                cell.textLabel.text = @"One-Handed Mode";
                cell.detailTextLabel.text = [LTOneHandedMode currentLabel];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            }
            break;
        }
        case LTSettingsSectionData: {
            LTPlaylistStore *store = [LTPlaylistStore sharedStore];
            if (indexPath.row == 0) {
                cell.textLabel.text = @"Download Queue";
                NSInteger pending = [store pendingDownloadCount];
                cell.detailTextLabel.text = pending ? [NSString stringWithFormat:@"%d waiting", (int)pending] : @"Empty";
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Offline Downloads";
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%d files", (int)[store offlineFileCount]];
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"Sync with Another Device";
                cell.detailTextLabel.text = @"";
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 3) {
                cell.textLabel.text = @"Refresh Metadata & Artwork";
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 4) {
                cell.textLabel.text = @"Create AN Mini Instance (BETA)";
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 5) {
                cell.textLabel.text = @"Clear Offline Downloads";
                cell.textLabel.textColor = [UIColor redColor];
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 6) {
                cell.textLabel.text = @"Reset Listening Stats";
                cell.textLabel.textColor = [UIColor redColor];
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else {
                cell.textLabel.text = @"Clear Search History";
                cell.textLabel.textColor = [UIColor redColor];
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            }
            break;
        }
        case LTSettingsSectionNetwork: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"YouTube Unblock (DoH)";
                cell.detailTextLabel.text = @"";
                cell.accessoryView = [self dohSwitch];
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"Run Network Diagnostics";
                cell.detailTextLabel.text = @"";
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"Test WARP Registration";
                cell.detailTextLabel.text = @"";
                cell.accessoryView = nil;
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            } else {
                cell.textLabel.text = @"WARP Network Probe";
                cell.detailTextLabel.text = @"";
                cell.accessoryView = nil;
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            }
            break;
        }
        case LTSettingsSectionAbout: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"App";
                cell.detailTextLabel.text = @"audioNINJA mobile";
            } else {
                cell.textLabel.text = @"Version";
                NSString *version = [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"];
                cell.detailTextLabel.text = version.length ? version : @"0.1.0";
            }
            cell.accessoryView = nil;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        }
        case LTSettingsSectionCredits: {
            NSArray *names = @[ @"SuperYosh23", @"OpenCode" ];
            NSArray *roles = @[ @"App concept and design", @"AI Coding Agent" ];
            cell.textLabel.text = [names objectAtIndex:(NSUInteger)indexPath.row];
            cell.detailTextLabel.text = [roles objectAtIndex:(NSUInteger)indexPath.row];
            cell.accessoryView = nil;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.detailTextLabel.textColor = [LTTheme secondaryText];
            break;
        }
        default:
            break;
    }
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == LTSettingsSectionNetwork) {
        if (indexPath.row == 1) {
            [self runNetworkDiagnostics];
        } else if (indexPath.row == 2) {
            [self runWarpRegistrationTest];
        } else {
            [self runWarpProbe];
        }
        return;
    }
    if (indexPath.section == LTSettingsSectionPlayback && indexPath.row == 2) {
        [self presentSleepTimerPicker];
        return;
    }
    if (indexPath.section == LTSettingsSectionPlayback && indexPath.row == 3) {
        [self.navigationController pushViewController:[[LTLyricsOffsetViewController alloc] init] animated:YES];
        return;
    }
    if (indexPath.section == LTSettingsSectionPlayback && indexPath.row == 4) {
        [self.navigationController pushViewController:[[LTHapticStrengthViewController alloc] init] animated:YES];
        return;
    }
    if (indexPath.section == LTSettingsSectionAbout && indexPath.row == 1) {
        [self handleVersionTap];
        return;
    }
    if (indexPath.section == LTSettingsSectionAppearance) {
        if ([LTAppIcon isPickerSupported] && indexPath.row == [self appearanceRowCount] - 1) {
            [self presentIconPicker];
        } else if (indexPath.row == 2) {
            LTTransitionSpeedViewController *vc = [[LTTransitionSpeedViewController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        } else if (indexPath.row == 4) {
            LTRecentsTileSizeViewController *vc = [[LTRecentsTileSizeViewController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        } else if (indexPath.row == 5 && [LTOneHandedMode isSupported]) {
            LTOneHandedModeViewController *vc = [[LTOneHandedModeViewController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
        return;
    }
    if (indexPath.section == LTSettingsSectionData) {
        if (indexPath.row == 0) {
            LTDownloadQueueViewController *queue = [[LTDownloadQueueViewController alloc] init];
            [self.navigationController pushViewController:queue animated:YES];
        } else if (indexPath.row == 2) {
            [LTP2PSync beginFromViewController:self];
        } else if (indexPath.row == 3) {
            [self refreshMetadataTapped];
        } else if (indexPath.row == 4) {
            [self exportToWebTapped];
        } else if (indexPath.row == 5) {
            [self clearDownloadsTapped];
        } else if (indexPath.row == 6) {
            [self resetStatsTapped];
        } else if (indexPath.row == 7) {
            [self clearSearchHistoryTapped];
        }
        return;
    }
}

@end
