#import <Foundation/Foundation.h>

// How hard the motor pulse hits, weakest first. The scale runs in seven steps
// because a motor is coarse: the useful range of VibePattern duration is only a
// few tens of milliseconds, so the ends need finer gradations than three
// evenly spaced levels would give. See LTMotorPulse in LTHaptics.m for the
// duration/intensity behind each one.
typedef NS_ENUM(NSInteger, LTHapticStrength) {
    LTHapticStrengthExtremelyLow = 0,
    LTHapticStrengthVeryLow,
    LTHapticStrengthLow,
    LTHapticStrengthMedium,
    LTHapticStrengthHigh,
    LTHapticStrengthVeryHigh,
    LTHapticStrengthExtremelyHigh,
    LTHapticStrengthCount,
};

// A short tactile pulse from the vibration motor.
//
// The Taptic engine is deliberately unused. The feel this app wants is the
// classic iPod click -- the motor's own buzz -- and the feedback generators
// give the opposite of that: a synthetic tap from the actuator, crisp and
// short. So modern hardware gets the same pulse the 3GS does instead of
// something new. AudioServices is the only route to the motor and gives no way
// to choose an actuator, so the motor is driven on every device.
//
// There is one private helper involved: AudioServicesPlaySystemSoundWithVibration
// is absent from the SDK's link stub, so it is resolved with dlsym and a miss
// falls back to the public vibrate sound. Both paths are resolved at runtime
// because the app deploys back to iOS 6 and builds against the iOS 9 SDK.
@interface LTHaptics : NSObject

// Short tap. Returns immediately; safe to call from a touch handler.
+ (void)pulse;

// Same pulse, but only if the user has not turned haptics off for the given
// preference key.
+ (void)pulseIfEnabledForKey:(NSString *)defaultsKey;

// Pre-warm the vibration motor so the first real pulse fires promptly.
// Call when iPod mode is entered or when the app becomes active.
+ (void)prewarm;

// Strength of the pulse. Medium unless the user has changed it. The stored
// value is the raw enum ordinal, so inserting levels in the middle of the enum
// would silently reinterpret anyone's existing choice.
+ (LTHapticStrength)strength;
+ (void)setStrength:(LTHapticStrength)strength;

+ (NSString *)labelForStrength:(LTHapticStrength)strength;
+ (NSString *)currentStrengthLabel;

@end
