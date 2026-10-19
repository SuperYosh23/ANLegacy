#import "LTTheme.h"
#import <objc/runtime.h>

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
    return (LTThemeStyle)raw;
}

+ (void)setCurrentTheme:(LTThemeStyle)theme {
    if (theme < 0 || theme > LTThemeStyleModernDark) theme = LTThemeStyleNative;
    if (theme == [self currentTheme]) return;
    [[NSUserDefaults standardUserDefaults] setInteger:theme forKey:(NSString *)kLTThemeKey];
    [self refreshAppearance];
    [[NSNotificationCenter defaultCenter] postNotificationName:LTThemeDidChangeNotification object:nil];
}

+ (BOOL)supportsModernThemes {
    // iOS 9 is the first with a WKWebView worth using. The version is read
    // from the device rather than the SDK, since this app runs on far older
    // systems than it compiles against.
    NSInteger major = [[[UIDevice currentDevice] systemVersion] integerValue];
    if (major < 9) return NO;

    // An iPhone 5 or later: 568pt of height is the 4" screen, and anything
    // shorter is too cramped for the desktop layout.
    CGRect screen = [[UIScreen mainScreen] bounds];
    if (screen.size.height < 568.0f && screen.size.width < 568.0f) return NO;

    return YES;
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
    return [self isModern] ? 20.0f : 8.0f;
}

// MARK: - Colors

+ (UIColor *)background {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return [UIColor colorWithRed:0.95f green:0.95f blue:0.97f alpha:1.0f];
    if (t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.11f green:0.11f blue:0.12f alpha:1.0f];
    return [self isDark] ? [UIColor blackColor] : [UIColor whiteColor];
}

+ (UIColor *)groupedBackground {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return [UIColor colorWithRed:0.94f green:0.94f blue:0.96f alpha:1.0f];
    if (t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.08f green:0.08f blue:0.09f alpha:1.0f];
    return [self isDark] ? [UIColor blackColor] : [UIColor colorWithWhite:0.937f alpha:1.0f];
}

+ (UIColor *)cellBackground {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return [UIColor whiteColor];
    if (t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.18f green:0.18f blue:0.19f alpha:1.0f];
    return [self isDark] ? [UIColor colorWithWhite:0.11f alpha:1.0f] : [UIColor whiteColor];
}

+ (UIColor *)fill {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return [UIColor colorWithRed:0.92f green:0.92f blue:0.94f alpha:1.0f];
    if (t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.22f green:0.22f blue:0.24f alpha:1.0f];
    return [self isDark] ? [UIColor colorWithWhite:0.17f alpha:1.0f] : [UIColor colorWithWhite:0.95f alpha:1.0f];
}

+ (UIColor *)placeholder {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return [UIColor colorWithRed:0.90f green:0.90f blue:0.92f alpha:1.0f];
    if (t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.20f green:0.20f blue:0.22f alpha:1.0f];
    return [self isDark] ? [UIColor colorWithWhite:0.18f alpha:1.0f] : [UIColor colorWithWhite:0.92f alpha:1.0f];
}

+ (UIColor *)text {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return [UIColor colorWithRed:0.10f green:0.10f blue:0.12f alpha:1.0f];
    if (t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.96f green:0.96f blue:0.98f alpha:1.0f];
    return [self isDark] ? [UIColor whiteColor] : [UIColor blackColor];
}

+ (UIColor *)secondaryText {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return [UIColor colorWithRed:0.45f green:0.45f blue:0.50f alpha:1.0f];
    if (t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.62f green:0.62f blue:0.67f alpha:1.0f];
    return [self isDark] ? [UIColor colorWithWhite:0.92f alpha:0.6f] : [UIColor colorWithWhite:0.24f alpha:0.6f];
}

+ (UIColor *)separator {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight) return [UIColor colorWithRed:0.80f green:0.80f blue:0.84f alpha:0.6f];
    if (t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.30f green:0.30f blue:0.33f alpha:0.6f];
    return [self isDark] ? [UIColor colorWithWhite:0.33f alpha:0.6f] : [UIColor colorWithWhite:0.24f alpha:0.29f];
}

+ (UIColor *)accent {
    LTThemeStyle t = [self currentTheme];
    if (t == LTThemeStyleModernLight || t == LTThemeStyleModernDark) return [UIColor colorWithRed:0.35f green:0.60f blue:0.95f alpha:1.0f];
    return [UIColor colorWithRed:0.1f green:0.4f blue:0.85f alpha:1.0f];
}

@end