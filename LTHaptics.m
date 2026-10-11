#import "LTHaptics.h"
#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <dlfcn.h>

typedef void (*LTVibrationFn)(SystemSoundID, void *, NSDictionary *);

// ---------------------------------------------------------------------------
// Vibration motor, on every device
// ---------------------------------------------------------------------------
// AudioServices has no public way to time or scale the motor, but the
// long-standing private helper AudioServicesPlaySystemSoundWithVibration does:
// it takes a VibePattern of (vibrate?, milliseconds) pairs plus an Intensity.
// It is absent from the SDK's link stub, so it is resolved at runtime and
// simply no-ops when missing; the public vibrate sound is the fallback.
//
// The Taptic engine is not an option here. It produces a synthetic actuator tap,
// which is a different sensation from the motor buzz, and the motor is what the
// rest of the app's feedback is tuned around. The private _UITapticEngine work
// that used to live in this file has been removed for that reason.

static NSString *const kLTHapticStrengthKey = @"LTHapticStrength";

static LTVibrationFn LTResolveVibrationFn(void) {
    static LTVibrationFn vibeFn = NULL;
    static BOOL resolved = NO;
    if (!resolved) {
        vibeFn = (LTVibrationFn)dlsym(RTLD_DEFAULT, "AudioServicesPlaySystemSoundWithVibration");
        resolved = YES;
    }
    return vibeFn;
}

// Length is the lever that reliably changes the feel: the private Intensity key
// is honoured unevenly across hardware, and an old ERM motor has no intensity
// control at all. Duration alone carries most of the scale, with intensity
// softening the quiet end on top of shorter pulses.
//
// The durations are a geometric ramp rather than even steps, because perceived
// motor strength is not linear in duration. The bottom of the ramp sits below
// what the motor can actually deliver: a 2ms pulse is at the edge of the ERM's
// spin-up, so the two lowest levels are close together on real hardware and
// mostly serve to mean "as faint as this goes" rather than being reliably
// distinguishable. At the top, 30ms is long enough to read as a buzz rather than
// a tick, which is the point of having Very/Extremely High at all.
static NSInteger LTMotorDurationForStrength(LTHapticStrength strength) {
    switch (strength) {
        case LTHapticStrengthExtremelyLow: return 2;
        case LTHapticStrengthVeryLow: return 4;
        case LTHapticStrengthLow: return 7;
        case LTHapticStrengthHigh: return 16;
        case LTHapticStrengthVeryHigh: return 22;
        case LTHapticStrengthExtremelyHigh: return 30;
        default: return 10;
    }
}

static CGFloat LTMotorIntensityForStrength(LTHapticStrength strength) {
    switch (strength) {
        case LTHapticStrengthExtremelyLow: return 0.2f;
        case LTHapticStrengthVeryLow: return 0.35f;
        case LTHapticStrengthLow: return 0.6f;
        default: return 1.0f;
    }
}

static void LTMotorPulse(void) {
    LTHapticStrength strength = [LTHaptics strength];
    NSInteger duration = LTMotorDurationForStrength(strength);
    CGFloat intensity = LTMotorIntensityForStrength(strength);

    LTVibrationFn vibeFn = LTResolveVibrationFn();
    if (vibeFn) {
        NSMutableDictionary *vibe = [NSMutableDictionary dictionary];
        [vibe setObject:[NSArray arrayWithObjects:
                         [NSNumber numberWithBool:NO], [NSNumber numberWithInt:0],
                         [NSNumber numberWithBool:YES], [NSNumber numberWithInt:duration], nil]
                  forKey:@"VibePattern"];
        [vibe setObject:[NSNumber numberWithDouble:intensity] forKey:@"Intensity"];
        vibeFn(kSystemSoundID_Vibrate, NULL, vibe);
        return;
    }

    // No private helper: the public sound is a fixed-length buzz, so strength
    // only affects it in that it cannot. Still better than silence.
    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);
}

@implementation LTHaptics

+ (LTHapticStrength)strength {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // An absent key reads back as 0, which is ExtremelyLow, so presence has to be
    // checked explicitly or every fresh install would start at the wrong end of
    // the scale.
    if ([defaults objectForKey:kLTHapticStrengthKey] == nil) return LTHapticStrengthMedium;
    NSInteger raw = [defaults integerForKey:kLTHapticStrengthKey];
    if (raw < LTHapticStrengthExtremelyLow || raw >= LTHapticStrengthCount) return LTHapticStrengthMedium;
    return (LTHapticStrength)raw;
}

+ (void)setStrength:(LTHapticStrength)strength {
    if (strength < LTHapticStrengthExtremelyLow || strength >= LTHapticStrengthCount) return;
    [[NSUserDefaults standardUserDefaults] setInteger:strength forKey:kLTHapticStrengthKey];
}

+ (NSString *)labelForStrength:(LTHapticStrength)strength {
    switch (strength) {
        case LTHapticStrengthExtremelyLow: return @"Extremely Low";
        case LTHapticStrengthVeryLow: return @"Very Low";
        case LTHapticStrengthLow: return @"Low";
        case LTHapticStrengthHigh: return @"High";
        case LTHapticStrengthVeryHigh: return @"Very High";
        case LTHapticStrengthExtremelyHigh: return @"Extremely High";
        default: return @"Medium";
    }
}

+ (NSString *)currentStrengthLabel {
    return [self labelForStrength:[self strength]];
}

+ (void)pulse {
    LTMotorPulse();
}

+ (void)pulseIfEnabledForKey:(NSString *)defaultsKey {
    if (!defaultsKey.length) { [self pulse]; return; }
    if (![[NSUserDefaults standardUserDefaults] boolForKey:defaultsKey]) return;
    [self pulse];
}

// Pre-warm the vibration motor so the first real pulse fires promptly.
// Call when iPod mode is entered or when the app becomes active.
+ (void)prewarm {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Fire the smallest possible pattern to spin up the motor.
        LTVibrationFn vibeFn = LTResolveVibrationFn();
        if (vibeFn) {
            NSMutableDictionary *vibe = [NSMutableDictionary dictionary];
            [vibe setObject:[NSArray arrayWithObjects:
                             [NSNumber numberWithBool:NO], [NSNumber numberWithInt:0],
                             [NSNumber numberWithBool:YES], [NSNumber numberWithInt:1], nil]
                     forKey:@"VibePattern"];
            [vibe setObject:[NSNumber numberWithDouble:0.1f] forKey:@"Intensity"];
            vibeFn(kSystemSoundID_Vibrate, NULL, vibe);
        }
    });
}

@end
