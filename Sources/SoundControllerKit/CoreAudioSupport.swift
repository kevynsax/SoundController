import Foundation
import CoreAudio
import AudioToolbox

enum CoreAudioUtils {

    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func readUInt32(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var addr = address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    static func readInt32(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector
    ) -> Int32? {
        var addr = address(selector)
        var value: Int32 = 0
        var size = UInt32(MemoryLayout<Int32>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    static func readObjectID(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector
    ) -> AudioObjectID? {
        var addr = address(selector)
        var value = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value)
        guard status == noErr, value != kAudioObjectUnknown else { return nil }
        return value
    }

    static func readObjectIDList(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var addr = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var list = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &list)
        return status == noErr ? list : []
    }

    static func readString(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector
    ) -> String? {
        var addr = address(selector)
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cf = value else { return nil }
        return cf as String
    }

    static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var inPID = pid
        var value = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            systemObject, &addr,
            UInt32(MemoryLayout<pid_t>.size), &inPID,
            &size, &value
        )
        guard status == noErr, value != kAudioObjectUnknown else { return nil }
        return value
    }

    static func processObjectList() -> [AudioObjectID] {
        readObjectIDList(systemObject, kAudioHardwarePropertyProcessObjectList)
    }

    static func outputDeviceIDs() -> [AudioObjectID] {
        readObjectIDList(systemObject, kAudioHardwarePropertyDevices).filter { dev in
            var addr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr else { return false }
            return size > 0
        }
    }

    static func defaultOutputDeviceID() -> AudioObjectID? {
        readObjectID(systemObject, kAudioHardwarePropertyDefaultOutputDevice)
    }

    static func inputDeviceIDs() -> [AudioObjectID] {
        readObjectIDList(systemObject, kAudioHardwarePropertyDevices).filter { dev in
            var addr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr else { return false }
            return size > 0
        }
    }

    static func deviceUID(_ deviceID: AudioObjectID) -> String? {
        readString(deviceID, kAudioDevicePropertyDeviceUID)
    }

    static func deviceName(_ deviceID: AudioObjectID) -> String? {
        readString(deviceID, kAudioObjectPropertyName)
    }
    
    static func transportType(_ deviceID: AudioObjectID) -> UInt32? {
        readUInt32(deviceID, kAudioDevicePropertyTransportType)
    }

    static func aggregateSubDeviceIDs(_ deviceID: AudioObjectID) -> [AudioObjectID] {
        readObjectIDList(deviceID, kAudioAggregateDevicePropertyActiveSubDeviceList)
    }

    static func createMultiOutputDevice(name: String, subDeviceUIDs: [String]) throws -> AudioObjectID {
        guard let mainUID = subDeviceUIDs.first else {
            throw RouteError("A multi-output device needs at least one device.")
        }
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: "soundcontroller-multi-\(UUID().uuidString)",
            kAudioAggregateDeviceIsStackedKey: true,
            kAudioAggregateDeviceIsPrivateKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: mainUID,
            kAudioAggregateDeviceSubDeviceListKey: subDeviceUIDs.map {
                [kAudioSubDeviceUIDKey: $0, kAudioSubDeviceDriftCompensationKey: 1]
            }
        ]
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != kAudioObjectUnknown else {
            throw RouteError("Could not create multi-output device (status \(status)).")
        }
        return aggregateID
    }

    static func outputVolume(_ deviceID: AudioObjectID) -> Float? {
        var addr = address(
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioObjectPropertyScopeOutput
        )
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    @discardableResult
    static func setOutputVolume(_ volume: Float, for deviceID: AudioObjectID) -> Bool {
        var addr = address(
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioObjectPropertyScopeOutput
        )
        var value = Float32(volume)
        let status = AudioObjectSetPropertyData(
            deviceID, &addr, 0, nil,
            UInt32(MemoryLayout<Float32>.size), &value
        )
        return status == noErr
    }

    static func isOutputMuted(_ deviceID: AudioObjectID) -> Bool? {
        readMute(deviceID, scope: kAudioObjectPropertyScopeOutput)
    }

    @discardableResult
    static func setOutputMuted(_ muted: Bool, for deviceID: AudioObjectID) -> Bool {
        setMute(muted, deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput)
    }

    static func inputVolume(_ deviceID: AudioObjectID) -> Float? {
        var addr = address(
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioObjectPropertyScopeInput
        )
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    @discardableResult
    static func setInputVolume(_ volume: Float, for deviceID: AudioObjectID) -> Bool {
        var addr = address(
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioObjectPropertyScopeInput
        )
        var value = Float32(volume)
        let status = AudioObjectSetPropertyData(
            deviceID, &addr, 0, nil,
            UInt32(MemoryLayout<Float32>.size), &value
        )
        return status == noErr
    }

    static func isInputMuted(_ deviceID: AudioObjectID) -> Bool? {
        readMute(deviceID, scope: kAudioObjectPropertyScopeInput)
    }

    @discardableResult
    static func setInputMuted(_ muted: Bool, for deviceID: AudioObjectID) -> Bool {
        setMute(muted, deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
    }

    private static func readMute(
        _ deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> Bool? {
        let elements: [AudioObjectPropertyElement] = [
            kAudioObjectPropertyElementMain, 1, 2
        ]
        for element in elements {
            var addr = address(kAudioDevicePropertyMute, scope: scope, element: element)
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value)
            if status == noErr {
                return value != 0
            }
        }
        return nil
    }

    @discardableResult
    private static func setMute(
        _ muted: Bool,
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> Bool {
        let elements: [AudioObjectPropertyElement] = [
            kAudioObjectPropertyElementMain, 1, 2
        ]
        var value: UInt32 = muted ? 1 : 0
        var wrote = false
        for element in elements {
            var addr = address(kAudioDevicePropertyMute, scope: scope, element: element)
            let status = AudioObjectSetPropertyData(
                deviceID, &addr, 0, nil,
                UInt32(MemoryLayout<UInt32>.size), &value
            )
            if status == noErr { wrote = true }
        }
        return wrote
    }

    static func setDefaultOutputDevice(_ deviceID: AudioObjectID) -> Bool {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var value = deviceID
        let status = AudioObjectSetPropertyData(
            systemObject, &addr, 0, nil,
            UInt32(MemoryLayout<AudioObjectID>.size), &value
        )
        return status == noErr
    }

    static func defaultInputDeviceID() -> AudioObjectID? {
        readObjectID(systemObject, kAudioHardwarePropertyDefaultInputDevice)
    }

    static func isDeviceRunningSomewhere(_ deviceID: AudioObjectID) -> Bool {
        (readUInt32(deviceID, kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0) != 0
    }

    @discardableResult
    static func setDefaultInputDevice(_ deviceID: AudioObjectID) -> Bool {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var value = deviceID
        let status = AudioObjectSetPropertyData(
            systemObject, &addr, 0, nil,
            UInt32(MemoryLayout<AudioObjectID>.size), &value
        )
        return status == noErr
    }
}
