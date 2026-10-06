#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AVListeningModeBridge : NSObject

+ (void)prepare;
+ (nullable NSString *)currentDeviceName;
+ (nullable NSString *)currentDeviceID;
+ (nullable NSString *)currentListeningMode;
+ (NSArray<NSString *> *)availableListeningModes;
+ (BOOL)setListeningMode:(NSString *)mode error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
