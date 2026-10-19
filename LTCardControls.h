#import <UIKit/UIKit.h>

// Anything that behaves like a switch.
//
// The settings screen has a switch that is the platform's own in the native
// theme and one of ours in the modern themes. Both have to answer to the same
// code, so both are described by this.
@protocol LTToggleControl <NSObject>

@property (nonatomic, assign, getter=isOn) BOOL on;

@end

// The platform's switch already has an `on` property; this is just so the
// settings screen can hold either kind in one property.
@interface UISwitch (LTToggleControl) <LTToggleControl>
@end

// A Material 3 switch: a track, a thumb, and a check mark in the thumb when it
// is on.
//
// Deliberately NOT a subclass of UISwitch. Making the platform's switch draw
// itself means fighting its private internals, and it does not go well: hiding
// those views took the touch handling with them, so the switch stopped
// responding, and what was left behind was a solid black square. This is a
// plain control that draws the whole thing and handles its own touches, so
// there is nothing of the platform's left to fight.
@interface LTCardSwitch : UIControl <LTToggleControl>
@end

// A Material 3 segmented control: a rounded track with a pill behind the
// selected item.
//
// Also a plain control, for the same reason.
@interface LTCardSegmented : UIControl

// Built from a list of titles, the way the platform's segmented control is, so
// the screens that create one do not have to care which kind they get.
- (instancetype)initWithItems:(NSArray *)items;

@property (nonatomic, copy) NSArray *items;
@property (nonatomic, assign) NSInteger selectedIndex;

// The screens set the title attributes on the platform's control, so ours has to
// accept them. Only the font is used; the colour comes from the theme.
- (void)setTitleTextAttributes:(NSDictionary *)attributes forState:(UIControlState)state;

@end
