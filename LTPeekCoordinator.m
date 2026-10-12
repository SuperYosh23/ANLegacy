#import "LTPeekCoordinator.h"
#import "LTLog.h"
#import "LTModel.h"
#import "LTArtworkPeekViewController.h"
#import "LTPlayerController.h"
#import <objc/message.h>

@interface LTPeekCoordinator ()
@property (nonatomic, weak) UIViewController *owner;
@property (nonatomic, weak) UIView *sourceView;
@property (nonatomic, copy) LTPeekProviderBlock provider;
@property (nonatomic, copy) LTPeekCommitBlock commit;
// Force past which a press counts as "harder than a peek", and the guard so one
// press only fires once no matter how many times UIKit calls back.
@property (nonatomic, assign) CGFloat deepPressForce;
@property (nonatomic, assign) BOOL deepPressFired;
@end

@implementation LTPeekCoordinator

- (instancetype)initWithOwner:(UIViewController *)owner
                    sourceView:(UIView *)sourceView
                 peekProvider:(LTPeekProviderBlock)provider
                       commit:(LTPeekCommitBlock)commit {
    if ((self = [super init])) {
        _owner = owner;
        _sourceView = sourceView;
        _provider = [provider copy];
        _commit = [commit copy];
        // UITouch.force runs 0..1, where 1 is a fully committed press. The peek
        // itself appears around half, so anything past this is unambiguously
        // "pressed harder", not just a press-in.
        _deepPressForce = 0.95f;
    }
    return self;
}

- (void)registerPreview {
    UIViewController *owner = self.owner;
    UIView *source = self.sourceView;
    if (!owner || !source) return;

    // Available from iOS 9; the app still supports iOS 6, where this selector is
    // absent and peek is simply unavailable.
    SEL selector = @selector(registerForPreviewingWithDelegate:sourceView:);
    if (![owner respondsToSelector:selector]) {
        LTLog(@"PEEK unavailable on this OS");
        return;
    }
    // Sent through objc_msgSend so the iOS 9-only selector is not called directly
    // against an iOS 6 deployment target.
    id (*send)(id, SEL, id, id) = (id (*)(id, SEL, id, id))objc_msgSend;
    id context = send(owner, selector, (id)self, source);
    LTLog(@"PEEK registered on %@ ctx=%@", NSStringFromClass([source class]), context ? @"yes" : @"no");
}

#pragma mark - UIViewControllerPreviewingDelegate

// iOS 9.0 through 10.x. The inSourceView: argument below did not exist yet, and
// UIKit looks for this exact selector, so it has to be implemented separately
// from the newer variant.
- (UIViewController *)previewingContext:(id<UIViewControllerPreviewing>)previewingContext
                  viewControllerForLocation:(CGPoint)location {
    return [self peekViewControllerForLocation:location];
}

// iOS 11 and later.
- (UIViewController *)previewingContext:(id<UIViewControllerPreviewing>)previewingContext
                  viewControllerForLocation:(CGPoint)location
                          inSourceView:(UIView *)sourceView {
    return [self peekViewControllerForLocation:location];
}

- (void)previewingContext:(id<UIViewControllerPreviewing>)previewingContext
    commitViewController:(UIViewController *)viewControllerToCommit {
    if (!self.commit) return;   // nothing to open; UIKit dismisses the peek
    self.commit(viewControllerToCommit);
}

- (UIViewController *)peekViewControllerForLocation:(CGPoint)location {
    // A new press: let it deep-press again.
    self.deepPressFired = NO;
    UIViewController *peek = self.provider ? self.provider(location) : nil;
    LTLog(@"PEEK %@ at %.0f,%.0f", peek ? @"hit" : @"miss", location.x, location.y);
    return peek;
}

#pragma mark - Deep press

// The interaction argument here is the UITouch itself, which is where the force
// lives. UIKit calls this continuously while a peek is up, so it is the one
// place that sees the press getting harder with the finger still down.
//
// -force only exists from iOS 9, which is also the only OS that sends this, so
// the respondsToSelector guard is belt and braces rather than load-bearing.
// The block argument is named `handler`, not `transitionProgress`: the latter
// is already a CGFloat parameter in this selector, and shadowing it made the
// dismissal call read as calling a float. The selector itself is unchanged, so
// UIKit still finds this.
- (void)previewingContext:(id<UIViewControllerPreviewing>)previewingContext
     updatePreviewCommit:(void (^)(UIViewController *previewViewController, void (^commit)(void)))handler
       transitionProgress:(CGFloat)transitionProgress {
    if (!self.deepPress) return;
    if (self.deepPressFired) return;

    id touch = (id)previewingContext;
    if (![touch respondsToSelector:@selector(force)]) return;

    // Read through objc_msgSend so the iOS 9-only property is not called against
    // an iOS 6 deployment target.
    CGFloat (*getForce)(id, SEL) = (CGFloat (*)(id, SEL))objc_msgSend;
    CGFloat force = getForce(touch, @selector(force));
    if (force < self.deepPressForce) return;

    // The row is resolved at press time, not captured when the peek was built:
    // the finger is still down and the list may have moved underneath it.
    CGPoint (*getLocation)(id, SEL, id) = (CGPoint (*)(id, SEL, id))objc_msgSend;
    CGPoint location = getLocation(touch, @selector(locationInView:), self.sourceView);

    self.deepPressFired = YES;
    LTLog(@"PEEK deep press at force=%.2f (%.0f,%.0f)", force, location.x, location.y);
    self.deepPress(location);

    // Dismiss the peek and commit nothing: without this UIKit would go on to
    // present the preview as well as having run the action.
    if (handler) {
        handler(nil, ^{
            // Empty commit: the action has already run.
        });
    }
}

@end
@implementation LTPeekCoordinator (Songs)

+ (UIImage *)artworkForRowAtIndexPath:(NSIndexPath *)indexPath inTableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    if ([cell.imageView isKindOfClass:[UIImageView class]]) return cell.imageView.image;
    return nil;
}

+ (LTPeekCoordinator *)songArtworkPeekForTableView:(UITableView *)tableView
                                             owner:(UIViewController *)owner
                                   songAtIndexPath:(LTSongAtIndexPathBlock)songAtIndexPath {
    LTPeekCoordinator *coordinator = [[LTPeekCoordinator alloc] initWithOwner:owner
                                                                    sourceView:tableView
                                                                 peekProvider:^UIViewController *(CGPoint location) {
        NSIndexPath *indexPath = [tableView indexPathForRowAtPoint:location];
        if (!indexPath) return nil;
        LTTrack *track = songAtIndexPath(indexPath);
        if (!track) return nil;
        // Reuse what the row already shows, so the peek is never blank while a
        // new image loads.
        UIImage *image = [LTPeekCoordinator artworkForRowAtIndexPath:indexPath inTableView:tableView];
        return [[LTArtworkPeekViewController alloc] initWithTrack:track image:image];
    } commit:nil];
    // Pressing harder than a peek starts the song.
    coordinator.deepPress = ^(CGPoint location) {
        NSIndexPath *current = [tableView indexPathForRowAtPoint:location];
        if (!current) return;
        LTTrack *song = songAtIndexPath(current);
        if (!song) return;
        LTLog(@"PEEK deep play %@", song.title);
        [LTPlayerController sharedController].queueSourceName = @"iPod";
        [[LTPlayerController sharedController] playQueue:@[song] atIndex:0];
    };
    [coordinator registerPreview];
    return coordinator;
}

@end
