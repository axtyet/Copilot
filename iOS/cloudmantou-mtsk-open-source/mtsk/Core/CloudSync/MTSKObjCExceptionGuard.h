#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MTSKObjCExceptionGuard : NSObject

/// Executes `block` inside an Objective-C `@try / @catch` block so an uncaught
/// `NSException` (for example from CloudKit when the signed binary lacks
/// CloudKit entitlements) is surfaced as a Swift-catchable `NSError` instead of
/// aborting the process.
+ (BOOL)execute:(void (NS_NOESCAPE ^)(void))block error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
