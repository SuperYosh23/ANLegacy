#import <UIKit/UIKit.h>

// Central place for the few colors the app needs to change between light and
// dark appearance. The app ships against old SDKs (iOS 9.3 / 11.2), so it cannot
// use the iOS 13 dynamic system colors: dark mode is detected at runtime and the
// matching plain color is returned. On iOS 12 and older -isDark is always NO.
// Three looks. Native is what the app has always shipped: the standard UIKit
// palette, only going dark when the OS says so. The modern pair is a rounded,
// card-based look; Modern Dark is the same chrome on a dark canvas.
typedef NS_ENUM(NSInteger, LTThemeStyle) {
    LTThemeStyleNative = 0,
    LTThemeStyleModernLight = 1,
    LTThemeStyleModernDark = 2,
};

// Posted after the theme changes, so the UI can rebuild itself. The app
// rebuilds its root rather than trying to recolour every live view, which
// would miss anything that cached a colour.
extern NSString *const LTThemeDidChangeNotification;

@interface LTTheme : NSObject

// Whether this device can run the modern themes.
//
// They are served by a web view, which needs iOS 9 (the first with a usable
// WKWebView) and a screen big enough for the desktop layout - an iPhone 5 or
// later. Older devices stay on the native app, which is the whole point of
// shipping it.
+ (BOOL)supportsModernThemes;

+ (LTThemeStyle)currentTheme;
+ (void)setCurrentTheme:(LTThemeStyle)theme;

// Name for the theme picker.
+ (NSString *)nameForTheme:(LTThemeStyle)theme;

// The dark/light decision, now driven by the selected theme rather than only
// by the OS. Native still follows the OS; the modern pair is fixed.
+ (BOOL)isDark;

// Modern themes use larger corner radii and a softer accent than native.
+ (BOOL)isModern;
+ (CGFloat)cornerRadius;       // standard corner radius for cards and buttons
+ (CGFloat)largeCornerRadius;  // for larger surfaces (artwork, sheets)

// Drops the cached appearance probe. Call from any trait-collection change
// callback; +isDark is otherwise cached because it was doing a window walk and
// runtime selector lookup on every single colour access.
+ (void)refreshAppearance;

+ (UIColor *)background;         // page / table background
+ (UIColor *)groupedBackground;  // behind grouped (settings-style) content
+ (UIColor *)cellBackground;     // raised surface inside grouped content
+ (UIColor *)fill;               // subtle fills (buttons, chips)
+ (UIColor *)placeholder;        // artwork placeholders
+ (UIColor *)text;               // primary text
+ (UIColor *)secondaryText;      // captions, detail text
+ (UIColor *)separator;
+ (UIColor *)accent;

// A colour scaled towards black (factor below 1) or towards white (above 1).
// Used for the gradient stops, where an alpha cannot do the job: the stops have
// to stay opaque or the card shows the background through them.
+ (UIColor *)shade:(UIColor *)color by:(CGFloat)factor;

@end
