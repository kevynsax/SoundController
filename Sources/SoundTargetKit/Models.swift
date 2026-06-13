import Foundation
import AppKit
import CoreAudio

struct AudioApp: Identifiable, Equatable {
    let id: String
    let bundleID: String
    let name: String
    let icon: NSImage?
    let processObjectIDs: [AudioObjectID]

    static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        lhs.id == rhs.id
            && lhs.processObjectIDs == rhs.processObjectIDs
            && lhs.name == rhs.name
    }
}

struct OutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32?
    let isDefault: Bool

    var symbolName: String {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth,
             kAudioDeviceTransportTypeBluetoothLE:
            let lowered = name.lowercased()
            if lowered.contains("bud") || lowered.contains("wf-") || lowered.contains("airpods") {
                return "earbuds"
            }
            return "headphones"
        case kAudioDeviceTransportTypeBuiltIn:     return "laptopcomputer"
        case kAudioDeviceTransportTypeDisplayPort,
             kAudioDeviceTransportTypeHDMI:        return "display"
        case kAudioDeviceTransportTypeAirPlay:     return "airplayaudio"
        case kAudioDeviceTransportTypeUSB:         return "cable.connector"
        case kAudioDeviceTransportTypeVirtual:     return "waveform"
        case kAudioDeviceTransportTypeAggregate:   return "square.stack.3d.down.forward"
        default:                                   return "speaker.wave.2"
        }
    }
}
