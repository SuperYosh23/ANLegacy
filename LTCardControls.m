#import "LTCardControls.h"
#import "LTTheme.h"

// Hides the views UIKit uses to draw the control, so ours is the only thing
// visible. The internals are private, so this is done by shape rather than by
// name: they are the small square-ish subviews the control adds.
static void LTHideControlInternals(UIView *control) {
    for (UIView *subview in control.subviews) {
        // Leave anything that is not a plain view alone, and skip views that
        // are obviously the user's own content.
        if ([subview isKindOfClass:[UIView class]]) {
            subview.hidden = YES;
        }
    }
}

@implementation LTCardSwitch

- (void)layoutSubviews {
    [super layoutSubviews];
    LTHideControlInternals(self);
    [self setNeedsDisplay];
}

- (void)setOn:(BOOL)on {
    [super setOn:on];
    [self setNeedsDisplay];
}

- (void)setOn:(BOOL)on animated:(BOOL)animated {
    [super setOn:on animated:animated];
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGFloat w = CGRectGetWidth(rect);
    CGFloat h = CGRectGetHeight(rect);
    if (w <= 0.0f || h <= 0.0f) return;
    CGFloat radius = h / 2.0f;
    CGFloat inset = 2.0f;

    CGRect track = CGRectInset(rect, inset, inset);
    UIBezierPath *trackPath = [UIBezierPath bezierPathWithRoundedRect:track cornerRadius:radius];
    if (self.on) {
        [[LTTheme accent] setFill];
    } else {
        [[LTTheme fill] setFill];
    }
    [trackPath fill];

    // The thumb: a filled circle on the off side, and on the on side a filled
    // circle with a check mark in the accent colour, which is Material 3's
    // switch.
    CGFloat thumbDiameter = h - inset * 2.0f - 2.0f;
    CGFloat thumbX = self.on ? (w - inset - thumbDiameter) : inset;
    CGRect thumb = CGRectMake(thumbX, inset + 1.0f, thumbDiameter, thumbDiameter);

    UIBezierPath *thumbPath = [UIBezierPath bezierPathWithOvalInRect:thumb];
    if (self.on) {
        [[UIColor colorWithWhite:1.0f alpha:1.0f] setFill];
        [thumbPath fill];

        UIBezierPath *tick = [UIBezierPath bezierPath];
        CGFloat cx = CGRectGetMidX(thumb);
        CGFloat cy = CGRectGetMidY(thumb);
        CGFloat s = thumbDiameter * 0.24f;
        [tick moveToPoint:CGPointMake(cx - s, cy)];
        [tick addLineToPoint:CGPointMake(cx - s * 0.25f, cy + s * 0.7f)];
        [tick addLineToPoint:CGPointMake(cx + s, cy - s * 0.75f)];
        tick.lineWidth = MAX(1.5f, thumbDiameter * 0.11f);
        tick.lineCapStyle = kCGLineCapRound;
        tick.lineJoinStyle = kCGLineJoinRound;
        [[LTTheme accent] setStroke];
        [tick stroke];
    } else {
        [[LTTheme placeholder] setFill];
        [thumbPath fill];
    }
}

@end

@implementation LTCardSegmented

- (void)layoutSubviews {
    [super layoutSubviews];
    LTHideControlInternals(self);
    [self setNeedsDisplay];
}

- (void)setSelectedSegmentIndex:(NSInteger)index {
    [super setSelectedSegmentIndex:index];
    [self setNeedsDisplay];
}

- (CGFloat)itemWidth {
    NSInteger count = (NSInteger)self.numberOfSegments;
    if (count <= 0) return 0.0f;
    return CGRectGetWidth(self.bounds) / (CGFloat)count;
}

- (void)drawRect:(CGRect)rect {
    CGFloat radius = CGRectGetHeight(rect) / 2.0f;
    if (radius <= 0.0f) return;

    UIBezierPath *track = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius];
    [[LTTheme fill] setFill];
    [track fill];

    CGFloat width = [self itemWidth];
    if (width > 0.0f && self.selectedSegmentIndex < (NSInteger)self.numberOfSegments) {
        CGRect pill = CGRectMake(self.selectedSegmentIndex * width, 0.0f, width, CGRectGetHeight(rect));
        // Inset a little so the pill reads as sitting inside the track.
        pill = CGRectInset(pill, 3.0f, 3.0f);
        UIBezierPath *pillPath = [UIBezierPath bezierPathWithRoundedRect:pill
                                                          cornerRadius:CGRectGetHeight(pill) / 2.0f];
        [[LTTheme cellBackground] setFill];
        [pillPath fill];
    }

    UIFont *font = [UIFont systemFontOfSize:13.0f];
    for (NSInteger i = 0; i < (NSInteger)self.numberOfSegments; i++) {
        NSString *title = [self titleForSegmentAtIndex:i];
        if (![title isKindOfClass:[NSString class]]) continue;
        CGRect item = CGRectMake(i * width, 0.0f, width, CGRectGetHeight(rect));
        CGSize size = [title sizeWithFont:font];
        CGRect label = CGRectMake(CGRectGetMinX(item) + (width - size.width) / 2.0f,
                                  CGRectGetMidY(item) - size.height / 2.0f,
                                  size.width, size.height);
        if (i == self.selectedSegmentIndex) {
            [[LTTheme text] setFill];
        } else {
            [[LTTheme secondaryText] setFill];
        }
        [title drawInRect:label withFont:font];
    }
}

@end

@implementation LTCardChevron

- (id)initWithFrame:(CGRect)frame {
    self = (self = [super initWithFrame:frame]) ? self : nil;
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        _color = nil;
    }
    return self;
}

- (void)setColor:(UIColor *)color {
    _color = color;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    UIColor *color = self.color ?: [LTTheme secondaryText];
    CGFloat w = CGRectGetWidth(rect);
    CGFloat h = CGRectGetHeight(rect);
    CGFloat stroke = MAX(1.5f, w * 0.12f);
    CGFloat inset = stroke / 2.0f + 1.0f;

    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(inset, inset)];
    [path addLineToPoint:CGPointMake(w - inset, h / 2.0f)];
    [path addLineToPoint:CGPointMake(inset, h - inset)];
    path.lineWidth = stroke;
    path.lineCapStyle = kCGLineCapRound;
    path.lineJoinStyle = kCGLineJoinRound;
    [color setStroke];
    [path stroke];
}

@end
