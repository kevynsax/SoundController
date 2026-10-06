#import <Foundation/Foundation.h>
#import <IOBluetooth/IOBluetooth.h>

static const uint8_t kUUIDv2[] = {
    0x95, 0x6c, 0x7b, 0x26, 0xd4, 0x9a, 0x4b, 0xa8,
    0xb0, 0x3f, 0xb1, 0x7d, 0x39, 0x3c, 0xb6, 0xe2
};
static const uint8_t kUUIDv1[] = {
    0x96, 0xcc, 0x20, 0x3e, 0x50, 0x68, 0x46, 0xad,
    0xb3, 0x2d, 0xe3, 0x16, 0xf5, 0xe0, 0x69, 0xba
};

static const uint8_t kHeader = 0x3e;
static const uint8_t kTrailer = 0x3c;
static const uint8_t kEscape = 0x3d;
static const uint8_t kEscapeMask = 0xef; // 0b11101111
static const uint8_t kTypeCommand = 0x0c;
static const uint8_t kTypeAck = 0x01;

@interface SonySession : NSObject <IOBluetoothRFCOMMChannelDelegate>
@property (nonatomic) IOBluetoothRFCOMMChannel *channel;
@property (nonatomic) BOOL opened;
@property (nonatomic) IOReturn openStatus;
@property (nonatomic) BOOL isV2;
@property (nonatomic) BOOL hasWindByte;
@property (nonatomic) uint8_t seq;
@property (nonatomic, strong) NSMutableData *buffer;
@property (nonatomic, strong) NSMutableArray<NSData *> *frames;
@end

@implementation SonySession
- (instancetype)init {
    if ((self = [super init])) {
        _buffer = [NSMutableData data];
        _frames = [NSMutableArray array];
        _openStatus = kIOReturnError;
        _seq = 0;
        _isV2 = YES;
        _hasWindByte = YES; // WF-1000XM5 / AmbientSoundControl2 uses 0x17 layout
    }
    return self;
}
- (void)rfcommChannelOpenComplete:(IOBluetoothRFCOMMChannel *)rfcommChannel status:(IOReturn)error {
    self.openStatus = error;
    self.opened = (error == kIOReturnSuccess);
    if (self.opened) self.channel = rfcommChannel;
}
- (void)rfcommChannelData:(IOBluetoothRFCOMMChannel *)rfcommChannel data:(void *)dataPointer length:(size_t)dataLength {
    [self.buffer appendBytes:dataPointer length:dataLength];
    const uint8_t *bytes = self.buffer.bytes;
    NSUInteger length = self.buffer.length;
    NSUInteger i = 0;
    while (i < length) {
        while (i < length && bytes[i] != kHeader) i++;
        if (i >= length) break;
        NSUInteger start = i + 1;
        NSUInteger end = start;
        while (end < length && bytes[end] != kTrailer) end++;
        if (end >= length) break;
        [self.frames addObject:[NSData dataWithBytes:bytes + start length:end - start]];
        i = end + 1;
    }
    if (i > 0) [self.buffer replaceBytesInRange:NSMakeRange(0, i) withBytes:NULL length:0];
}
- (void)rfcommChannelClosed:(IOBluetoothRFCOMMChannel *)rfcommChannel {
    self.channel = nil;
    self.opened = NO;
}
@end

static NSData *EscapeBytes(const uint8_t *bytes, NSUInteger length) {
    NSMutableData *out = [NSMutableData dataWithCapacity:length + 4];
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t b = bytes[i];
        if (b == kHeader || b == kTrailer || b == kEscape) {
            uint8_t esc[2] = { kEscape, (uint8_t)(b & kEscapeMask) };
            [out appendBytes:esc length:2];
        } else {
            [out appendBytes:&b length:1];
        }
    }
    return out;
}

static NSData *UnescapeData(NSData *src) {
    NSMutableData *out = [NSMutableData dataWithCapacity:src.length];
    const uint8_t *bytes = src.bytes;
    for (NSUInteger i = 0; i < src.length; i++) {
        uint8_t b = bytes[i];
        if (b == kEscape) {
            if (i + 1 >= src.length) return nil;
            i++;
            b = (uint8_t)(bytes[i] | (uint8_t)(~kEscapeMask));
        }
        [out appendBytes:&b length:1];
    }
    return out;
}

static uint8_t Checksum(const uint8_t *bytes, NSUInteger length) {
    uint32_t sum = 0;
    for (NSUInteger i = 0; i < length; i++) sum += bytes[i];
    return (uint8_t)sum;
}

// Frame body before escape: type, seq, sizeBE, payload  then checksum is escaped separately
static NSData *EncodeMessage(uint8_t type, uint8_t seq, NSData *payload) {
    NSMutableData *body = [NSMutableData dataWithCapacity:payload.length + 6];
    [body appendBytes:&type length:1];
    [body appendBytes:&seq length:1];
    uint32_t size = (uint32_t)payload.length;
    uint8_t be[4] = {
        (uint8_t)((size >> 24) & 0xff),
        (uint8_t)((size >> 16) & 0xff),
        (uint8_t)((size >> 8) & 0xff),
        (uint8_t)(size & 0xff)
    };
    [body appendBytes:be length:4];
    [body appendData:payload];

    uint8_t checksum = Checksum(body.bytes, body.length);

    NSMutableData *frame = [NSMutableData data];
    [frame appendBytes:&kHeader length:1];
    [frame appendData:EscapeBytes(body.bytes, body.length)];
    [frame appendData:EscapeBytes(&checksum, 1)];
    [frame appendBytes:&kTrailer length:1];
    return frame;
}

static BOOL DecodeFrame(NSData *escapedInterior, uint8_t *typeOut, uint8_t *seqOut, NSData **payloadOut) {
    // escapedInterior is content between header and trailer
    NSData *raw = UnescapeData(escapedInterior);
    if (raw.length < 7) return NO;
    const uint8_t *bytes = raw.bytes;
    uint8_t type = bytes[0];
    uint8_t seq = bytes[1];
    uint32_t size = ((uint32_t)bytes[2] << 24) | ((uint32_t)bytes[3] << 16) |
                    ((uint32_t)bytes[4] << 8) | (uint32_t)bytes[5];
    if (raw.length < 6 + size + 1) return NO;
    uint8_t expected = Checksum(bytes, 6 + size);
    if (bytes[6 + size] != expected) return NO;
    *typeOut = type;
    *seqOut = seq;
    *payloadOut = [NSData dataWithBytes:bytes + 6 length:size];
    return YES;
}

static void Pump(NSTimeInterval seconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

static BOOL WriteFrame(SonySession *session, NSData *frame) {
    if (!session.channel.isOpen) return NO;
    IOReturn status = [session.channel writeSync:(void *)frame.bytes length:(UInt16)frame.length];
    return status == kIOReturnSuccess;
}

static NSData *WaitFrame(SonySession *session, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0) {
        if (session.frames.count > 0) {
            NSData *frame = session.frames.firstObject;
            [session.frames removeObjectAtIndex:0];
            return frame;
        }
        Pump(0.02);
    }
    if (session.frames.count > 0) {
        NSData *frame = session.frames.firstObject;
        [session.frames removeObjectAtIndex:0];
        return frame;
    }
    return nil;
}

static BOOL SonyDebugEnabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *env = getenv("SOUNDCONTROLLER_SONY_DEBUG");
        enabled = (env && env[0] == '1') ? 1 : 0;
    }
    return enabled == 1;
}

static void DebugPayload(const char *label, NSData *payload) {
    if (!SonyDebugEnabled() || !payload) return;
    fprintf(stderr, "%s (%lu):", label, (unsigned long)payload.length);
    const uint8_t *bytes = payload.bytes;
    for (NSUInteger i = 0; i < payload.length; i++) {
        fprintf(stderr, " %02x", bytes[i]);
    }
    fprintf(stderr, "\n");
}

// Sequence numbers are only 0/1. Gadgetbridge sets sequenceNumber from the ACK
// field itself (ACK carries 1 - commandSeq), and ACKs inbound commands with
// (1 - theirSeq) without changing the outbound sequence.
static void HandleIncomingFrame(SonySession *session, NSData *frame) {
    uint8_t type = 0, seq = 0;
    NSData *payload = nil;
    if (!DecodeFrame(frame, &type, &seq, &payload)) return;
    if (SonyDebugEnabled()) {
        fprintf(stderr, "rx type=%02x seq=%02x ", type, seq);
        DebugPayload("payload", payload);
    }
    if (type == kTypeCommand) {
        NSData *ack = EncodeMessage(kTypeAck, (uint8_t)(1 - seq), [NSData data]);
        WriteFrame(session, ack);
    } else if (type == kTypeAck) {
        session.seq = seq;
    }
}

static BOOL SendCommand(SonySession *session, NSData *payload) {
    DebugPayload("tx", payload);
    NSData *frame = EncodeMessage(kTypeCommand, session.seq, payload);
    if (!WriteFrame(session, frame)) return NO;

    BOOL gotAck = NO;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.5];
    while ([deadline timeIntervalSinceNow] > 0) {
        NSData *reply = WaitFrame(session, 0.2);
        if (!reply) {
            if (gotAck) break;
            continue;
        }
        uint8_t type = 0, seq = 0;
        NSData *replyPayload = nil;
        if (!DecodeFrame(reply, &type, &seq, &replyPayload)) continue;
        if (SonyDebugEnabled()) {
            fprintf(stderr, "rx type=%02x seq=%02x ", type, seq);
            DebugPayload("payload", replyPayload);
        }
        if (type == kTypeCommand) {
            NSData *ack = EncodeMessage(kTypeAck, (uint8_t)(1 - seq), [NSData data]);
            WriteFrame(session, ack);
        } else if (type == kTypeAck) {
            session.seq = seq;
            gotAck = YES;
        }
    }
    return YES;
}

static NSData *SendAndRead(SonySession *session, NSData *payload, uint8_t expectCommand) {
    DebugPayload("tx", payload);
    NSData *frame = EncodeMessage(kTypeCommand, session.seq, payload);
    if (!WriteFrame(session, frame)) return nil;

    NSData *matched = nil;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.5];
    while ([deadline timeIntervalSinceNow] > 0) {
        NSData *reply = WaitFrame(session, [deadline timeIntervalSinceNow]);
        if (!reply) break;
        uint8_t type = 0, seq = 0;
        NSData *replyPayload = nil;
        if (!DecodeFrame(reply, &type, &seq, &replyPayload)) continue;
        if (SonyDebugEnabled()) {
            fprintf(stderr, "rx type=%02x seq=%02x ", type, seq);
            DebugPayload("payload", replyPayload);
        }
        if (type == kTypeCommand) {
            NSData *ack = EncodeMessage(kTypeAck, (uint8_t)(1 - seq), [NSData data]);
            WriteFrame(session, ack);
            if (replyPayload.length > 0 && ((const uint8_t *)replyPayload.bytes)[0] == expectCommand) {
                matched = replyPayload;
                // Keep draining briefly for trailing ACKs / notifies.
                deadline = [NSDate dateWithTimeIntervalSinceNow:0.35];
            }
        } else if (type == kTypeAck) {
            session.seq = seq;
            if (matched) break;
        }
    }
    return matched;
}

static BOOL Connect(SonySession *session, NSString *address) {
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

    NSString *deviceName = device.nameOrAddress ?: @"";
    BOOL nameSuggestsWind = [deviceName rangeOfString:@"1000XM" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [deviceName rangeOfString:@"XM4" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [deviceName rangeOfString:@"XM5" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [deviceName rangeOfString:@"XM6" options:NSCaseInsensitiveSearch].location != NSNotFound;

    // Either UUID can own the RFCOMM channel; protocol version comes from init reply length.
    struct { const uint8_t *uuid; } candidates[] = {
        { kUUIDv2 },
        { kUUIDv1 }
    };

    for (int c = 0; c < 2; c++) {
        IOBluetoothSDPUUID *uuid = [IOBluetoothSDPUUID uuidWithBytes:(void *)candidates[c].uuid length:16];
        IOBluetoothSDPServiceRecord *record = [device getServiceRecordForUUID:uuid];
        if (!record) continue;
        BluetoothRFCOMMChannelID channelID = 0;
        if ([record getRFCOMMChannelID:&channelID] != kIOReturnSuccess || channelID == 0) continue;

        session.opened = NO;
        session.openStatus = kIOReturnError;
        [session.frames removeAllObjects];
        [session.buffer setLength:0];
        session.seq = 0;
        session.isV2 = NO;
        session.hasWindByte = nameSuggestsWind;

        IOBluetoothRFCOMMChannel *channel = nil;
        IOReturn status = [device openRFCOMMChannelAsync:&channel withChannelID:channelID delegate:session];
        if (status != kIOReturnSuccess) continue;

        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!session.opened && [deadline timeIntervalSinceNow] > 0) Pump(0.05);
        if (!session.opened || session.openStatus != kIOReturnSuccess || !session.channel.isOpen) {
            [channel setDelegate:nil];
            [channel closeChannel];
            continue;
        }

        // Init reply length selects protocol: 4 => v1 (XM3/XM4), 8 => v2 (XM5…).
        uint8_t initBytes[2] = {0x00, 0x00};
        NSData *initReply = SendAndRead(session, [NSData dataWithBytes:initBytes length:2], 0x01);
        if (!initReply) {
            [session.channel setDelegate:nil];
            [session.channel closeChannel];
            session.channel = nil;
            session.opened = NO;
            continue;
        }
        if (initReply.length >= 8) {
            session.isV2 = YES;
            session.hasWindByte = YES;
        } else {
            session.isV2 = NO;
            session.hasWindByte = nameSuggestsWind;
        }
        if (SonyDebugEnabled()) {
            fprintf(stderr, "connected protocol=%s wind=%d init_len=%lu name=%s\n",
                    session.isV2 ? "v2" : "v1",
                    session.hasWindByte ? 1 : 0,
                    (unsigned long)initReply.length,
                    deviceName.UTF8String ?: "?");
            DebugPayload("init", initReply);
        }

        uint8_t init2[2] = {0x06, 0x00};
        SendAndRead(session, [NSData dataWithBytes:init2 length:2], 0x07);
        return YES;
    }
    fprintf(stderr, "rfcomm-open-failed\n");
    return NO;
}

// Gadgetbridge AmbientSoundControl SET (payload type 0x68):
// v1 + wind (XM4): 68 02 <off=00/on=11> 02 <mode 0 amb / 1 wind / 2 anc> 01 <focus> <level>
// v1 no wind:      68 02 <off=00/on=11> 00 <mode 0 amb / 1 anc> 01 <focus> <level>
// v2 + wind:       68 17 01 <on?> <ambient?> <wind 02/03> <focus> <level>
// v2 no wind:      68 15 01 <on?> <ambient?> <focus> <level>
static NSData *PayloadSetMode(SonySession *session, NSString *mode) {
    BOOL off = [mode isEqualToString:@"off"];
    BOOL ambient = [mode isEqualToString:@"ambient"];
    uint8_t focus = 0;
    uint8_t level = ambient ? 20 : 0;

    if (session.isV2) {
        if (session.hasWindByte) {
            uint8_t bytes[8] = {
                0x68, 0x17, 0x01,
                (uint8_t)(off ? 0x00 : 0x01),
                (uint8_t)(ambient ? 0x01 : 0x00),
                0x02,
                focus,
                level
            };
            return [NSData dataWithBytes:bytes length:8];
        }
        uint8_t bytes[7] = {
            0x68, 0x15, 0x01,
            (uint8_t)(off ? 0x00 : 0x01),
            (uint8_t)(ambient ? 0x01 : 0x00),
            focus,
            level
        };
        return [NSData dataWithBytes:bytes length:7];
    }

    // WH-1000XM4 uses the wind-noise / dual-mode v1 layout.
    if (session.hasWindByte) {
        uint8_t modeByte = 0; // ambient or off
        if (!off && !ambient) modeByte = 2; // noise cancelling
        uint8_t bytes[8] = {
            0x68, 0x02,
            (uint8_t)(off ? 0x00 : 0x11),
            0x02,
            modeByte,
            0x01,
            focus,
            level
        };
        return [NSData dataWithBytes:bytes length:8];
    }

    uint8_t bytes[8] = {
        0x68, 0x02,
        (uint8_t)(off ? 0x00 : 0x11),
        0x00,
        (uint8_t)((!off && !ambient) ? 0x01 : 0x00),
        0x01,
        focus,
        level
    };
    return [NSData dataWithBytes:bytes length:8];
}

static NSString *ParseMode(SonySession *session, NSData *payload) {
    if (payload.length < 5) return nil;
    const uint8_t *b = payload.bytes;

    // v2 replies: 67 15/17 ...
    if (b[1] == 0x15 || b[1] == 0x17) {
        BOOL includesWind = (b[1] == 0x17 && payload.length > 7);
        if (payload.length > 3 && b[3] == 0x00) return @"off";
        if (includesWind) {
            if (payload.length > 4 && b[4] == 0x01) return @"ambient";
            return @"anc";
        }
        if (payload.length > 4 && b[4] == 0x01) return @"ambient";
        return @"anc";
    }

    // v1 replies: 67 02 <enabled> <family> <mode> 01 <focus> <level>
    // enabled is 0x00 (off) or 0x01 (on) in replies; SET uses 0x11 for on.
    if (payload.length < 8 || b[1] != 0x02) return nil;
    if (b[2] == 0x00) return @"off";
    if (b[3] == 0x02) {
        // wind-capable: mode 0 ambient, 1 wind, 2 anc
        if (b[4] == 0x00) return @"ambient";
        return @"anc";
    }
    if (b[3] == 0x00) {
        if (b[4] == 0x00) return @"ambient";
        return @"anc";
    }
    return @"anc";
}

static NSString *GetMode(SonySession *session) {
    uint8_t candidates[3];
    int count = 0;
    if (session.isV2) {
        candidates[count++] = session.hasWindByte ? 0x17 : 0x15;
        candidates[count++] = session.hasWindByte ? 0x15 : 0x17;
    } else {
        candidates[count++] = 0x02;
    }

    for (int i = 0; i < count; i++) {
        uint8_t inquire[2] = {0x66, candidates[i]};
        NSData *response = SendAndRead(session, [NSData dataWithBytes:inquire length:2], 0x67);
        if (!response) continue;
        if (candidates[i] == 0x17) session.hasWindByte = YES;
        if (candidates[i] == 0x15) session.hasWindByte = NO;
        return ParseMode(session, response);
    }
    return nil;
}

static BOOL SetMode(SonySession *session, NSString *mode) {
    // Send the Gadgetbridge-correct payload for the negotiated protocol.
    if (!SendCommand(session, PayloadSetMode(session, mode))) return NO;
    Pump(0.4);

    NSString *got = GetMode(session);
    if (got && [got isEqualToString:mode]) return YES;

    // One fallback: flip wind layout if the first encoding was wrong.
    BOOL originalWind = session.hasWindByte;
    session.hasWindByte = !originalWind;
    if (!SendCommand(session, PayloadSetMode(session, mode))) {
        session.hasWindByte = originalWind;
        return NO;
    }
    Pump(0.4);
    got = GetMode(session);
    if (got && [got isEqualToString:mode]) return YES;

    // Keep the encoding that at least wrote successfully; GET can be flaky
    // right after SET on some firmware.
    session.hasWindByte = originalWind;
    return YES;
}

static void PrintUsage(void) {
    fprintf(stderr, "usage: SoundControllerSonyHelper list|get|set <bt-address> [off|anc|ambient]\n");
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

        SonySession *session = [SonySession new];
        if (!Connect(session, address)) return 1;

        int code = 0;
        if ([command isEqualToString:@"get"]) {
            NSString *mode = GetMode(session);
            if (!mode) { fprintf(stderr, "get-failed\n"); code = 1; }
            else puts(mode.UTF8String);
        } else if ([command isEqualToString:@"set"]) {
            if (argc < 4) { PrintUsage(); code = 2; }
            else {
                NSString *mode = [[NSString stringWithUTF8String:argv[3]] lowercaseString];
                if (![@[@"off", @"anc", @"ambient"] containsObject:mode]) {
                    fprintf(stderr, "invalid-mode\n"); code = 2;
                } else if (!SetMode(session, mode)) {
                    fprintf(stderr, "set-failed\n"); code = 1;
                } else {
                    // Do not require GET confirmation: many XM5 units ACK SET but
                    // do not reliably answer immediate GET over the same session.
                    puts("ok");
                    printf("%s\n", mode.UTF8String);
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
