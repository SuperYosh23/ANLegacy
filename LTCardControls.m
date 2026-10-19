#import "LTCardControls.h"
#import "LTTheme.h"
#import "LTLog.h"

@implementation LTCardSegmented {
    UIFont *_titleFont;
}

- (id)initWithFrame:(CGRect)frame {
    self = (self = [super initWithFrame:frame]) ? self : nil;
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        _selectedIndex = 0;
    }
    return self;
}

- (instancetype)initWithItems:(NSArray *)items {
    self = (self = [super initWithFrame:CGRectZero]) ? self : nil;
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        _selectedIndex = 0;
        _items = [items copy];
    }
    return self;
}

- (void)setItems:(NSArray *)items {
    _items = [items copy];
    [self setNeedsDisplay];
}

- (void)setSelectedIndex:(NSInteger)selectedIndex {
    if (_selectedIndex == selectedIndex) return;
    _selectedIndex = selectedIndex;
    [self setNeedsDisplay];
}

- (NSInteger)numberOfSegments {
    return (NSInteger)self.items.count;
}

- (void)setTitleTextAttributes:(NSDictionary *)attributes forState:(UIControlState)state {
    UIFont *font = [attributes objectForKey:NSFontAttributeName];
    if ([font isKindOfClass:[UIFont class]]) {
        _titleFont = font;
        [self setNeedsDisplay];
    }
}

- (CGFloat)itemWidth {
    NSInteger count = [self numberOfSegments];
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
    if (width > 0.0f && self.selectedIndex < [self numberOfSegments]) {
        CGRect pill = CGRectMake(self.selectedIndex * width, 0.0f, width, CGRectGetHeight(rect));
        // Inset a little so the pill reads as sitting inside the track.
        pill = CGRectInset(pill, 3.0f, 3.0f);
        UIBezierPath *pillPath = [UIBezierPath bezierPathWithRoundedRect:pill
                                                          cornerRadius:CGRectGetHeight(pill) / 2.0f];
        [[LTTheme cellBackground] setFill];
        [pillPath fill];
    }

    UIFont *font = _titleFont ?: [UIFont systemFontOfSize:13.0f];
    for (NSInteger i = 0; i < [self numberOfSegments]; i++) {
        NSString *title = [self.items objectAtIndex:(NSUInteger)i];
        if (![title isKindOfClass:[NSString class]]) continue;
        CGRect item = CGRectMake(i * width, 0.0f, width, CGRectGetHeight(rect));
        CGSize size = [title sizeWithFont:font];
        CGRect label = CGRectMake(CGRectGetMinX(item) + (width - size.width) / 2.0f,
                                  CGRectGetMidY(item) - size.height / 2.0f,
                                  size.width, size.height);
        if (i == self.selectedIndex) {
            [[LTTheme text] setFill];
        } else {
            [[LTTheme secondaryText] setFill];
        }
        [title drawInRect:label withFont:font];
    }
}

// Each segment is a touch target of its own, so the tap is turned into a
// selection and reported the way the platform's segmented control reports it.
- (void)touchUpInside:(id)sender {
    NSInteger index = [sender tag];
    if (index < 0 || index >= [self numberOfSegments]) return;
    if (index == self.selectedIndex) return;
    self.selectedIndex = index;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

// The touch lands on the control, not on a per-segment button, so the segment
// is worked out from where the touch was. The control has no subviews to
// interfere with, which is the whole point of drawing it ourselves.
- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    UITouch *touch = [touches anyObject];
    if (!touch) return;
    CGFloat width = [self itemWidth];
    if (width <= 0.0f) return;
    CGPoint point = [touch locationInView:self];
    NSInteger index = (NSInteger)floor(point.x / width);
    if (index < 0 || index >= [self numberOfSegments]) return;
    if (index == self.selectedIndex) return;
    self.selectedIndex = index;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

// Reports which segment was tapped, the way -valueChanged does for the
// platform's control.
- (NSInteger)selectedSegmentIndex {
    return self.selectedIndex;
}

// The screens set the selection through the platform's spelling, so this needs
// to exist or the call goes nowhere.
- (void)setSelectedSegmentIndex:(NSInteger)index {
    self.selectedIndex = index;
}

@end

@implementation LTSectionHeaderView

+ (instancetype)headerWithTitle:(NSString *)title {
    LTSectionHeaderView *view = [[LTSectionHeaderView alloc] initWithFrame:CGRectZero];
    view.backgroundColor = [UIColor clearColor];
    view.opaque = NO;
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.text = title;
    label.font = [UIFont boldSystemFontOfSize:13.0f];
    label.textColor = [LTTheme secondaryText];
    label.backgroundColor = [UIColor clearColor];
    [view addSubview:label];
    return view;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    for (UIView *subview in self.subviews) {
        if (![subview isKindOfClass:[UILabel class]]) continue;
        CGRect frame = subview.frame;
        frame.origin.x = 16.0f;
        frame.origin.y = 0.0f;
        frame.size.width = CGRectGetWidth(self.bounds) - 16.0f;
        frame.size.height = CGRectGetHeight(self.bounds);
        subview.frame = frame;
    }
}

@end
