#import "LTThemedTableView.h"
#import "LTTheme.h"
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

    // The trailing accessory, if the screen set one.
    if (self.accessoryImage) {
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
// The cell's own accessory type, so it can be put back.
static const void *kLTCellAccessoryTypeKey = &kLTCellAccessoryTypeKey;

@implementation LTThemedTableView

- (id)initWithFrame:(CGRect)frame style:(UITableViewStyle)style {
    self = (self = [super initWithFrame:frame style:style]) ? self : nil;
    if (self) [self applySeparatorStyle];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self applySeparatorStyle];
    if (![LTTheme isModern]) {
        [self restoreNativeCells];
        return;
    }
    [self applyModernRows];
}

// Turns the platform's separators off.
//
// The inset trick only moves a separator drawn at a cell's edge, and it does
// nothing for the lines a grouped table draws under a section - which is where
// the ones in the empty space below the last item came from. The separator
// style is the setting that actually controls all of them.
- (void)applySeparatorStyle {
    if ([LTTheme isModern]) {
        if (self.separatorStyle == UITableViewCellSeparatorStyleNone) return;
        self.separatorStyle = UITableViewCellSeparatorStyleNone;
        // Changing the style does not redraw the separators on cells that are
        // already on screen - they keep theirs until the table reloads. That is
        // why the lines only went away after visiting another tab and coming
        // back: the table had been reloaded by then.
        [self reloadData];
    } else if (self.separatorStyle != UITableViewCellSeparatorStyleSingleLine) {
        self.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
        [self reloadData];
    }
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
        if ([cell.accessoryView isKindOfClass:[UIImageView class]]) {
            row.accessoryImage = [(UIImageView *)cell.accessoryView image];
        } else {
            row.accessoryImage = nil;
        }
        [row setNeedsDisplay];

        CGRect frame = cell.bounds;
        frame.origin.x = LTCardInset;
        frame.size.width -= LTCardInset * 2.0f;
        // The card starts below the top of the cell, for the gap, and runs all
        // the way to the bottom. The platform draws its separator at the very
        // bottom edge of the cell, so the card covers it.
        frame.origin.y += LTCardGap;
        frame.size.height -= LTCardGap;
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

        // The platform's separator line. Insetting it by the full width pushes
        // it off the edge of the cell, which is the only way to hide it: there
        // is no "no separator" setting.
        // Insetting the left edge by the cell's full width moves the
        // separator's start past the cell's right edge, so it is not drawn.
        // (Insetting both sides by the width overflows and is clamped, which
        // does not work.)
        //
        // -separatorInset arrived in iOS 7 and the 3GS runs 6.1.6, where
        // sending it is an unrecognised selector and a crash on launch.
        if ([cell respondsToSelector:@selector(setSeparatorInset:)]) {
            cell.separatorInset = UIEdgeInsetsMake(0, CGRectGetWidth(cell.bounds), 0, 0);
        }

        // And its disclosure indicator, which is drawn by the cell itself and
        // would otherwise sit on top of our row.
        if (cell.accessoryType != UITableViewCellAccessoryNone) {
            NSNumber *saved = [NSNumber numberWithInteger:cell.accessoryType];
            objc_setAssociatedObject(cell, kLTCellAccessoryTypeKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            cell.accessoryType = UITableViewCellAccessoryNone;
        }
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
        if ([cell respondsToSelector:@selector(setSeparatorInset:)]) {
            cell.separatorInset = UIEdgeInsetsMake(0, 0, 0, 0);
        }

        NSNumber *savedType = objc_getAssociatedObject(cell, kLTCellAccessoryTypeKey);
        if (savedType) {
            cell.accessoryType = (UITableViewCellAccessoryType)[savedType integerValue];
            objc_setAssociatedObject(cell, kLTCellAccessoryTypeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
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
