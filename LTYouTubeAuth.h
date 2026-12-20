#import <Foundation/Foundation.h>

extern NSString *const LTYouTubeAuthChangedNotification;

@interface LTYouTubeAuth : NSObject
+ (void)restore;
+ (BOOL)isSignedIn;
+ (NSString *)accessToken;
+ (void)signOut;
+ (NSString *)userCode;
+ (NSString *)verificationURL;
+ (NSString *)beginDeviceFlow;
+ (NSInteger)pollDeviceFlow;
+ (NSTimeInterval)pollInterval;
+ (NSInteger)signatureTimestamp;
+ (NSString *)cpn;
@end
