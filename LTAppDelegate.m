#import "LTAppDelegate.h"
#import "LTSearchViewController.h"
#import "LTLibraryViewController.h"
#import "LTHomeViewController.h"
#import "LTSettingsViewController.h"
#import "LTPlayerViewController.h"
#import "LTPlayerController.h"
#import "LTLastFmScrobbler.h"
#import "LTPlaylistStore.h"
#import "LTTabBarController.h"
#import "LTSplitContainerViewController.h"
#import "LTGraphics.h"
#import "LTDebugSettings.h"
#import "LTiPodViewController.h"
#import "LTWebShellViewController.h"
#import "LTOneHandedMode.h"
#import "LTAppIcon.h"
#import "LTLog.h"
// For LTTempDirectory(), used by the crash handler below. LTLog.h no longer
// re-exports this: it was only ever reaching here by accident.
#import "LTFilePaths.h"
// For LTTheme refreshAppearance, which invalidates the cached appearance probe.
#import "LTTheme.h"
#import "LTCardNavBar.h"
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>

@interface LTAppDelegate ()
@property (nonatomic, assign) BOOL remoteCommandsEnabled;
@property (nonatomic, strong) NSTimer *mainThreadHeartbeat;
@property (nonatomic, assign) CFAbsoluteTime lastHeartbeat;
@end

@implementation LTAppDelegate

static void LTUncaughtExceptionHandler(NSException *e) {
    NSString *path = [LTTempDirectory() stringByAppendingPathComponent:@"lt_crash.txt"];
    NSString *text = [NSString stringWithFormat:@"REASON: %@\nNAME: %@\nCALLSTACK:\n%@\n",
                      e.reason, e.name, [e callStackSymbols]];
    [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    LTLog(@"UNCAUGHT EXCEPTION %@ %@\n%@", e.name, e.reason, e.callStackSymbols);
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    NSSetUncaughtExceptionHandler(&LTUncaughtExceptionHandler);
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback error:NULL];
    [session setActive:YES error:NULL];
    LTLog(@"APP didFinishLaunching");
    // Start the loopback SOCKS relay if the user enabled it. It is harmless when
    // off and idle (one listening socket on 127.0.0.1) when on.
    // LTTheme caches its appearance probe (see LTTheme). One observer here covers
    // every view controller, rather than each of them having to invalidate. By
    // string so this compiles against the old SDKs the app builds with.
    [[NSNotificationCenter defaultCenter] addObserverForName:@"UITraitCollectionDidChangeNotification"
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        [LTTheme refreshAppearance];
    }];
    // TEMP instrumentation: a main-thread heartbeat. The point is to catch the
    // gap between "user taps a tab" and "-didSelectViewController: is entered" —
    // if the main thread is busy, the touch event just waits in the queue and
    // none of the timing probes inside the tab controller can see it.
    self.mainThreadHeartbeat = [NSTimer scheduledTimerWithTimeInterval:0.05
                                                              target:self
                                                            selector:@selector(mainThreadHeartbeatTick:)
                                                            userInfo:nil
                                                             repeats:YES];
    self.lastHeartbeat = CFAbsoluteTimeGetCurrent();
    [[UIApplication sharedApplication] beginReceivingRemoteControlEvents];
    [self setupRemoteCommandCenter];
    [self becomeFirstResponder];

    self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    // The status bar area is painted by the window, so a window that is not the
    // theme's background shows as a black band at the top of the screen.
    self.window.backgroundColor = [LTTheme background];

    if ([LTiPodViewController isEnabled]) {
        self.window.rootViewController = [[LTiPodViewController alloc] init];
    } else {
        self.window.rootViewController = [LTAppDelegate rootViewControllerForTheme];
    }
    // The root view fills the window, so it - not the window - is what shows
    // behind the status bar. Without this the bar sits on a black band.
    self.window.rootViewController.view.backgroundColor = [LTTheme background];
    
    // Set status bar background and style based on theme
    {
        UIView *statusBar = [[[UIApplication sharedApplication] valueForKey:@"statusBarWindow"] valueForKey:@"statusBar"];
        if ([statusBar respondsToSelector:@selector(setBackgroundColor:)]) {
            statusBar.backgroundColor = [LTTheme statusBarBackgroundColor];
        }
        [[UIApplication sharedApplication] setStatusBarStyle:[LTTheme statusBarStyle]];
    }
    
    [self.window makeKeyAndVisible];
    [LTAppDelegate applyDisplayModeAnimated:NO];
    [LTAppDelegate installQuickActions];
    [LTLastFmScrobbler sharedScrobbler];
    [[LTLastFmScrobbler sharedScrobbler] flushPendingScrobbles];
    [self logRootHierarchy];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(themeDidChange:)
                                                 name:LTThemeDidChangeNotification
                                               object:nil];
    return YES;
}

// The root for the selected theme.
//
// Native is the app as it has always been. The modern pair are served by a web
// view running the desktop app's UI, which is why the modern themes are gated
// to devices that can run one.
//
// iPod mode is not a theme and is handled by the caller, not here: it has its
// own chrome and deliberately does not follow the theme.
+ (UIViewController *)rootViewControllerForTheme {
    // The modern themes are the native app, restyled. They used to be the
    // desktop app's web UI served in a web view, which was abandoned: iOS 9's
    // WebKit has no CSS custom properties, no modules, no fetch and no flexbox
    // gap, and every one of those had to be worked around. The native screens
    // already exist and already work, so they are simply painted with the
    // desktop app's Material 3 palette instead.
    return [LTAppDelegate standardRootViewController];
}

// Rebuilds the UI so every screen picks up the new theme at once.
//
// Recolouring in place would mean finding every view that cached a colour, and
// missing one shows up as a stray blue label. Rebuilding the root is heavier
// but it cannot be half-applied, and a theme change is a deliberate action where
// losing the current navigation stack is an acceptable cost.
//
// iPod mode is left alone: it has its own chrome and deliberately does not
// follow the theme.
- (void)themeDidChange:(NSNotification *)notification {
    if ([LTiPodViewController isEnabled]) return;
    UIViewController *root = [LTAppDelegate rootViewControllerForTheme];
    self.window.rootViewController = root;
    // The root view fills the window, so it - not the window - is what shows
    // behind the status bar. Without this the bar sits on a black band.
    root.view.backgroundColor = [LTTheme background];
    
    // Update status bar for new theme
    {
        UIView *statusBar = [[[UIApplication sharedApplication] valueForKey:@"statusBarWindow"] valueForKey:@"statusBar"];
        if ([statusBar respondsToSelector:@selector(setBackgroundColor:)]) {
            statusBar.backgroundColor = [LTTheme statusBarBackgroundColor];
        }
        [[UIApplication sharedApplication] setStatusBarStyle:[LTTheme statusBarStyle]];
    }
    
    [self.window makeKeyAndVisible];
    [LTAppDelegate applyDisplayModeAnimated:NO];
}

// The standard tab-bar root, wrapped in the iPad split container when running
// on iPad. Kept in sync with LTiPodViewController.makeStandardRoot.
+ (UIViewController *)standardRootViewController {
    LTTabBarController *tabBar = [LTAppDelegate makeTabBarController];
    if ([LTSplitContainerViewController isSupported]) {
        return [[LTSplitContainerViewController alloc] initWithTabController:tabBar];
    }
    return tabBar;
}

// Builds a navigation controller for one of the tabs.
//
// The modern theme needs its own navigation bar, and the only way to give a
// navigation controller a different bar class is to say so when it is created -
// swapping the bar afterwards is too late, because the controller has already
// laid out around the one it made. initWithNavigationBarClass: is iOS 5, so
// this needs no availability guard.
// Logs what is actually in the window, so a blank screen can be diagnosed
// rather than guessed at. A nil child or a zero-sized view looks identical to
// the user and very different in a log.
- (void)logRootHierarchy {
    UIViewController *root = self.window.rootViewController;
    LTLog(@"ROOT %@ view=%@ bounds=%@",
          NSStringFromClass([root class]),
          root.view ? NSStringFromCGRect(root.view.frame) : @"nil",
          root.view ? NSStringFromCGRect(root.view.bounds) : @"nil");
    if (![root isKindOfClass:[UITabBarController class]]) return;
    UITabBarController *tabs = (UITabBarController *)root;
    LTLog(@"ROOT tabs=%d selected=%d barItems=%d barFrame=%@",
          (int)tabs.viewControllers.count, (int)tabs.selectedIndex,
          (int)tabs.tabBar.items.count, NSStringFromCGRect(tabs.tabBar.frame));
    // What is actually in the window, and what colour is behind the status bar.
    for (UIView *sub in self.window.subviews) {
        LTLog(@"ROOT  window subview=%@ frame=%@ bg=%@",
              NSStringFromClass([sub class]), NSStringFromCGRect(sub.frame),
              sub.backgroundColor ? [sub.backgroundColor description] : @"nil");
    }
    LTLog(@"ROOT window bg=%@ rootView bg=%@ statusBar=%@",
          [self.window.backgroundColor description],
          [root.view.backgroundColor description],
          [[UIApplication sharedApplication] statusBarFrame]);
    for (UIViewController *child in tabs.viewControllers) {
        LTLog(@"ROOT  child=%@ view=%@", NSStringFromClass([child class]),
              child.view ? NSStringFromCGRect(child.view.frame) : @"nil");
        if (![child isKindOfClass:[UINavigationController class]]) continue;
        UINavigationController *nav = (UINavigationController *)child;
        UIViewController *top = nav.topViewController;
        LTLog(@"ROOT   bar=%@ top=%@ topView=%@",
              NSStringFromClass([nav.navigationBar class]),
              NSStringFromClass([top class]),
              top.view ? NSStringFromCGRect(top.view.frame) : @"nil");
    }
}

+ (UINavigationController *)navControllerForRoot:(UIViewController *)root {
    if (![LTTheme isModern]) {
        return [[UINavigationController alloc] initWithRootViewController:root];
    }
    UINavigationController *nav =
        [[UINavigationController alloc] initWithNavigationBarClass:[LTCardNavBar class]
                                                    toolbarClass:[UIToolbar class]];
    // If the class-based initialiser did not produce a controller, fall back
    // rather than handing the tab controller a nil child - which would leave the
    // tab bar with no items and the screen with no content.
    if (!nav) {
        LTLog(@"WEB nav fallback: class-based init returned nil");
        nav = [[UINavigationController alloc] initWithRootViewController:root];
    } else {
        // initWithNavigationBarClass:toolbarClass: gives the controller its bar
        // class but leaves it with NO root view controller - unlike
        // initWithRootViewController:. Without this the navigation controller is
        // empty, so the tab bar has items but every screen behind them is blank.
        [nav setViewControllers:@[root] animated:NO];
    }
    return nav;
}

+ (LTTabBarController *)makeTabBarController {
    NSMutableArray *controllers = [NSMutableArray array];

    LTHomeViewController *home = [[LTHomeViewController alloc] init];
    home.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Home" image:[LTGraphics homeIcon] tag:0];
    UINavigationController *homeNav = [LTAppDelegate navControllerForRoot:home];
    [controllers addObject:homeNav];

    LTSearchViewController *search = [[LTSearchViewController alloc] initWithType:@"songs"];
    search.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Search" image:[LTGraphics searchIcon] tag:0];
    UINavigationController *searchNav = [LTAppDelegate navControllerForRoot:search];
    [controllers addObject:searchNav];

    LTLibraryViewController *library = [[LTLibraryViewController alloc] init];
    library.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Library" image:[LTGraphics libraryIcon] tag:0];
    UINavigationController *libraryNav = [LTAppDelegate navControllerForRoot:library];
    [controllers addObject:libraryNav];

    LTSettingsViewController *settings = [[LTSettingsViewController alloc] init];
    settings.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Settings" image:[LTGraphics settingsIcon] tag:0];
    UINavigationController *settingsNav = [LTAppDelegate navControllerForRoot:settings];
    [controllers addObject:settingsNav];

    LTPlayerViewController *nowPlaying = [[LTPlayerViewController alloc] init];
    nowPlaying.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Now Playing"
                                                          image:[LTGraphics playIcon]
                                                            tag:0];
    UINavigationController *nowPlayingNav = [LTAppDelegate navControllerForRoot:nowPlaying];
    [controllers addObject:nowPlayingNav];

    LTTabBarController *tabBar = [[LTTabBarController alloc] init];
    tabBar.viewControllers = controllers;
    return tabBar;
}

+ (void)applyDisplayModeAnimated:(BOOL)animated {
    UIWindow *window = [(LTAppDelegate *)[[UIApplication sharedApplication] delegate] window];
    if (!window) return;
    UIView *root = window.rootViewController.view;
    if (!root) return;

    if (animated) {
        [UIView animateWithDuration:0.35f animations:^{
            [LTAppDelegate applyDisplayModeOnce:window root:root];
        }];
    } else {
        [LTAppDelegate applyDisplayModeOnce:window root:root];
    }
}

+ (void)applyDisplayModeOnce:(UIWindow *)window root:(UIView *)root {
    CGRect screen = window.bounds;
    // One-handed mode takes priority: it draws the classic 320x480 layout, but
    // pinned to a bottom corner instead of centered.
    BOOL oneHanded = [LTOneHandedMode isActive];
    BOOL forceNonWide = [LTDebugSettings forceNonWidescreen];
    BOOL forceWide = [LTDebugSettings forceWidescreen];

    CGFloat virtualW = screen.size.width;
    CGFloat virtualH = screen.size.height;
    if (oneHanded) {
        CGSize handSize = [LTOneHandedMode virtualSize];
        virtualW = handSize.width;
        virtualH = handSize.height;
    } else if (forceNonWide) {
        virtualW = 320.0f;
        virtualH = 480.0f;
    } else if (forceWide) {
        virtualW = 320.0f;
        virtualH = 568.0f;
    }

    BOOL forced = (virtualW != screen.size.width || virtualH != screen.size.height);

    root.transform = CGAffineTransformMake(1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f);
    if (forced) {
        if (oneHanded) {
            root.frame = [LTOneHandedMode frameInBounds:screen];
        } else {
            root.frame = CGRectMake(round((screen.size.width - virtualW) / 2.0f),
                                    round((screen.size.height - virtualH) / 2.0f),
                                    virtualW, virtualH);
        }
        CGFloat scale = MIN(screen.size.width / virtualW, screen.size.height / virtualH);
        if (scale < 1.0f) {
            root.transform = CGAffineTransformMakeScale(scale, scale);
        }
        window.backgroundColor = [UIColor blackColor];
        root.autoresizingMask = UIViewAutoresizingNone;
    } else {
        root.frame = window.bounds;
        // The window's colour shows in the status bar area, so it has to be the
        // theme's background rather than nothing, which is black.
        window.backgroundColor = [LTTheme background];
        root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
}

- (void)mainThreadHeartbeatTick:(NSTimer *)timer {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double gap = now - self.lastHeartbeat;
    self.lastHeartbeat = now;
    if (gap > 0.15) LTLog(@"TABPROF MAINBLOCK %.0fms", gap * 1000.0);
}

- (void)applicationWillResignActive:(UIApplication *)application {
    LTLog(@"APP willResignActive");
    // Stats writes are debounced; make sure nothing pending is lost when the app
    // leaves the foreground (backgrounded, or killed while backgrounded).
    [[LTPlaylistStore sharedStore] flushListeningStats];
    [[AVAudioSession sharedInstance] setActive:YES error:NULL];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    LTLog(@"APP didEnterBackground");
    [[LTPlaylistStore sharedStore] flushListeningStats];
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setActive:YES error:NULL];
}

- (void)applicationDidBecomeActive:(UIApplication *)application {
    LTLog(@"APP didBecomeActive");
    // Here rather than in didFinishLaunching: setAlternateIconName: is unreliable
    // before the app is frontmost. The defaults flag keeps it to one attempt.
    [LTAppIcon applyModernIconIfNeeded];
    [self becomeFirstResponder];
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (void)setupRemoteCommandCenter {
    if (![MPRemoteCommandCenter class]) return;
    MPRemoteCommandCenter *center = [MPRemoteCommandCenter sharedCommandCenter];
    self.remoteCommandsEnabled = YES;

    [center.playCommand addTarget:self action:@selector(remotePlayCommand:)];
    [center.pauseCommand addTarget:self action:@selector(remotePauseCommand:)];
    [center.togglePlayPauseCommand addTarget:self action:@selector(remoteTogglePlayPauseCommand:)];
    [center.nextTrackCommand addTarget:self action:@selector(remoteNextCommand:)];
    [center.previousTrackCommand addTarget:self action:@selector(remotePreviousCommand:)];

    // The lock screen shows back / play-pause / forward plus the scrubber. The
    // 15-second skip commands ship enabled by default, and on iOS 7.1-9.0 they
    // take the places of the track skip buttons, so they are turned off
    // explicitly rather than merely left unregistered.
    center.skipForwardCommand.enabled = NO;
    center.skipBackwardCommand.enabled = NO;
    if ([center respondsToSelector:@selector(changePlaybackPositionCommand)]) {
        [center.changePlaybackPositionCommand addTarget:self action:@selector(remoteChangePlaybackPositionCommand:)];
    }
}

- (MPRemoteCommandHandlerStatus)remotePlayCommand:(MPRemoteCommandEvent *)event {
    [[LTPlayerController sharedController] playMovie];
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)remotePauseCommand:(MPRemoteCommandEvent *)event {
    [[LTPlayerController sharedController] pausePlayback];
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)remoteTogglePlayPauseCommand:(MPRemoteCommandEvent *)event {
    [[LTPlayerController sharedController] togglePlayPause];
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)remoteNextCommand:(MPRemoteCommandEvent *)event {
    [[LTPlayerController sharedController] nextTrack];
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)remotePreviousCommand:(MPRemoteCommandEvent *)event {
    [[LTPlayerController sharedController] previousTrack];
    return MPRemoteCommandHandlerStatusSuccess;
}



- (MPRemoteCommandHandlerStatus)remoteChangePlaybackPositionCommand:(MPChangePlaybackPositionCommandEvent *)event {
    [[LTPlayerController sharedController] seekToTime:event.positionTime];
    return MPRemoteCommandHandlerStatusSuccess;
}

- (void)remoteControlReceivedWithEvent:(UIEvent *)event {
    if (self.remoteCommandsEnabled) return;
    LTPlayerController *controller = [LTPlayerController sharedController];
    switch (event.subtype) {
        case UIEventSubtypeRemoteControlPlay:
        case UIEventSubtypeRemoteControlStop:
            [controller playMovie];
            break;
        case UIEventSubtypeRemoteControlPause:
            [controller pausePlayback];
            break;
        case UIEventSubtypeRemoteControlTogglePlayPause:
            [controller togglePlayPause];
            break;
        case UIEventSubtypeRemoteControlNextTrack:
            [controller nextTrack];
            break;
        case UIEventSubtypeRemoteControlPreviousTrack:
            [controller previousTrack];
            break;
        case UIEventSubtypeRemoteControlBeginSeekingForward:
        case UIEventSubtypeRemoteControlEndSeekingForward:
        case UIEventSubtypeRemoteControlBeginSeekingBackward:
        case UIEventSubtypeRemoteControlEndSeekingBackward:
            break;
        default:
            break;
    }
}
#pragma mark - Home screen quick actions

// Quick actions are a home screen feature of iOS 9+, so nothing here may touch
// UIApplicationShortcutItem unguarded. setApplicationShortcutItems: is also the
// only supported way to install them dynamically; declaring them in the plist
// would freeze the list at build time.
+ (void)installQuickActions {
    // shortcutItems arrived in iOS 9; the property is the only way in.
    if (![UIApplication instancesRespondToSelector:@selector(setShortcutItems:)]) {
        LTLog(@"QA unavailable on this OS");
        return;
    }

    // Only icon types that existed in iOS 9.0 are used, so an iOS 9.0 device
    // does not get a blank icon for the ones added in 9.1.
    NSMutableArray *items = [NSMutableArray array];
    NSArray *specs = @[@[@"search",     @"Search",      @(UIApplicationShortcutIconTypeSearch)],
                       @[@"library",  @"Library",   @(UIApplicationShortcutIconTypeCompose)],
                       @[@"nowplaying", @"Now Playing", @(UIApplicationShortcutIconTypePlay)],
                       // Shuffle arrived as an icon type in iOS 9.1; 9.0 devices
                       // would draw it blank, which no 3D Touch iPhone shipped with.
                       @[@"shuffleall", @"Shuffle All",  @(UIApplicationShortcutIconTypeShuffle)]];
    for (NSArray *spec in specs) {
        UIApplicationShortcutIcon *icon =
            [UIApplicationShortcutIcon iconWithType:(UIApplicationShortcutIconType)[[spec objectAtIndex:2] integerValue]];
        if (!icon) continue;
        UIApplicationShortcutItem *item =
            [[UIApplicationShortcutItem alloc] initWithType:[spec objectAtIndex:0]
                                             localizedTitle:[spec objectAtIndex:1]
                                          localizedSubtitle:nil
                                                      icon:icon
                                                  userInfo:nil];
        if (item) [items addObject:item];
    }
    [UIApplication sharedApplication].shortcutItems = items;
    LTLog(@"QA installed %lu item(s)", (unsigned long)items.count);
}

// UIKit only sends this on iOS 9+, so the unguarded method body is fine.
- (void)application:(UIApplication *)application
    performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem
                 completionHandler:(void (^)(BOOL success))completionHandler {
    NSString *type = shortcutItem.type;
    [LTAppDelegate handleQuickActionType:type];
    if (completionHandler) completionHandler(YES);
}

+ (void)handleQuickActionType:(NSString *)type {
    LTTabBarController *tabs = [LTAppDelegate activeTabBarController];

    // Starts playing, so it works even in iPod mode where there are no tabs.
    if ([type isEqualToString:@"shuffleall"]) {
        NSArray *songs = [[LTPlaylistStore sharedStore] libraryTracks];
        if (!songs.count) return;
        LTPlayerController *player = [LTPlayerController sharedController];
        player.repeatMode = LTRepeatModeAll;
        player.queueSourceName = @"Library";
        [player playQueue:songs shuffle:YES];
        if (tabs) [tabs showNowPlaying];
        return;
    }

    if (!tabs) return;

    if ([type isEqualToString:@"search"]) {
        [tabs setSelectedIndex:1];
        UIViewController *root = [LTAppDelegate rootOfTab:1 inTabs:tabs];
        if ([root isKindOfClass:[LTSearchViewController class]]) {
            [(LTSearchViewController *)root focusSearchField];
        }
    } else if ([type isEqualToString:@"library"]) {
        [tabs setSelectedIndex:2];
        UIViewController *root = [LTAppDelegate rootOfTab:2 inTabs:tabs];
        if ([root isKindOfClass:[LTLibraryViewController class]]) {
            [(LTLibraryViewController *)root showSongsSegment];
        }
    } else if ([type isEqualToString:@"nowplaying"]) {
        [tabs showNowPlaying];
    }
}

// The root controller of the navigation stack sitting at the given tab index.
+ (UIViewController *)rootOfTab:(NSInteger)index inTabs:(LTTabBarController *)tabs {
    if (index < 0 || index >= (NSInteger)tabs.viewControllers.count) return nil;
    UIViewController *controller = [tabs.viewControllers objectAtIndex:(NSUInteger)index];
    if (![controller isKindOfClass:[UINavigationController class]]) return nil;
    return [(UINavigationController *)controller viewControllers].firstObject;
}

// The root is the tab bar controller normally, the split container on iPad, and
// the iPod controller when that mode is on.
+ (LTTabBarController *)activeTabBarController {
    UIViewController *root = ((LTAppDelegate *)[[UIApplication sharedApplication] delegate]).window.rootViewController;
    if ([root isKindOfClass:[LTSplitContainerViewController class]]) {
        return [(LTSplitContainerViewController *)root tabController];
    }
    if ([root isKindOfClass:[LTTabBarController class]]) {
        return (LTTabBarController *)root;
    }
    return nil;
}



- (BOOL)application:(UIApplication *)application openURL:(NSURL *)url sourceApplication:(NSString *)sourceApplication annotation:(id)annotation {
    if (![[url scheme] isEqualToString:@"legacymusic"]) return NO;
    // lastfm?token=...
    NSString *token = nil;
    NSString *q = [url query];
    for (NSString *pair in [q componentsSeparatedByString:@"&"]) {
        NSArray *kv = [pair componentsSeparatedByString:@"="];
        if (kv.count == 2 && [[kv objectAtIndex:0] isEqualToString:@"token"]) {
            token = [kv objectAtIndex:1];
            break;
        }
    }
    if (token.length) {
        [[LTLastFmScrobbler sharedScrobbler] fetchSessionForToken:token completion:^(BOOL ok, NSError *err) {
            if (!ok) {
                UIAlertView *a = [[UIAlertView alloc] initWithTitle:@"Last.fm"
                                                            message:err.localizedDescription ?: @"Failed"
                                                           delegate:nil
                                                  cancelButtonTitle:@"OK"
                                                  otherButtonTitles:nil];
                [a show];
            } else {
                UIAlertView *a = [[UIAlertView alloc] initWithTitle:@"Last.fm"
                                                            message:@"Connected!"
                                                           delegate:nil
                                                  cancelButtonTitle:@"OK"
                                                  otherButtonTitles:nil];
                [a show];
            }
        }];
        return YES;
    }
    return NO;
}
@end
