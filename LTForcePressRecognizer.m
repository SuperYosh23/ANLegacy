#import "LTForcePressRecognizer.h"
#import "LTLog.h"
#import <objc/message.h>

// UIKit declares these for subclasses to override in
// UIGestureRecognizerSubclass.h, which is not a public header and is not pulled
// in by UIKit.h. Declared here so the overrides compile; every one of them
// exists at runtime.
@interface UIGestureRecognizer (LTForcePressSubclassing)
- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event;
- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event;
- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event;
- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event;
- (void)reset;
@end

@implementation LTForcePressRecognizer {
    BOOL _fired;
    BOOL _sawTouch;
    BOOL _loggedNoForce;
    CGFloat _lastLoggedForce;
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

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    _fired = NO;
    _sawTouch = NO;
    LTLog(@"FORCE began count=%d enabled=%d", (int)touches.count, self.enabled);
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    _sawTouch = YES;

    UITouch *touch = [touches anyObject];
    if (![touch respondsToSelector:@selector(force)]) {
        // Logged once per press: on iOS 6-8 there is no force and nothing will
        // ever fire, which is the correct outcome but worth seeing in a log.
        if (!_loggedNoForce) {
            _loggedNoForce = YES;
            LTLog(@"FORCE no -force on this OS");
        }
        return;
    }
    if (!self.onDeepPress) return;

    CGFloat (*getForce)(id, SEL) = (CGFloat (*)(id, SEL))objc_msgSend;
    CGFloat force = getForce(touch, @selector(force));
    if (_fired) return;
    if (force < self.threshold) {
        // Trace the ramp, not every event: this fires on every mouse-move-ish
        // touch event and would flood the log.
        if (force - _lastLoggedForce > 0.15f) {
            _lastLoggedForce = force;
            LTLog(@"FORCE move force=%.2f", force);
        }
        return;
    }

    CGPoint (*getLocation)(id, SEL, id) = (CGPoint (*)(id, SEL, id))objc_msgSend;
    CGPoint location = getLocation(touch, @selector(locationInView:), self.view);

    _fired = YES;
    LTLog(@"FORCE deep press %.2f at %.0f,%.0f", force, location.x, location.y);
    self.onDeepPress(location);
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    _fired = NO;
    _lastLoggedForce = 0.0f;
    LTLog(@"FORCE ended sawTouch=%d", _sawTouch ? 1 : 0);
    [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    _fired = NO;
    _lastLoggedForce = 0.0f;
    [super touchesCancelled:touches withEvent:event];
}

- (void)reset {
    _fired = NO;
    [super reset];
}

@end