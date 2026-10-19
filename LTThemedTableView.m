#import "LTThemedTableView.h"
#import "LTTheme.h"
#import "LTCardControls.h"
#import <objc/runtime.h>

// Horizontal inset of a card from the edge of the table. Material 3 uses 16pt
// of side padding on a phone.
static const CGFloat LTCardInset = 16.0f;
// Space above and below each card, so they read as separate surfaces.
static const CGFloat LTCardGap = 6.0f;
// The artwork's size in a list row.
static const CGFloat LTArtworkSize = 44.0f;

// One row of the list, drawn by us.
//
// The content is taken from the cell the table view handed us - the title, the
// subtitle, the artwork and the accessory - so the screens do not have to
// change at all. What changes is that none of the platform's own chrome is
// used: no cell background, no grouped corners, no separator, no selection
// highlight.
@interface LTCardRowView : UIView

// The content, copied from the cell.
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, strong) UIImage *artwork;
@property (nonatomic, strong) UIImage *accessoryImage;
@property (nonatomic, assign) BOOL showsChevron;
@property (nonatomic, assign) BOOL selected;

@end

@implementation LTCardRowView

- (void)setTitle:(NSString *)title {
    _title = [title copy];
    [self setNeedsDisplay];
}

- (void)setSubtitle:(NSString *)subtitle {
    _subtitle = [subtitle copy];
    [self setNeedsDisplay];
}

- (void)setArtwork:(UIImage *)artwork {
    _artwork = artwork;
    [self setNeedsDisplay];
}

- (void)setAccessoryImage:(UIImage *)accessoryImage {
    _accessoryImage = accessoryImage;
    [self setNeedsDisplay];
}

- (void)setShowsChevron:(BOOL)showsChevron {
    _showsChevron = showsChevron;
    [self setNeedsDisplay];
}

- (void)setSelected:(BOOL)selected {
    _selected = selected;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGFloat radius = [LTTheme cornerRadius];

    // The card. A selected row is filled with the theme's accent container, the
    // way Material 3 marks a selected list item.
    UIBezierPath *card = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius];
    if (self.selected) {
        [[LTTheme accent] setFill];
        [card fill];
    } else {
        [[LTTheme cellBackground] setFill];
        [card fill];
    }

    CGFloat pad = 12.0f;
    CGFloat textX = pad;
    CGFloat textWidth = CGRectGetWidth(rect) - pad * 2.0f;

    // The artwork, with Material 3's rounded shape.
    if (self.artwork) {
        CGRect art = CGRectMake(pad, (CGRectGetHeight(rect) - LTArtworkSize) / 2.0f,
                                LTArtworkSize, LTArtworkSize);
        UIBezierPath *clip = [UIBezierPath bezierPathWithRoundedRect:art
                                                          cornerRadius:[LTTheme largeCornerRadius]];
        CGContextRef ctx = UIGraphicsGetCurrentContext();
        if (ctx) {
            CGContextSaveGState(ctx);
            [clip addClip];
            [self.artwork drawInRect:art];
            CGContextRestoreGState(ctx);
        }
        textX = CGRectGetMaxX(art) + pad;
        textWidth = CGRectGetWidth(rect) - textX - pad;
    }

    // The trailing accessory: a chevron, or the screen's own accessory image.
    if (self.showsChevron) {
        CGFloat size = 12.0f;
        CGRect chevron = CGRectMake(CGRectGetWidth(rect) - pad - size,
                                    (CGRectGetHeight(rect) - size) / 2.0f, size, size);
        LTCardChevron *view = [[LTCardChevron alloc] initWithFrame:chevron];
        view.color = self.selected ? [UIColor colorWithWhite:1.0f alpha:0.9f] : [LTTheme secondaryText];
        [view drawRect:chevron];
    } else if (self.accessoryImage) {
        CGFloat size = 22.0f;
        CGRect art = CGRectMake(CGRectGetWidth(rect) - pad - size,
                                (CGRectGetHeight(rect) - size) / 2.0f, size, size);
        [self.accessoryImage drawInRect:art];
    }

    // The text. Material 3's list uses a 16pt title and a 14pt supporting
    // label, in the on-surface and on-surface-variant colours.
    BOOL hasSubtitle = self.subtitle.length > 0;
    UIColor *titleColor = self.selected ? [UIColor colorWithWhite:1.0f alpha:0.95f] : [LTTheme text];
    UIColor *subtitleColor = self.selected ? [UIColor colorWithWhite:1.0f alpha:0.8f] : [LTTheme secondaryText];

    UIFont *titleFont = [UIFont systemFontOfSize:16.0f];
    CGFloat titleHeight = 20.0f;
    CGFloat subtitleHeight = 16.0f;
    CGFloat totalHeight = titleHeight + (hasSubtitle ? subtitleHeight : 0.0f);
    CGFloat titleY = (CGRectGetHeight(rect) - totalHeight) / 2.0f;

    // The title is drawn with attributes rather than withFont:, so the colour
    // can be the theme's.
    if (self.title.length) {
        NSDictionary *attributes = @{
            NSFontAttributeName: titleFont,
            NSForegroundColorAttributeName: titleColor,
        };
        [self.title drawInRect:CGRectMake(textX, titleY, textWidth, titleHeight)
                withAttributes:attributes];
    }

    if (hasSubtitle) {
        UIFont *subtitleFont = [UIFont systemFontOfSize:13.0f];
        NSDictionary *attributes = @{
            NSFontAttributeName: subtitleFont,
            NSForegroundColorAttributeName: subtitleColor,
        };
        [self.subtitle drawInRect:CGRectMake(textX, titleY + titleHeight, textWidth, subtitleHeight)
                   withAttributes:attributes];
    }
}

@end

// The cell's original background colour, kept so Native can put it back
// untouched.
static const void *kLTCellOriginalBackgroundKey = &kLTCellOriginalBackgroundKey;

@implementation LTThemedTableView

- (void)layoutSubviews {
    [super layoutSubviews];
    if (![LTTheme isModern]) {
        [self restoreNativeCells];
        return;
    }
    [self applyModernRows];
}

// Puts our own row behind each visible cell, and hides the cell's own chrome.
- (void)applyModernRows {
    for (UITableViewCell *cell in self.visibleCells) {
        NSIndexPath *indexPath = [self indexPathForCell:cell];
        if (!indexPath) continue;

        LTCardRowView *row = [self rowViewForCell:cell];
        row.title = cell.textLabel.text;
        row.subtitle = cell.detailTextLabel.text;
        row.artwork = cell.imageView.image;
        row.selected = cell.selected;
        // The platform's disclosure indicator is a triangle; ours is a chevron.
        row.showsChevron = (cell.accessoryType == UITableViewCellAccessoryDisclosureIndicator ||
                            cell.accessoryType == UITableViewCellAccessoryDetailDisclosureButton);
        if (!row.showsChevron) {
            if ([cell.accessoryView isKindOfClass:[UIImageView class]]) {
                row.accessoryImage = [(UIImageView *)cell.accessoryView image];
            } else {
                row.accessoryImage = nil;
            }
        }
        [row setNeedsDisplay];

        CGRect frame = cell.bounds;
        frame.origin.x = LTCardInset;
        frame.size.width -= LTCardInset * 2.0f;
        frame.origin.y += LTCardGap;
        frame.size.height -= LTCardGap * 2.0f;
        row.frame = frame;

        // The cell's own chrome is what makes this still look like an iOS
        // list, so it goes: no background, no background view, no separator,
        // and no selection highlight.
        // The cell's own content views have to go, or the platform's text layout
    // and artwork are drawn on top of ours and the row still reads as an iOS
    // cell. The cell's content view is where our row goes: at index 0 of the
    // cell's own subviews it would sit *behind* the content view and never be
    // seen at all.
    cell.textLabel.hidden = YES;
    cell.detailTextLabel.hidden = YES;
    cell.imageView.hidden = YES;
    cell.contentView.backgroundColor = [UIColor clearColor];

    if (cell.backgroundView != nil) cell.backgroundView = nil;
        UIColor *original = objc_getAssociatedObject(cell, kLTCellOriginalBackgroundKey);
        if (original == nil) {
            objc_setAssociatedObject(cell, kLTCellOriginalBackgroundKey,
                                     cell.backgroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        cell.backgroundColor = [UIColor clearColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.separatorInset = UIEdgeInsetsMake(0, 0, 0, 0);
    }
}

// Puts the cells back exactly as they were before.
- (void)restoreNativeCells {
    for (UITableViewCell *cell in self.visibleCells) {
        LTCardRowView *row = [self rowViewForCell:cell];
        if (row) [row removeFromSuperview];

        // The content views come back, and so does the content view's own
        // background.
        cell.textLabel.hidden = NO;
        cell.detailTextLabel.hidden = NO;
        cell.imageView.hidden = NO;

        UIColor *original = objc_getAssociatedObject(cell, kLTCellOriginalBackgroundKey);
        if (original) {
            cell.backgroundColor = original;
            objc_setAssociatedObject(cell, kLTCellOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.separatorInset = UIEdgeInsetsMake(0, 0, 0, 0);
    }
}

- (LTCardRowView *)rowViewForCell:(UITableViewCell *)cell {
    UIView *container = cell.contentView ?: cell;
    for (UIView *subview in container.subviews) {
        if ([subview isKindOfClass:[LTCardRowView class]]) return (LTCardRowView *)subview;
    }
    LTCardRowView *row = [[LTCardRowView alloc] initWithFrame:container.bounds];
    row.backgroundColor = [UIColor clearColor];
    row.opaque = NO;
    row.userInteractionEnabled = NO;
    [container insertSubview:row atIndex:0];
    return row;
}

@end
