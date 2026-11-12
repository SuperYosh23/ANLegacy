#import <UIKit/UIKit.h>
#import "LTModel.h"

@class LTSeedSearchViewController;
@protocol LTSeedSearchViewControllerDelegate <NSObject>
- (void)seedSearchViewController:(LTSeedSearchViewController *)controller didSelectSeed:(LTStationSeed *)seed;
@end

@interface LTSeedSearchViewController : UIViewController

@property (nonatomic, weak) id<LTSeedSearchViewControllerDelegate> delegate;

- (id)initWithSeedType:(NSString *)seedType; // "track", "artist", or "album"

@end
