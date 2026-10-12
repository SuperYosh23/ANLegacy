#import "LTPeekCoordinator.h"
#import "LTLog.h"
#import "LTModel.h"
#import "LTArtworkPeekViewController.h"
#import "LTPlayerController.h"
#import "LTForcePressRecognizer.h"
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

    // The deep-press gesture is independent of the peek: it is a recognizer on
    // the source view rather than a previewing callback, because UIKit does not
    // report touch force for a plain peek. Installed before the availability
    // check below, since it is a no-op of its own below iOS 9.
    if (self.deepPress) {
        LTForcePressBlock block = self.deepPress;
        [LTForcePressRecognizer recognizerWithView:source block:^(CGPoint location) {
            block(location);
        }];
        LTLog(@"PEEK force recogniser installed");
    }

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
    // Pressing harder than a peek starts the song. UITouch.force is watched by a
    // recognizer rather than by a previewing callback: UIKit only sends
    // -previewingContext:updatePreviewCommit:transitionProgress: when it is
    // previewing a context menu, never for a plain peek, so the handler that was
    // there simply never ran.
    coordinator.deepPress = ^(CGPoint location) {
        NSIndexPath *current = [tableView indexPathForRowAtPoint:location];
        if (!current) return;
        LTTrack *song = songAtIndexPath(current);
        if (!song) return;
        LTLog(@"FORCE play %@", song.title);
        [LTPlayerController sharedController].queueSourceName = @"iPod";
        [[LTPlayerController sharedController] playQueue:@[song] atIndex:0];
    };

    [coordinator registerPreview];
    return coordinator;
}

@end
