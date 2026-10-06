#import <Foundation/Foundation.h>
#import <IOBluetooth/IOBluetooth.h>

static const uint8_t kBoseBMAPUUID[] = {
    0x00, 0x00, 0x00, 0x00, 0xde, 0xca, 0xfa, 0xde,
    0xde, 0xca, 0xde, 0xaf, 0xde, 0xca, 0xca, 0xff
};
static const uint8_t kSerialPortUUID[] = { 0x11, 0x01 };

@interface BoseSession : NSObject <IOBluetoothRFCOMMChannelDelegate>
@property (nonatomic) IOBluetoothRFCOMMChannel *channel;
@property (nonatomic) BOOL openFinished;
@property (nonatomic) IOReturn openStatus;
@property (nonatomic, strong) NSMutableData *buffer;
@property (nonatomic, strong) NSMutableArray<NSData *> *packets;
@end

@implementation BoseSession
- (instancetype)init {
    if ((self = [super init])) {
        _openStatus = kIOReturnError;
        _buffer = [NSMutableData data];
        _packets = [NSMutableArray array];
    }
    return self;
}

- (void)rfcommChannelOpenComplete:(IOBluetoothRFCOMMChannel *)channel status:(IOReturn)error {
    self.channel = channel;
    self.openStatus = error;
    self.openFinished = YES;
}

- (void)rfcommChannelData:(IOBluetoothRFCOMMChannel *)channel
                     data:(void *)dataPointer
                   length:(size_t)dataLength {
    [self.buffer appendBytes:dataPointer length:dataLength];
    while (self.buffer.length >= 4) {
        const uint8_t *bytes = self.buffer.bytes;
        NSUInteger packetLength = 4 + bytes[3];
        if (self.buffer.length < packetLength) { break; }
        [self.packets addObject:[self.buffer subdataWithRange:NSMakeRange(0, packetLength)]];
        [self.buffer replaceBytesInRange:NSMakeRange(0, packetLength) withBytes:NULL length:0];
    }
}

- (void)rfcommChannelClosed:(IOBluetoothRFCOMMChannel *)channel {
    self.channel = nil;
}
@end

static void Pump(NSTimeInterval seconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

static BluetoothRFCOMMChannelID ChannelForUUID(IOBluetoothDevice *device,
                                                const uint8_t *bytes,
                                                NSUInteger length) {
    IOBluetoothSDPUUID *uuid = [IOBluetoothSDPUUID uuidWithBytes:(void *)bytes length:(UInt32)length];
    IOBluetoothSDPServiceRecord *record = [device getServiceRecordForUUID:uuid];
    BluetoothRFCOMMChannelID channelID = 0;
    if (record && [record getRFCOMMChannelID:&channelID] == kIOReturnSuccess) {
        return channelID;
    }
    return 0;
}

static BOOL Connect(BoseSession *session, NSString *address) {
    IOBluetoothDevice *device = [IOBluetoothDevice deviceWithAddressString:address];
    if (!device) {
        fprintf(stderr, "device-not-found\n");
        return NO;
    }
    if (!device.isConnected) {
        IOReturn status = [device openConnection];
        if (status != kIOReturnSuccess) {
            fprintf(stderr, "bt-connect-failed-0x%x\n", status);
            return NO;
        }
    }

    [device performSelector:@selector(getServices)];
    Pump(0.5);

    // NC 700 and QC35 expose the control protocol on the standard SPP
    // record. Newer Bose hardware usually exposes BMAP on its own UUID.
    BluetoothRFCOMMChannelID candidates[2] = {
        ChannelForUUID(device, kSerialPortUUID, sizeof(kSerialPortUUID)),
        ChannelForUUID(device, kBoseBMAPUUID, sizeof(kBoseBMAPUUID))
    };

    for (NSUInteger i = 0; i < 2; i++) {
        BluetoothRFCOMMChannelID channelID = candidates[i];
        if (channelID == 0 || (i == 1 && candidates[0] == channelID)) { continue; }

        session.openFinished = NO;
        session.openStatus = kIOReturnError;
        [session.buffer setLength:0];
        [session.packets removeAllObjects];

        IOBluetoothRFCOMMChannel *channel = nil;
        IOReturn status = [device openRFCOMMChannelAsync:&channel
                                           withChannelID:channelID
                                                delegate:session];
        if (status != kIOReturnSuccess) { continue; }

        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!session.openFinished && [deadline timeIntervalSinceNow] > 0) { Pump(0.02); }
        if (session.openStatus == kIOReturnSuccess && session.channel.isOpen) {
            return YES;
        }
        [channel setDelegate:nil];
        [channel closeChannel];
    }

    fprintf(stderr, "rfcomm-open-failed\n");
    return NO;
}

static NSData *WaitForPacket(BoseSession *session, uint8_t block, uint8_t function,
                             NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0) {
        for (NSUInteger i = 0; i < session.packets.count; i++) {
            NSData *packet = session.packets[i];
            const uint8_t *bytes = packet.bytes;
            if (packet.length >= 4 && bytes[0] == block && bytes[1] == function) {
                [session.packets removeObjectAtIndex:i];
                return packet;
            }
        }
        Pump(0.02);
    }
    return nil;
}

static BOOL WriteBytes(BoseSession *session, const uint8_t *bytes, NSUInteger length) {
    if (!session.channel.isOpen || length > UINT16_MAX) { return NO; }
    return [session.channel writeSync:(void *)bytes length:(UInt16)length] == kIOReturnSuccess;
}

static NSString *GetNC700Mode(BoseSession *session) {
    const uint8_t request[] = { 0x01, 0x05, 0x01, 0x00 };
    if (!WriteBytes(session, request, sizeof(request))) { return nil; }
    NSData *response = WaitForPacket(session, 0x01, 0x05, 1.5);
    if (response.length < 7) { return nil; }
    const uint8_t *bytes = response.bytes;
    if (bytes[2] != 0x03 || bytes[3] < 3 || bytes[4] != 0x0b) { return nil; }
    if (bytes[6] == 0) { return @"off"; }
    return bytes[5] <= 2 ? @"anc" : @"ambient";
}

static BOOL SetNC700Mode(BoseSession *session, NSString *mode) {
    uint8_t invertedLevel = 0;
    uint8_t enabled = 1;
    if ([mode isEqualToString:@"off"]) {
        enabled = 0;
    } else if ([mode isEqualToString:@"ambient"]) {
        invertedLevel = 10;
    } else if (![mode isEqualToString:@"anc"]) {
        return NO;
    }

    const uint8_t packet[] = { 0x01, 0x05, 0x02, 0x02, invertedLevel, enabled };
    // Bose resets the level when noise control is enabled. Repeating the write
    // also mirrors the official clients and makes mode changes more reliable.
    for (int i = 0; i < 3; i++) {
        if (!WriteBytes(session, packet, sizeof(packet))) { return NO; }
        Pump(0.25);
    }
    NSString *current = GetNC700Mode(session);
    return current == nil || [current isEqualToString:mode];
}

static void PrintUsage(void) {
    fprintf(stderr, "usage: SoundControllerBoseHelper list|get|set <bt-address> [off|anc|ambient]\n");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 3) { PrintUsage(); return 2; }
        NSString *command = [NSString stringWithUTF8String:argv[1]];
        NSString *address = [[NSString stringWithUTF8String:argv[2]] lowercaseString];

        if ([command isEqualToString:@"list"]) {
            puts("off"); puts("anc"); puts("ambient");
            return 0;
        }

        BoseSession *session = [BoseSession new];
        if (!Connect(session, address)) { return 1; }

        int code = 0;
        if ([command isEqualToString:@"get"]) {
            NSString *mode = GetNC700Mode(session);
            if (!mode) { fprintf(stderr, "get-failed\n"); code = 1; }
            else { puts(mode.UTF8String); }
        } else if ([command isEqualToString:@"set"]) {
            if (argc < 4) {
                PrintUsage();
                code = 2;
            } else {
                NSString *mode = [[NSString stringWithUTF8String:argv[3]] lowercaseString];
                if (![@[@"off", @"anc", @"ambient"] containsObject:mode]) {
                    fprintf(stderr, "invalid-mode\n");
                    code = 2;
                } else if (!SetNC700Mode(session, mode)) {
                    fprintf(stderr, "set-failed\n");
                    code = 1;
                } else {
                    puts("ok");
                    puts(mode.UTF8String);
                }
            }
        } else {
            PrintUsage();
            code = 2;
        }

        [session.channel setDelegate:nil];
        [session.channel closeChannel];
        Pump(0.1);
        return code;
    }
}
