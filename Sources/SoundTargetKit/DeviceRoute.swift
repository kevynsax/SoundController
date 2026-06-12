import Foundation
import CoreAudio
import os

/// Routes the audio of one or more applications to a single output device.
///
/// One `DeviceRoute` exists per output device in use:
///  1. Each assigned app gets its own `CATapDescription` (`.mutedWhenTapped`,
///     so the app's normal output is silenced while routed).
///  2. ONE private aggregate device is created containing the output device
///     plus ALL the taps — apps on the same device stay in sync.
///  3. A single IO proc sums every tap's input into the device output,
///     applying the device volume.
final class DeviceRoute {

    /// One app assigned to this device.
    struct AppAssignment: Equatable {
        let bundleID: String
        let processObjectIDs: [AudioObjectID]
    }

    let outputDeviceUID: String
    let assignments: [AppAssignment]

    private var tapIDs: [AudioObjectID] = []
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "soundtarget.deviceroute", qos: .userInteractive)

    // Device volume shared with the realtime IO block.
    private let volumeBox: VolumeBox

    init(outputDeviceUID: String, assignments: [AppAssignment], volume: Float) {
        self.outputDeviceUID = outputDeviceUID
        self.assignments = assignments
        self.volumeBox = VolumeBox(volume)
    }

    var volume: Float {
        get { volumeBox.value }
        set { volumeBox.value = newValue }
    }

    /// True when this route already covers exactly these app assignments.
    func matches(_ other: [AppAssignment]) -> Bool {
        let lhs = assignments.sorted { $0.bundleID < $1.bundleID }
        let rhs = other.sorted { $0.bundleID < $1.bundleID }
        return lhs == rhs
    }

    func start() throws {
        // 1. One process tap per assigned app.
        var tapDictionaries: [[String: Any]] = []
        for assignment in assignments {
            let tapDescription = CATapDescription(stereoMixdownOfProcesses: assignment.processObjectIDs)
            tapDescription.name = "SoundTarget tap (\(assignment.bundleID))"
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

        // 2. One private aggregate: the output device + every tap.
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SoundTarget \(outputDeviceUID)",
            kAudioAggregateDeviceUIDKey: "soundtarget-\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceSubDeviceListKey: [
                [
                    kAudioSubDeviceUIDKey: outputDeviceUID,
                    kAudioSubDeviceDriftCompensationKey: 1
                ]
            ],
            kAudioAggregateDeviceTapListKey: tapDictionaries,
            kAudioAggregateDeviceTapAutoStartKey: true
        ]

        var status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != kAudioObjectUnknown else {
            cleanupTaps()
            throw RouteError("Failed to create aggregate device (status \(status)).")
        }

        // 3. IO proc: mix every tap into the output, applying device volume.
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

    // MARK: - Private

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

    /// Realtime-safe mix: zero the output, then accumulate every tap buffer.
    private static func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        gain: Float
    ) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)

        // Start from silence: with several taps we ADD into the output,
        // so it must be zeroed first.
        for outBuffer in outList {
            if let data = outBuffer.mData {
                memset(data, 0, Int(outBuffer.mDataByteSize))
            }
        }

        // Each tap contributes one input buffer; sum them all.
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

/// Lock-protected Float shared between the UI and the audio IO block.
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
