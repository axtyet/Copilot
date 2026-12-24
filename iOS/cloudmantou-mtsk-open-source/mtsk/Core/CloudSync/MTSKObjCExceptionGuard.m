#import "MTSKObjCExceptionGuard.h"

static NSErrorDomain const MTSKObjCExceptionErrorDomain = @"com.mantou.mtsk.objc-exception";

@implementation MTSKObjCExceptionGuard

+ (BOOL)execute:(void (NS_NOESCAPE ^)(void))block error:(NSError * _Nullable * _Nullable)error {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (error != NULL) {
            NSMutableDictionary<NSErrorUserInfoKey, id> *userInfo = [NSMutableDictionary dictionary];
            NSString *reason = exception.reason;
            userInfo[NSLocalizedDescriptionKey] = (reason.length > 0) ? reason : exception.name;
            userInfo[@"MTSKObjCExceptionName"] = exception.name;
            *error = [NSError errorWithDomain:MTSKObjCExceptionErrorDomain
                                         code:1
                                     userInfo:userInfo];
        }
        return NO;
    }
}

@end
