#import "AVListeningModeBridge.h"

#import <objc/runtime.h>
#import <objc/message.h>

static Class AVOutputContextClass(void) {
    return NSClassFromString(@"AVOutputContext");
}

static id sharedSystemAudioContext(void) {
    Class cls = AVOutputContextClass();
    if (!cls) { return nil; }
    SEL sel = NSSelectorFromString(@"sharedSystemAudioContext");
    if (![cls respondsToSelector:sel]) { return nil; }
    return ((id (*)(id, SEL))objc_msgSend)(cls, sel);
}

static id currentOutputDevice(void) {
    id context = sharedSystemAudioContext();
    if (!context) { return nil; }

    NSArray *devices = nil;
    @try {
        devices = [context valueForKey:@"outputDevices"];
    } @catch (__unused NSException *e) {}

    if ([devices isKindOfClass:[NSArray class]] && devices.count > 0) {
        return devices.firstObject;
    }

    @try {
        return [context valueForKey:@"outputDevice"];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

@implementation AVListeningModeBridge

+ (void)prepare {
    (void)sharedSystemAudioContext();
}

+ (NSString *)currentDeviceName {
    id device = currentOutputDevice();
    if (!device) { return nil; }
    @try {
        return [[device valueForKey:@"name"] copy];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

+ (NSString *)currentDeviceID {
    id device = currentOutputDevice();
    if (!device) { return nil; }
    @try {
        id value = [device valueForKey:@"deviceID"];
        if (!value) {
            value = [device valueForKey:@"ID"];
        }
        return [value copy];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

+ (NSString *)currentListeningMode {
    id device = currentOutputDevice();
    if (!device) { return nil; }
    @try {
        return [[device valueForKey:@"currentBluetoothListeningMode"] copy];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

+ (NSArray<NSString *> *)availableListeningModes {
    id device = currentOutputDevice();
    if (!device) { return @[]; }
    @try {
        NSArray *modes = [device valueForKey:@"availableBluetoothListeningModes"];
        if ([modes isKindOfClass:[NSArray class]]) {
            return [modes copy];
        }
    } @catch (__unused NSException *e) {}
    return @[];
}

+ (BOOL)setListeningMode:(NSString *)mode error:(NSError * _Nullable * _Nullable)error {
    id device = currentOutputDevice();
    if (!device || mode.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"SoundController.ANC"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"No output device supports noise control."}];
        }
        return NO;
    }

    SEL sel = NSSelectorFromString(@"setCurrentBluetoothListeningMode:error:");
    if (![device respondsToSelector:sel]) {
        if (error) {
            *error = [NSError errorWithDomain:@"SoundController.ANC"
                                         code:2
                                     userInfo:@{NSLocalizedDescriptionKey: @"Listening mode is not supported on this device."}];
        }
        return NO;
    }

    NSError * __autoreleasing localError = nil;
    BOOL ok = ((BOOL (*)(id, SEL, id, NSError * __autoreleasing *))objc_msgSend)(device, sel, mode, &localError);
    if (!ok && error) {
        *error = localError ?: [NSError errorWithDomain:@"SoundController.ANC"
                                                   code:3
                                               userInfo:@{NSLocalizedDescriptionKey: @"Could not change noise control mode."}];
    }
    return ok;
}

@end
