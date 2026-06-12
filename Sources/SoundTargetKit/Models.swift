import Foundation
import AppKit
import CoreAudio

/// An application (possibly backed by several audio processes, e.g. browser helpers).
struct AudioApp: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let icon: NSImage?
    let processObjectIDs: [AudioObjectID]

    var id: String { bundleID }

    static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        lhs.bundleID == rhs.bundleID
            && lhs.processObjectIDs == rhs.processObjectIDs
            && lhs.name == rhs.name
    }
}

/// A physical (or virtual) output device.
struct OutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32?
    let isDefault: Bool

    /// SF Symbol matching the hardware kind, like the system sound widget.
    var symbolName: String {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth,
             kAudioDeviceTransportTypeBluetoothLE:
            // In-ear devices get the earbuds glyph (Sony WF series,
            // AirPods, anything with "bud" in the name).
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
