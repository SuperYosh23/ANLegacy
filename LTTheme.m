#import "LTTheme.h"
#import <objc/runtime.h>

// -barTintColor is declared by the SDK on the bar classes that have it
// (UIToolbar, UINavigationBar), but not on UIView, so a helper that takes a
// UIView cannot call it without a declaration of its own.
@interface UIView (LTBarTintCompat)
- (void)setBarTintColor:(UIColor *)color;
@end

@implementation LTTheme

// UIUserInterfaceStyleDark. The enum is not in the SDKs this app compiles with,
// so the value is spelled out and -userInterfaceStyle is called reflectively.
static const NSInteger LTUserInterfaceStyleDark = 2;

NSString *const LTThemeDidChangeNotification = @"LTThemeDidChangeNotification";

static const NSString *kLTThemeKey = @"LTThemeStyle";

static BOOL LTIsDarkCached = NO;
static BOOL LTIsDarkCacheValid = NO;

+ (LTThemeStyle)currentTheme {
    NSInteger raw = [[NSUserDefaults standardUserDefaults] integerForKey:(NSString *)kLTThemeKey];
    if (raw < 0 || raw > LTThemeStyleModernDark) return LTThemeStyleNative;
    // A modern theme that was chosen on a newer device must not be carried
    // onto one that cannot run it: the stored choice is kept, but the app
    // falls back to the native theme here.
    if (raw != LTThemeStyleNative && ![self supportsModernThemes]) return LTThemeStyleNative;
    return (LTThemeStyle)raw;
}

+ (void)setCurrentTheme:(LTThemeStyle)theme {
    if (theme < 0 || theme > LTThemeStyleModernDark) theme = LTThemeStyleNative;
    // Belt and braces: the theme row is hidden where the modern themes cannot
    // run, but nothing should be able to select one here either.
    if (theme != LTThemeStyleNative && ![self supportsModernThemes]) theme = LTThemeStyleNative;
    if (theme == [self currentTheme]) return;
    [[NSUserDefaults standardUserDefaults] setInteger:theme forKey:(NSString *)kLTThemeKey];
    [self refreshAppearance];
    [[NSNotificationCenter defaultCenter] postNotificationName:LTThemeDidChangeNotification object:nil];
}

+ (BOOL)supportsModernThemes {
    // The modern themes need iOS 7.
    //
    // They are drawn with UIKit rather than served as a web page, so the old
    // limits - a WKWebView, which needs iOS 9, and a screen big enough for
    // the desktop layout - no longer apply. What does apply is iOS 7 itself:
    // the modern theme reaches for properties and classes that arrived with
    // it, and on iOS 6 those are unrecognised selectors, which is a crash
    // rather than a missing feature.
    //
    // The version is read from the device rather than the SDK, since this app
    // runs on far older systems than it compiles against.
    NSInteger major = [[[UIDevice currentDevice] systemVersion] integerValue];
    return major >= 7;
}

+ (NSString *)nameForTheme:(LTThemeStyle)theme {
    switch (theme) {
        case LTThemeStyleModernLight: return @"Modern Light";
        case LTThemeStyleModernDark: return @"Modern Dark";
        case LTThemeStyleNative:
        default: return @"Native";
    }
}

+ (BOOL)isModern {
    return [self currentTheme] != LTThemeStyleNative;
}

+ (BOOL)isDark {
    @synchronized (self) {
        if (LTIsDarkCacheValid) return LTIsDarkCached;
        LTIsDarkCached = [self resolveIsDark];
        LTIsDarkCacheValid = YES;
        return LTIsDarkCached;
    }
}

+ (void)refreshAppearance {
    @synchronized (self) { LTIsDarkCacheValid = NO; }
}

+ (BOOL)resolveIsDark {
    LTThemeStyle theme = [self currentTheme];
    if (theme == LTThemeStyleModernLight) return NO;
    if (theme == LTThemeStyleModernDark) return YES;
    // Native: follow the OS.
    UITraitCollection *traits = nil;
    UIWindow *window = [[UIApplication sharedApplication] keyWindow];
    if (!window) {
        NSArray *windows = [[UIApplication sharedApplication] windows];
        if (windows.count) window = [windows objectAtIndex:0];
    }
    if ([window respondsToSelector:@selector(traitCollection)]) {
        traits = window.traitCollection;
    }
    if (!traits && [window.rootViewController respondsToSelector:@selector(traitCollection)]) {
        traits = window.rootViewController.traitCollection;
    }
    if (!traits) return NO;

    SEL selector = NSSelectorFromString(@"userInterfaceStyle");
    if (![traits respondsToSelector:selector]) return NO;
    typedef NSInteger (*LTUserInterfaceStyleFunction)(id, SEL);
    LTUserInterfaceStyleFunction function = (LTUserInterfaceStyleFunction)[traits methodForSelector:selector];
    if (!function) return NO;
    return function(traits, selector) == LTUserInterfaceStyleDark;
}

+ (CGFloat)cornerRadius {
    return [self isModern] ? 12.0f : 6.0f;
}

+ (CGFloat)largeCornerRadius {
    return [self isModern] ? 16.0f : 8.0f;
}

// MARK: - Colors

// The modern pair uses the desktop app's Material 3 tokens verbatim, so the
// two look the same rather than merely similar. The values are the ones from
// the desktop app's @theme block: surface-dim, surface-container,
// surface-container-high, surface-container-highest, on-surface,
// on-surface-variant, outline-variant and primary.
static UIColor *LTRGB(int hex) {
    return [UIColor colorWithRed:((hex >> 16) & 0xFF) / 255.0f
                           green:((hex >> 8) & 0xFF) / 255.0f
                            blue:(hex & 0xFF) / 255.0f
                           alpha:1.0f];
}

+ (UIStatusBarStyle)statusBarStyle {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernDark) {
        return UIStatusBarStyleLightContent;
    }
    return UIStatusBarStyleDefault;
}

+ (UIColor *)statusBarBackgroundColor {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernDark) {
        return [UIColor blackColor];
    }
    return [UIColor whiteColor];
}

+ (UIColor *)background {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0xFFFBFE);
    if (t == LTThemeStyleModernDark) return LTRGB(0x1C1B1F);
    return [self isDark] ? [UIColor blackColor] : [UIColor whiteColor];
}

+ (UIColor *)groupedBackground {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0xFEF7FF);   // surface-dim
    if (t == LTThemeStyleModernDark) return LTRGB(0x141218);    // surface-dim
    return [self isDark] ? [UIColor blackColor] : [UIColor colorWithWhite:0.937f alpha:1.0f];
}

+ (UIColor *)cellBackground {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0xF0E9F1);   // surface-container
    if (t == LTThemeStyleModernDark) return LTRGB(0x211F26);    // surface-container
    return [self isDark] ? [UIColor colorWithWhite:0.11f alpha:1.0f] : [UIColor whiteColor];
}

+ (UIColor *)fill {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0xE6E0E9);   // surface-container-high
    if (t == LTThemeStyleModernDark) return LTRGB(0x2B2930);    // surface-container-high
    return [self isDark] ? [UIColor colorWithWhite:0.17f alpha:1.0f] : [UIColor colorWithWhite:0.95f alpha:1.0f];
}

+ (UIColor *)placeholder {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0xDCD6DE);   // surface-container-highest
    if (t == LTThemeStyleModernDark) return LTRGB(0x36343B);    // surface-container-highest
    return [self isDark] ? [UIColor colorWithWhite:0.18f alpha:1.0f] : [UIColor colorWithWhite:0.92f alpha:1.0f];
}

+ (UIColor *)text {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0x1D1B20);   // on-surface
    if (t == LTThemeStyleModernDark) return LTRGB(0xE6E0E9);    // on-surface
    return [self isDark] ? [UIColor whiteColor] : [UIColor blackColor];
}

+ (UIColor *)secondaryText {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0x49454F);   // on-surface-variant
    if (t == LTThemeStyleModernDark) return LTRGB(0xCAC4D0);    // on-surface-variant
    return [self isDark] ? [UIColor colorWithWhite:0.92f alpha:0.6f] : [UIColor colorWithWhite:0.24f alpha:0.6f];
}

+ (UIColor *)separator {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0xCAC4D0);   // outline-variant
    if (t == LTThemeStyleModernDark) return LTRGB(0x49454F);    // outline-variant
    return [self isDark] ? [UIColor colorWithWhite:0.33f alpha:0.6f] : [UIColor colorWithWhite:0.24f alpha:0.29f];
}

+ (void)setTintColor:(UIColor *)color onView:(UIView *)view {
    if (!view || !color) return;
    if (![view respondsToSelector:@selector(setTintColor:)]) return;
    [view setTintColor:color];
}

+ (void)setBarTintColor:(UIColor *)color onBar:(UIView *)bar {
    if (!bar || !color) return;
    if (![bar respondsToSelector:@selector(setBarTintColor:)]) return;
    [bar setBarTintColor:color];
}

+ (UIColor *)shade:(UIColor *)color by:(CGFloat)factor {
    CGFloat r = 0.0f, g = 0.0f, b = 0.0f, a = 1.0f;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) return color;
    if (factor >= 1.0f) {
        CGFloat t = factor - 1.0f;
        r += (1.0f - r) * t;
        g += (1.0f - g) * t;
        b += (1.0f - b) * t;
    } else {
        r *= factor;
        g *= factor;
        b *= factor;
    }
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}

+ (BOOL)usesSkeuomorphicSurfaces {
    // The modern themes are deliberately modern, so they never take this on.
    if ([self isModern]) return NO;
    NSInteger major = [[[UIDevice currentDevice] systemVersion] integerValue];
    return major < 7;
}

+ (UIColor *)accent {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return LTRGB(0xB8475E);   // primary
    if (t == LTThemeStyleModernDark) return LTRGB(0xFF8A9B);    // primary
    return [UIColor colorWithRed:0.1f green:0.4f blue:0.85f alpha:1.0f];
}

@end