import Foundation
import IOBluetooth
import CoreAudio

enum NoiseControlMode: String, CaseIterable, Identifiable, Equatable {
    case off
    case noiseCancellation
    case transparency
    case adaptive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .noiseCancellation: return "Noise Cancellation"
        case .transparency: return "Ambient Sound"
        case .adaptive: return "Adaptive"
        }
    }

    var symbolName: String {
        switch self {
        case .off: return "ear"
        case .noiseCancellation: return "waveform.badge.minus"
        case .transparency: return "waveform"
        case .adaptive: return "waveform.badge.magnifyingglass"
        }
    }

    var appleSystemValue: String? {
        switch self {
        case .off: return "AVOutputDeviceBluetoothListeningModeNormal"
        case .noiseCancellation: return "AVOutputDeviceBluetoothListeningModeActiveNoiseCancellation"
        case .transparency: return "AVOutputDeviceBluetoothListeningModeAudioTransparency"
        case .adaptive: return "AVOutputDeviceBluetoothListeningModeAutomatic"
        }
    }

    var sonyHelperValue: String? {
        switch self {
        case .off: return "off"
        case .noiseCancellation: return "anc"
        case .transparency: return "ambient"
        case .adaptive: return nil
        }
    }

    static func fromAppleSystemValue(_ value: String?) -> NoiseControlMode? {
        guard let value, !value.isEmpty else { return nil }
        switch value {
        case "AVOutputDeviceBluetoothListeningModeNormal": return .off
        case "AVOutputDeviceBluetoothListeningModeActiveNoiseCancellation": return .noiseCancellation
        case "AVOutputDeviceBluetoothListeningModeAudioTransparency": return .transparency
        case "AVOutputDeviceBluetoothListeningModeAutomatic": return .adaptive
        default: return nil
        }
    }

    static func fromSonyHelperValue(_ value: String?) -> NoiseControlMode? {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "off": return .off
        case "anc": return .noiseCancellation
        case "ambient": return .transparency
        default: return nil
        }
    }
}

enum ListeningModeController {
    private enum Backend {
        case apple
        case sony(address: String)
        case bose(address: String)
        case none
    }

    private static var lastFailure: String?
    private static var sonyCachedMode: NoiseControlMode?
    private static var sonyCachedAddress: String?
    private static var boseCachedMode: NoiseControlMode?
    private static var boseCachedAddress: String?

    static var lastErrorMessage: String? { lastFailure }

    static func availableModes() -> [NoiseControlMode] {
        switch backend() {
        case .apple:
            return AppleANCHelper.listModes().filter { $0 != .off }
        case .sony, .bose:
            return [.off, .noiseCancellation, .transparency]
        case .none:
            return []
        }
    }

    static func currentMode() -> NoiseControlMode? {
        switch backend() {
        case .apple:
            let mode = AppleANCHelper.currentMode()
            return mode == .off ? nil : mode
        case .sony(let address):
            if sonyCachedAddress == address, let sonyCachedMode {
                return sonyCachedMode
            }
            return nil
        case .bose(let address):
            if boseCachedAddress == address, let boseCachedMode {
                return boseCachedMode
            }
            let mode = BoseANCHelper.getMode(address: address)
            if let mode {
                boseCachedAddress = address
                boseCachedMode = mode
            }
            return mode
        case .none:
            return nil
        }
    }

    @discardableResult
    static func setMode(_ mode: NoiseControlMode) -> Bool {
        lastFailure = nil
        switch backend() {
        case .apple:
            guard mode != .off else { return false }
            let ok = AppleANCHelper.setMode(mode)
            if !ok { lastFailure = "Apple noise control failed." }
            return ok
        case .sony(let address):
            let result = SonyANCHelper.setMode(mode, address: address)
            if result.ok {
                sonyCachedAddress = address
                sonyCachedMode = mode
            } else {
                lastFailure = result.error ?? "Sony noise control failed."
            }
            return result.ok
        case .bose(let address):
            let result = BoseANCHelper.setMode(mode, address: address)
            if result.ok {
                boseCachedAddress = address
                boseCachedMode = mode
            } else {
                lastFailure = result.error ?? "Bose noise control failed."
            }
            return result.ok
        case .none:
            lastFailure = "No noise-control device."
            return false
        }
    }

    private static func backend() -> Backend {
        if let vendor = vendorBackendIfActive() {
            return vendor
        }
        if !AppleANCHelper.listModes().filter({ $0 != .off }).isEmpty {
            return .apple
        }
        return .none
    }

    private static func vendorBackendIfActive() -> Backend? {
        guard let info = defaultOutputInfo(),
              let address = bluetoothAddress(fromDeviceUID: info.uid),
              isBluetoothDeviceConnected(address: address)
        else {
            return nil
        }
        if isSonyDevice(name: info.name, uid: info.uid) {
            return .sony(address: address)
        }
        if isBoseNoiseControlDevice(name: info.name, uid: info.uid) {
            return .bose(address: address)
        }
        return nil
    }

    private static func isBluetoothDeviceConnected(address: String) -> Bool {
        guard let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return false
        }
        return devices.contains {
            normalizedBluetoothAddress($0.addressString) == normalizedBluetoothAddress(address)
                && $0.isConnected()
        }
    }

    private static func isSonyDevice(name: String?, uid: String?) -> Bool {
        let hay = "\(name ?? "") \(uid ?? "")".lowercased()
        let markers = [
            "1000xm", "wh-1000", "wf-1000", "wh-ch", "wh-xb", "wf-c",
            "linkbuds", "ult wear", "ult900", "sony", "xm4", "xm5", "xm6"
        ]
        return markers.contains { hay.contains($0) }
    }

    private static func isBoseNoiseControlDevice(name: String?, uid: String?) -> Bool {
        let hay = "\(name ?? "") \(uid ?? "")".lowercased()
        guard hay.contains("bose") else { return false }
        let markers = [
            "nc 700", "nc700", "noise cancelling headphones 700",
            "quietcomfort 35", "qc35", "quietcomfort 45", "qc45",
            "quietcomfort headphones", "quietcomfort ultra", "qc ultra"
        ]
        return markers.contains { hay.contains($0) }
    }

    private static func defaultOutputInfo() -> (name: String, uid: String)? {
        guard let id = CoreAudioUtils.defaultOutputDeviceID(),
              let name = CoreAudioUtils.deviceName(id),
              let uid = CoreAudioUtils.deviceUID(id) else {
            return nil
        }
        return (name, uid)
    }

    private static func bluetoothAddress(fromDeviceUID uid: String) -> String? {
        let address = uid.split(separator: ":").first.map(String.init) ?? uid
        let normalized = normalizedBluetoothAddress(address)
        guard normalized.count == 12, normalized.allSatisfy(\.isHexDigit) else { return nil }
        return stride(from: 0, to: 12, by: 2).map { i in
            let start = normalized.index(normalized.startIndex, offsetBy: i)
            let end = normalized.index(start, offsetBy: 2)
            return String(normalized[start..<end])
        }.joined(separator: "-")
    }

    private static func normalizedBluetoothAddress(_ address: String?) -> String {
        (address ?? "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ":", with: "")
            .lowercased()
    }
}

enum AppleANCHelper {
    private static var helperURL: URL? {
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "SoundControllerANCHelper") {
            return bundled
        }
        let macOS = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/SoundControllerANCHelper")
        return FileManager.default.isExecutableFile(atPath: macOS.path) ? macOS : nil
    }

    private static var bypassURL: URL? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/avbypass.dylib")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func listModes() -> [NoiseControlMode] {
        let output = run(arguments: ["list"]) ?? ""
        return output
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .compactMap(NoiseControlMode.fromAppleSystemValue)
    }

    static func currentMode() -> NoiseControlMode? {
        let output = (run(arguments: ["get"]) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return NoiseControlMode.fromAppleSystemValue(output)
    }

    static func setMode(_ mode: NoiseControlMode) -> Bool {
        guard let value = mode.appleSystemValue else { return false }
        let output = run(arguments: ["set", value])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return output == "ok"
    }

    private static func run(arguments: [String]) -> String? {
        guard let helperURL else { return nil }
        let process = Process()
        process.executableURL = helperURL
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        if let bypassURL {
            env["DYLD_INSERT_LIBRARIES"] = bypassURL.path
            env["SOUNDCONTROLLER_AVBYPASS"] = "1"
        }
        process.environment = env
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        return String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}

enum BoseANCHelper {
    private static var helperURL: URL? {
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "SoundControllerBoseHelper") {
            return bundled
        }
        let macOS = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/SoundControllerBoseHelper")
        return FileManager.default.isExecutableFile(atPath: macOS.path) ? macOS : nil
    }

    static func getMode(address: String) -> NoiseControlMode? {
        let output = runDetailed(arguments: ["get", address]).stdout?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return NoiseControlMode.fromSonyHelperValue(output)
    }

    static func setMode(_ mode: NoiseControlMode, address: String) -> (ok: Bool, error: String?) {
        guard let value = mode.sonyHelperValue else {
            return (false, "Unsupported mode.")
        }
        let result = runDetailed(arguments: ["set", address, value])
        let lines = (result.stdout ?? "")
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        let ok = result.exitCode == 0 && lines.first == "ok"
        if ok { return (true, nil) }
        let error = (result.stderr ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (false, error.isEmpty ? "Bose helper failed." : error)
    }

    private static func runDetailed(arguments: [String]) -> (stdout: String?, stderr: String?, exitCode: Int32) {
        guard let helperURL else {
            return (nil, "Bose helper missing.", 127)
        }
        let process = Process()
        process.executableURL = helperURL
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (nil, error.localizedDescription, 127)
        }
        let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        let error = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        return (output, error, process.terminationStatus)
    }
}

enum SonyANCHelper {
    private static var helperURL: URL? {
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "SoundControllerSonyHelper") {
            return bundled
        }
        let macOS = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/SoundControllerSonyHelper")
        return FileManager.default.isExecutableFile(atPath: macOS.path) ? macOS : nil
    }

    static func getMode(address: String) -> NoiseControlMode? {
        let output = run(arguments: ["get", address])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return NoiseControlMode.fromSonyHelperValue(output)
    }

    static func setMode(_ mode: NoiseControlMode, address: String) -> (ok: Bool, error: String?) {
        guard let value = mode.sonyHelperValue else {
            return (false, "Unsupported mode.")
        }
        let result = runDetailed(arguments: ["set", address, value])
        let lines = (result.stdout ?? "")
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        let ok = result.exitCode == 0 && lines.first == "ok"
        if ok { return (true, nil) }
        let err = (result.stderr ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (false, err.isEmpty ? "Sony helper failed." : err)
    }

    private static func run(arguments: [String]) -> String? {
        runDetailed(arguments: arguments).stdout
    }

    private static func runDetailed(arguments: [String]) -> (stdout: String?, stderr: String?, exitCode: Int32) {
        guard let helperURL else {
            return (nil, "Sony helper missing.", 127)
        }
        let process = Process()
        process.executableURL = helperURL
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (nil, error.localizedDescription, 127)
        }
        let out = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        return (out, err, process.terminationStatus)
    }
}
