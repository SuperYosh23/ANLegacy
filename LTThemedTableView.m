#import "LTThemedTableView.h"
#import "LTTheme.h"
#import <objc/runtime.h>

// Horizontal inset of a card from the edge of the table.
static const CGFloat LTCardInset = 8.0f;
// Gap between the card's edge and the separator line, so the separator lines up
// with the text rather than with the card.
static const CGFloat LTCardSeparatorInset = 8.0f;

// Draws the card behind a cell, rounding only the corners that face away from
// the rest of its group: the first row of a section rounds its top, the last
// rounds its bottom, a lone row rounds both, and rows in the middle round
// nothing, so a group reads as one card.
@interface LTRoundedCardView : UIView
@property (nonatomic, assign) BOOL roundsTop;
@property (nonatomic, assign) BOOL roundsBottom;
@property (nonatomic, assign) BOOL drawsSeparator;
@end

@implementation LTRoundedCardView

- (void)setRoundsTop:(BOOL)value {
    if (_roundsTop == value) return;
    _roundsTop = value;
    [self setNeedsDisplay];
}

- (void)setRoundsBottom:(BOOL)value {
    if (_roundsBottom == value) return;
    _roundsBottom = value;
    [self setNeedsDisplay];
}

- (void)setDrawsSeparator:(BOOL)value {
    if (_drawsSeparator == value) return;
    _drawsSeparator = value;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    CGFloat minX = CGRectGetMinX(rect);
    CGFloat maxX = CGRectGetMaxX(rect);
    CGFloat minY = CGRectGetMinY(rect);
    CGFloat maxY = CGRectGetMaxY(rect);
    CGFloat radius = MIN([LTTheme cornerRadius],
                         MIN(CGRectGetWidth(rect), CGRectGetHeight(rect)) / 2.0f);

    UIBezierPath *path = [UIBezierPath bezierPath];
    if (self.roundsTop) {
        [path moveToPoint:CGPointMake(minX, minY + radius)];
        [path addLineToPoint:CGPointMake(maxX - radius, minY)];
        [path addArcWithCenter:CGPointMake(maxX - radius, minY + radius)
                        radius:radius startAngle:-M_PI_2 endAngle:0 clockwise:YES];
    } else {
        [path moveToPoint:CGPointMake(minX, minY)];
        [path addLineToPoint:CGPointMake(maxX, minY)];
    }

    if (self.roundsBottom) {
        [path addLineToPoint:CGPointMake(maxX, maxY - radius)];
        [path addArcWithCenter:CGPointMake(maxX - radius, maxY - radius)
                        radius:radius startAngle:0 endAngle:M_PI_2 clockwise:YES];
    } else {
        [path addLineToPoint:CGPointMake(maxX, maxY)];
    }

    if (self.roundsBottom) {
        [path addLineToPoint:CGPointMake(minX + radius, maxY)];
        [path addArcWithCenter:CGPointMake(minX + radius, maxY - radius)
                        radius:radius startAngle:M_PI_2 endAngle:M_PI clockwise:YES];
    } else {
        [path addLineToPoint:CGPointMake(minX, maxY)];
    }

    if (self.roundsTop) {
        [path addLineToPoint:CGPointMake(minX, minY + radius)];
        [path addArcWithCenter:CGPointMake(minX + radius, minY + radius)
                        radius:radius startAngle:M_PI endAngle:M_PI_2 clockwise:YES];
    } else {
        [path addLineToPoint:CGPointMake(minX, minY)];
    }
    [path closePath];

    [[LTTheme cellBackground] setFill];
    [path fill];

    if (self.drawsSeparator) {
        UIBezierPath *line = [UIBezierPath bezierPath];
        CGFloat y = maxY - 0.5f;
        [line moveToPoint:CGPointMake(minX + LTCardSeparatorInset, y)];
        [line addLineToPoint:CGPointMake(maxX - LTCardSeparatorInset, y)];
        line.lineWidth = 1.0f / [UIScreen mainScreen].scale;
        [[LTTheme separator] setStroke];
        [line stroke];
    }
}

@end

// The cell's original background colour, kept so Native can put it back
// untouched. Without this, switching back would leave cells in whatever colour
// the card treatment happened to leave behind.
static const void *kLTCellOriginalBackgroundKey = &kLTCellOriginalBackgroundKey;

@implementation LTThemedTableView

- (void)layoutSubviews {
    [super layoutSubviews];
    if (![LTTheme isModern]) {
        [self restoreNativeCells];
        return;
    }
    [self applyModernCards];
}

// Rounds the visible cells into cards.
- (void)applyModernCards {
    for (UITableViewCell *cell in self.visibleCells) {
        NSIndexPath *indexPath = [self indexPathForCell:cell];
        if (!indexPath) continue;

        // Grouped tables have a header above the first row, so the first row of
        // a section needs a little space above it for the card to read as
        // separate.
        BOOL first = (indexPath.row == 0);
        BOOL last = (indexPath.row >= [self numberOfRowsInSection:indexPath.section] - 1);

        LTRoundedCardView *card = [self cardViewForCell:cell];
        card.roundsTop = first;
        card.roundsBottom = last;
        card.drawsSeparator = !last;
        card.backgroundColor = [UIColor clearColor];
        [card setNeedsDisplay];

        CGRect frame = cell.bounds;
        frame.origin.x = LTCardInset;
        frame.size.width -= LTCardInset * 2.0f;
        // A hair of vertical breathing room so the card does not touch the
        // section header above it.
        if (first) {
            frame.origin.y += 4.0f;
            frame.size.height -= 4.0f;
        }
        card.frame = frame;

        if (cell.backgroundView != nil) {
            // A cell with its own background view would cover the card.
            cell.backgroundView = nil;
        }
        UIColor *original = objc_getAssociatedObject(cell, kLTCellOriginalBackgroundKey);
        if (original == nil) {
            objc_setAssociatedObject(cell, kLTCellOriginalBackgroundKey,
                                     cell.backgroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        cell.backgroundColor = [UIColor clearColor];
    }
}

// Puts the cells back exactly as they were before the card treatment.
- (void)restoreNativeCells {
    for (UITableViewCell *cell in self.visibleCells) {
        LTRoundedCardView *card = [self cardViewForCell:cell];
        if (card) [card removeFromSuperview];

        UIColor *original = objc_getAssociatedObject(cell, kLTCellOriginalBackgroundKey);
        if (original) {
            cell.backgroundColor = original;
            objc_setAssociatedObject(cell, kLTCellOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

- (LTRoundedCardView *)cardViewForCell:(UITableViewCell *)cell {
    for (UIView *subview in cell.subviews) {
        if ([subview isKindOfClass:[LTRoundedCardView class]]) return (LTRoundedCardView *)subview;
    }
    LTRoundedCardView *card = [[LTRoundedCardView alloc] initWithFrame:cell.bounds];
    card.opaque = NO;
    card.userInteractionEnabled = NO;
    card.backgroundColor = [UIColor clearColor];
    [cell insertSubview:card atIndex:0];
    return card;
}

@end
