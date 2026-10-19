#import <UIKit/UIKit.h>

// Self-drawn replacements for the UIKit controls that cannot be made to look
// right in the modern themes.
//
// The native UISwitch, UISegmentedControl and disclosure indicator are drawn by
// UIKit for the platform's own look, in the platform's own colours. On iOS 6
// through 11 there is no way to recolour them to Material 3, and a blue system
// switch sitting in a card-based list looks like a different app grafted onto
// this one.
//
// So these subclass the control they replace and draw it themselves. Being a
// subclass rather than a replacement means every existing call site keeps
// working untouched: .on, addTarget:action:forControlEvents: and
// UIControlEventValueChanged all behave exactly as before, and the only
// difference is what it looks like.
//
// The plain UIKit controls are still used in the Native theme, where they are
// exactly what they should be.

// A Material 3 switch: a track, a thumb, and a check mark in the thumb when it
// is on.
@interface LTCardSwitch : UISwitch
@end

// A Material 3 segmented control: a rounded track with a pill behind the
// selected item.
@interface LTCardSegmented : UISegmentedControl
@end

// A chevron, drawn rather than the platform's disclosure triangle.
@interface LTCardChevron : UIView

@property (nonatomic, strong) UIColor *color;

@end
