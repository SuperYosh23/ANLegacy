#import "LTForcePressRecognizer.h"
#import "LTLog.h"
#import <objc/message.h>

// UIKit declares these for subclasses to override in
// UIGestureRecognizerSubclass.h, which is not a public header and is not pulled
// in by UIKit.h. Declared here so the overrides compile; every one of them
// exists at runtime.
@interface UIGestureRecognizer (LTForcePressSubclassing)
- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event;
- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event;
- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event;
- (void)reset;
@end

@implementation LTForcePressRecognizer {
    BOOL _fired;
}

+ (instancetype)recognizerWithView:(UIView *)view block:(LTForcePressBlock)block {
    LTForcePressRecognizer *r = [[self alloc] initWithTarget:nil action:NULL];
    r.threshold = 0.9f;
    r.onDeepPress = block;
    // Begin almost at once so touchesMoved: starts arriving early, then keep
    // tracking for as long as the finger stays down. Unbounded movement is the
    // point: the user may drift while pressing harder.
    r.minimumPressDuration = 0.02;
    r.allowableMovement = CGFLOAT_MAX;
    // Must not interfere with the table view's own scrolling or selection, and
    // must not delay touches for the preview interaction.
    r.cancelsTouchesInView = NO;
    r.delaysTouchesBegan = NO;
    r.delaysTouchesEnded = NO;
    [view addGestureRecognizer:r];
    return r;
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    if (_fired) return;
    if (!self.onDeepPress) return;

    UITouch *touch = [touches anyObject];
    // -force is iOS 9+. Read it through objc_msgSend rather than dot syntax so
    // the iOS 9-only property is not referenced directly against an iOS 6
    // deployment target.
    if (![touch respondsToSelector:@selector(force)]) return;

    CGFloat (*getForce)(id, SEL) = (CGFloat (*)(id, SEL))objc_msgSend;
    CGFloat force = getForce(touch, @selector(force));
    if (force < self.threshold) return;

    CGPoint (*getLocation)(id, SEL, id) = (CGPoint (*)(id, SEL, id))objc_msgSend;
    CGPoint location = getLocation(touch, @selector(locationInView:), self.view);

    _fired = YES;
    LTLog(@"FORCE deep press %.2f at %.0f,%.0f", force, location.x, location.y);
    self.onDeepPress(location);
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    _fired = NO;
    [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    _fired = NO;
    [super touchesCancelled:touches withEvent:event];
}

- (void)reset {
    _fired = NO;
    [super reset];
}

@end