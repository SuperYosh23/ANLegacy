#import "S6Keychain.h"
#import "S6Common.h"
#import <Security/Security.h>

static NSString * const S6KeychainService = @"com.samcejko.sixify";

@implementation S6Keychain

+ (NSMutableDictionary *)queryForKey:(NSString *)key
{
    return [@{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
               (__bridge id)kSecAttrService: S6KeychainService,
               (__bridge id)kSecAttrAccount: key ?: @"" } mutableCopy];
}

+ (NSString *)stringForKey:(NSString *)key
{
    NSMutableDictionary *q = [self queryForKey:key];
    q[(__bridge id)kSecReturnData] = (__bridge id)kCFBooleanTrue;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &result) == errSecSuccess && result) {
        NSData *data = (__bridge_transfer NSData *)result;
        return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    }
    NSMutableDictionary *qOld = [@{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                                    (__bridge id)kSecAttrService: @"com.samcejko.spot6",
                                    (__bridge id)kSecAttrAccount: key ?: @"" } mutableCopy];
    qOld[(__bridge id)kSecReturnData] = (__bridge id)kCFBooleanTrue;
    qOld[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef oldResult = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)qOld, &oldResult) == errSecSuccess && oldResult) {
        NSData *data = (__bridge_transfer NSData *)oldResult;
        NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (s.length) {
            [self setString:s forKey:key];
            return s;
        }
    }
    NSString *fallback = [[NSUserDefaults standardUserDefaults] stringForKey:[@"kc." stringByAppendingString:key]];
    return fallback;
}

+ (void)setString:(NSString *)value forKey:(NSString *)key
{
    NSMutableDictionary *q = [self queryForKey:key];
    SecItemDelete((__bridge CFDictionaryRef)q);
    if (!value.length) {
        NSMutableDictionary *legacy = [self queryForKey:key];
        legacy[(__bridge id)kSecAttrService] = @"com.samcejko.spot6";
        SecItemDelete((__bridge CFDictionaryRef)legacy);
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:[@"kc." stringByAppendingString:key]];
        return;
    }
    q[(__bridge id)kSecValueData] = [value dataUsingEncoding:NSUTF8StringEncoding];
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)q, NULL);
    if (status == errSecSuccess) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:[@"kc." stringByAppendingString:key]];
    } else {
        [[NSUserDefaults standardUserDefaults] setObject:value forKey:[@"kc." stringByAppendingString:key]];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
}

@end
