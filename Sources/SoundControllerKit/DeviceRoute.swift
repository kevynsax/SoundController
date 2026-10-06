import Foundation
import CoreAudio
import os

final class DeviceRoute {

    struct AppAssignment: Equatable {
        let bundleID: String
        let processObjectIDs: [AudioObjectID]
    }

    let outputDeviceUIDs: [String]
    let assignments: [AppAssignment]

    private var tapIDs: [AudioObjectID] = []
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "soundcontroller.deviceroute", qos: .userInteractive)

    private let volumeBox: VolumeBox

    init(outputDeviceUIDs: [String], assignments: [AppAssignment], volume: Float) {
        self.outputDeviceUIDs = outputDeviceUIDs
        self.assignments = assignments
        self.volumeBox = VolumeBox(volume)
    }

    var volume: Float {
        get { volumeBox.value }
        set { volumeBox.value = newValue }
    }

    func matches(_ other: [AppAssignment]) -> Bool {
        let lhs = assignments.sorted { $0.bundleID < $1.bundleID }
        let rhs = other.sorted { $0.bundleID < $1.bundleID }
        return lhs == rhs
    }

    func start() throws {
        var tapDictionaries: [[String: Any]] = []
        for assignment in assignments {
            let tapDescription = CATapDescription(stereoMixdownOfProcesses: assignment.processObjectIDs)
            tapDescription.name = "SoundController tap (\(assignment.bundleID))"
            tapDescription.muteBehavior = .mutedWhenTapped
            tapDescription.isPrivate = true
            tapDescription.isExclusive = false

            var tapID = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateProcessTap(tapDescription, &tapID)
            guard status == noErr, tapID != kAudioObjectUnknown else {
                cleanupTaps()
                throw RouteError("Failed to create process tap for \(assignment.bundleID) "
                    + "(status \(status)). Check System Audio Recording permission.")
            }
            tapIDs.append(tapID)
            tapDictionaries.append([
                kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: 1
            ])
        }

        guard let mainUID = outputDeviceUIDs.first else {
            cleanupTaps()
            throw RouteError("Route has no output device.")
        }
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SoundController route",
            kAudioAggregateDeviceUIDKey: "soundcontroller-\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: mainUID,
            kAudioAggregateDeviceSubDeviceListKey: outputDeviceUIDs.map {
                [
                    kAudioSubDeviceUIDKey: $0,
                    kAudioSubDeviceDriftCompensationKey: 1
                ]
            },
            kAudioAggregateDeviceTapListKey: tapDictionaries,
            kAudioAggregateDeviceTapAutoStartKey: true
        ]

        var status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != kAudioObjectUnknown else {
            cleanupTaps()
            throw RouteError("Failed to create aggregate device (status \(status)).")
        }

        let box = volumeBox
        status = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) {
            _, inInputData, _, outOutputData, _ in
            Self.render(input: inInputData, output: outOutputData, gain: box.value)
        }
        guard status == noErr, ioProcID != nil else {
            cleanupAggregate()
            cleanupTaps()
            throw RouteError("Failed to create IO proc (status \(status)).")
        }

        status = AudioDeviceStart(aggregateID, ioProcID)
        guard status == noErr else {
            stop()
            if status == kAudioDevicePermissionsError {
                throw RouteError(
                    "System Audio Recording access was denied. Launch Sound Controller as an app "
                    + "and allow it in System Settings → Privacy & Security → "
                    + "Screen & System Audio Recording."
                )
            }
            throw RouteError("Failed to start audio device (status \(status)).")
        }
    }

    func stop() {
        if let procID = ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        ioProcID = nil
        cleanupAggregate()
        cleanupTaps()
    }

    deinit { stop() }

    private func cleanupAggregate() {
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
    }

    private func cleanupTaps() {
        for tapID in tapIDs {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapIDs.removeAll()
    }

    private static func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        gain: Float
    ) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)

        for outBuffer in outList {
            if let data = outBuffer.mData {
                memset(data, 0, Int(outBuffer.mDataByteSize))
            }
        }

        for inBuffer in inList {
            guard let inData = inBuffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let inChannels = max(Int(inBuffer.mNumberChannels), 1)
            let inFrames = Int(inBuffer.mDataByteSize) / (MemoryLayout<Float32>.size * inChannels)

            for outBuffer in outList {
                guard let outData = outBuffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
                let outChannels = max(Int(outBuffer.mNumberChannels), 1)
                let outFrames = Int(outBuffer.mDataByteSize) / (MemoryLayout<Float32>.size * outChannels)
                let frames = min(inFrames, outFrames)

                for frame in 0..<frames {
                    for channel in 0..<outChannels {
                        let sourceChannel = min(channel, inChannels - 1)
                        outData[frame * outChannels + channel] +=
                            inData[frame * inChannels + sourceChannel] * gain
                    }
                }
            }
        }
    }
}

struct RouteError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class VolumeBox: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Float>

    init(_ value: Float) {
        lock = OSAllocatedUnfairLock(initialState: value)
    }

    var value: Float {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}
