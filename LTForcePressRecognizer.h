#import <UIKit/UIKit.h>

// Called once per press when it goes deeper than a threshold, with the location
// in the recognizer's view.
typedef void (^LTForcePressBlock)(CGPoint location);

// Watches UITouch.force for a press that hardens past a threshold.
//
// WHY THIS EXISTS: the deep-press behaviour was first hung off UIKit's
// -previewingContext:updatePreviewCommit:transitionProgress:, which is the
// obvious place to read a touch that is still down. UIKit simply never sends
// that message for a plain peek - it is for previewing a context menu - so the
// handler was never called and the gesture did nothing. A gesture recognizer is
// the only thing that reliably sees touches throughout a press on any iOS 9
// device.
//
// It is a UILongPressGestureRecognizer with a near-zero minimum duration, so it
// begins almost immediately and then keeps receiving touchesMoved: for as long
// as the finger is down. It never cancels touches in view, so the table view
// still scrolls and the peek still works exactly as before.
//
// -force is iOS 9 and later. On anything older this never fires and the gesture
// is inert, which is the right outcome: those devices have no force sensor.
@interface LTForcePressRecognizer : UILongPressGestureRecognizer

// Force at or above which the press counts as deliberate. Default 0.9.
@property (nonatomic, assign) CGFloat threshold;

@property (nonatomic, copy) LTForcePressBlock onDeepPress;

+ (instancetype)recognizerWithView:(UIView *)view block:(LTForcePressBlock)block;

@end