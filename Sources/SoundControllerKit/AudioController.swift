import Foundation
import AppKit
import CoreAudio
import Combine
import ServiceManagement

@MainActor
public final class AudioController: ObservableObject {

    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var inputDevices: [OutputDevice] = []
    @Published private(set) var micInUse = false
    @Published private(set) var defaultDeviceName: String = ""
    @Published private(set) var systemVolume: Float?
    @Published private(set) var systemMuted = false
    @Published private(set) var inputVolume: Float?
    @Published private(set) var inputMuted = false
    @Published private(set) var assignments: [String: String] = [:]
    @Published private(set) var deviceVolumes: [String: Float] = [:]
    @Published private(set) var aggregateSubDevices: [String: [OutputDevice]] = [:]
    @Published private(set) var hardwareVolumes: [AudioObjectID: Float] = [:]
    @Published private(set) var hardwareMuted: [AudioObjectID: Bool] = [:]
    @Published private(set) var noiseControlModes: [NoiseControlMode] = []
    @Published private(set) var noiseControlMode: NoiseControlMode?
    @Published var lastError: String?
    @Published private(set) var diagnostics: String = ""

    private var activeRoutes: [String: DeviceRoute] = [:]

    private var pinnedInputID: AudioObjectID?
    private var inputPinDeadline: Date?
    private var refreshTimer: Timer?
    private var listenerBlocks: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    public init() {
        // Only the installed copy in /Applications should launch at login.
        // Dev builds (e.g. run from the project's build folder) must not
        // register themselves, and should clean up a stale registration.
        if Bundle.main.bundlePath.hasPrefix("/Applications/") {
            if SMAppService.mainApp.status != .enabled {
                try? SMAppService.mainApp.register()
            }
        } else if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
        }
        refresh()
        installListeners()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func apps(on deviceUID: String) -> [AudioApp] {
        apps.filter { assignments[$0.id] == deviceUID }
    }

    func availableApps(for deviceUID: String) -> [AudioApp] {
        apps.filter { assignments[$0.id] != deviceUID }
    }

    func assign(_ bundleID: String, to deviceUID: String?) {
        assignments[bundleID] = deviceUID
        reconcileAll()
    }

    public var menuBarSymbolName: String {
        if systemMuted {
            return "speaker.slash.fill"
        }
        guard let def = devices.first(where: \.isDefault) else { return "speaker.wave.2" }
        switch def.transport {
        case kAudioDeviceTransportTypeAggregate,
             kAudioDeviceTransportTypeBuiltIn:
            return "speaker.wave.2"
        default:
            return def.symbolName
        }
    }

    var defaultInputName: String {
        inputDevices.first(where: \.isDefault)?.name ?? ""
    }

    var routedDevices: [OutputDevice] {
        devices.filter { device in assignments.values.contains(device.uid) }
    }

    var defaultSubDevices: [OutputDevice] {
        guard let def = devices.first(where: \.isDefault) else { return [] }
        return aggregateSubDevices[def.uid] ?? []
    }

    func hardwareVolume(for deviceID: AudioObjectID) -> Float? {
        hardwareVolumes[deviceID]
    }

    func isHardwareMuted(for deviceID: AudioObjectID) -> Bool {
        hardwareMuted[deviceID] ?? false
    }

    func setHardwareVolume(_ volume: Float, for device: OutputDevice) {
        if CoreAudioUtils.setOutputVolume(volume, for: device.id) {
            hardwareVolumes[device.id] = volume
            if volume > 0, isHardwareMuted(for: device.id) {
                setHardwareMuted(false, for: device)
            }
        }
    }

    func setHardwareMuted(_ muted: Bool, for device: OutputDevice) {
        if CoreAudioUtils.setOutputMuted(muted, for: device.id) {
            hardwareMuted[device.id] = muted
        }
    }

    func toggleHardwareMute(for device: OutputDevice) {
        setHardwareMuted(!isHardwareMuted(for: device.id), for: device)
    }

    @discardableResult
    func createMultiOutput(name: String, deviceUIDs: [String]) -> Bool {
        do {
            let newID = try CoreAudioUtils.createMultiOutputDevice(name: name, subDeviceUIDs: deviceUIDs)
            makeDefaultOutput(newID)
            refresh()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func updateMultiOutput(_ device: OutputDevice, name: String, deviceUIDs: [String]) -> Bool {
        let wasDefault = device.isDefault
        let oldUID = device.uid
        do {
            let newID = try CoreAudioUtils.createMultiOutputDevice(name: name, subDeviceUIDs: deviceUIDs)
            if let newUID = CoreAudioUtils.deviceUID(newID) {
                for (bundleID, uid) in assignments where uid == oldUID {
                    assignments[bundleID] = newUID
                }
            }
            if wasDefault { makeDefaultOutput(newID) }
            AudioHardwareDestroyAggregateDevice(device.id)
            refresh()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func destroyMultiOutput(_ device: OutputDevice) {
        let status = AudioHardwareDestroyAggregateDevice(device.id)
        guard status == noErr else {
            lastError = "Could not delete \(device.name) (status \(status))."
            return
        }
        assignments = assignments.filter { $0.value != device.uid }
        refresh()
    }

    private func makeDefaultOutput(_ deviceID: AudioObjectID) {
        pinnedInputID = CoreAudioUtils.defaultInputDeviceID()
        inputPinDeadline = Date().addingTimeInterval(10)
        _ = CoreAudioUtils.setDefaultOutputDevice(deviceID)
    }

    func setDefaultInput(_ device: OutputDevice) {
        pinnedInputID = device.id
        if CoreAudioUtils.setDefaultInputDevice(device.id) {
            refresh()
        } else {
            lastError = "Could not set \(device.name) as default input."
        }
    }

    func setSystemVolume(_ volume: Float) {
        guard let defaultID = CoreAudioUtils.defaultOutputDeviceID() else { return }
        if CoreAudioUtils.setOutputVolume(volume, for: defaultID) {
            systemVolume = volume
            if volume > 0, systemMuted {
                setSystemMuted(false)
            }
        }
    }

    func setSystemMuted(_ muted: Bool) {
        guard let defaultID = CoreAudioUtils.defaultOutputDeviceID() else { return }
        if CoreAudioUtils.setOutputMuted(muted, for: defaultID) {
            systemMuted = muted
        }
    }

    func toggleSystemMute() {
        setSystemMuted(!systemMuted)
    }

    func setInputVolume(_ volume: Float) {
        guard let defaultID = CoreAudioUtils.defaultInputDeviceID() else { return }
        if CoreAudioUtils.setInputVolume(volume, for: defaultID) {
            inputVolume = volume
            if volume > 0, inputMuted {
                setInputMuted(false)
            }
        }
    }

    func setInputMuted(_ muted: Bool) {
        guard let defaultID = CoreAudioUtils.defaultInputDeviceID() else { return }
        if CoreAudioUtils.setInputMuted(muted, for: defaultID) {
            inputMuted = muted
        }
    }

    func toggleInputMute() {
        setInputMuted(!inputMuted)
    }

    func setNoiseControlMode(_ mode: NoiseControlMode) {
        noiseControlMode = mode
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = ListeningModeController.setMode(mode)
            DispatchQueue.main.async {
                if ok {
                    self.noiseControlMode = mode
                    self.lastError = nil
                } else {
                    self.lastError = ListeningModeController.lastErrorMessage
                        ?? "Could not change noise control mode."
                    self.refreshNoiseControl()
                }
            }
        }
    }

    func setDefaultDevice(_ device: OutputDevice) {
        makeDefaultOutput(device.id)
        refresh()
    }

    func assignedDeviceName(for bundleID: String) -> String? {
        guard let uid = assignments[bundleID] else { return nil }
        return devices.first { $0.uid == uid }?.name
    }

    func volume(forDevice deviceUID: String) -> Float {
        deviceVolumes[deviceUID] ?? 1.0
    }

    func setVolume(_ volume: Float, forDevice deviceUID: String) {
        deviceVolumes[deviceUID] = volume
        if let route = activeRoutes[deviceUID] {
            route.volume = volume
        }
    }

    func quit() {
        for route in activeRoutes.values { route.stop() }
        activeRoutes.removeAll()
        NSApp.terminate(nil)
    }

    func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAudioMIDISetup() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app"))
    }

    private func setIfChanged<T: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<AudioController, T>, _ value: T
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    func refresh() {
        refreshDevices()
        refreshApps()
        reconcileAll()

        let workspaceApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }.count
        let audioProcesses = CoreAudioUtils.processObjectList().count
        setIfChanged(\.diagnostics, "workspace apps: \(workspaceApps) · audio processes: \(audioProcesses) · devices: \(devices.count)")
    }

    private func refreshDevices() {
        let defaultID = CoreAudioUtils.defaultOutputDeviceID()

        var found: [OutputDevice] = []
        for id in CoreAudioUtils.outputDeviceIDs() {
            guard let uid = CoreAudioUtils.deviceUID(id),
                  let name = CoreAudioUtils.deviceName(id) else { continue }
            if name.hasPrefix("SoundController") { continue }
            found.append(OutputDevice(
                id: id,
                uid: uid,
                name: name,
                transport: CoreAudioUtils.transportType(id),
                isDefault: id == defaultID
            ))
        }
        setIfChanged(\.devices, found.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        })

        setIfChanged(\.defaultDeviceName, devices.first(where: \.isDefault)?.name ?? "")
        setIfChanged(\.systemVolume, defaultID.flatMap { CoreAudioUtils.outputVolume($0) })
        setIfChanged(\.systemMuted, defaultID.flatMap { CoreAudioUtils.isOutputMuted($0) } ?? false)

        var aggregates: [String: [OutputDevice]] = [:]
        for device in devices where device.transport == kAudioDeviceTransportTypeAggregate {
            let subIDs = CoreAudioUtils.aggregateSubDeviceIDs(device.id)
            aggregates[device.uid] = subIDs.compactMap { subID in
                devices.first { $0.id == subID }
            }
        }
        setIfChanged(\.aggregateSubDevices, aggregates)

        var volumes: [AudioObjectID: Float] = [:]
        var mutes: [AudioObjectID: Bool] = [:]
        for device in devices {
            if let volume = CoreAudioUtils.outputVolume(device.id) {
                volumes[device.id] = volume
            }
            if let muted = CoreAudioUtils.isOutputMuted(device.id) {
                mutes[device.id] = muted
            }
        }
        setIfChanged(\.hardwareVolumes, volumes)
        setIfChanged(\.hardwareMuted, mutes)

        let defaultInputID = CoreAudioUtils.defaultInputDeviceID()
        var inputs: [OutputDevice] = []
        for id in CoreAudioUtils.inputDeviceIDs() {
            guard let uid = CoreAudioUtils.deviceUID(id),
                  let name = CoreAudioUtils.deviceName(id) else { continue }
            if name.hasPrefix("SoundController") { continue }
            inputs.append(OutputDevice(
                id: id,
                uid: uid,
                name: name,
                transport: CoreAudioUtils.transportType(id),
                isDefault: id == defaultInputID
            ))
        }
        setIfChanged(\.inputDevices, inputs.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        })
        setIfChanged(\.inputVolume, defaultInputID.flatMap { CoreAudioUtils.inputVolume($0) })
        setIfChanged(\.inputMuted, defaultInputID.flatMap { CoreAudioUtils.isInputMuted($0) } ?? false)
        setIfChanged(\.micInUse, defaultInputID.map { CoreAudioUtils.isDeviceRunningSomewhere($0) } ?? false)

        refreshNoiseControl()
    }

    private func refreshNoiseControl() {
        let modes = ListeningModeController.availableModes()
        setIfChanged(\.noiseControlModes, modes)
        setIfChanged(\.noiseControlMode, ListeningModeController.currentMode())
    }

    private func refreshApps() {
        let ownBundleID = Bundle.main.bundleIdentifier ?? "com.kevyn.soundcontroller"

        var audioByBundle: [String: [(process: AudioObjectID, playing: Bool)]] = [:]
        for process in CoreAudioUtils.processObjectList() {
            guard let rawBundleID = CoreAudioUtils.readString(process, kAudioProcessPropertyBundleID),
                  !rawBundleID.isEmpty else { continue }
            let appBundleID = Self.canonicalBundleID(rawBundleID)
            if appBundleID == ownBundleID { continue }

            let isPlaying = (CoreAudioUtils.readInt32(process, kAudioProcessPropertyIsRunningOutput) ?? 0) == 1
            audioByBundle[appBundleID, default: []].append((process, isPlaying))
        }

        var result: [AudioApp] = []
        for (bundleID, processes) in audioByBundle {
            let playing = processes.filter(\.playing).map(\.process).sorted()
            let isAssigned = assignments.keys.contains {
                $0 == bundleID || $0.hasPrefix(bundleID + "/")
            }
            guard !playing.isEmpty || isAssigned else { continue }

            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
            guard running?.activationPolicy == .regular || isAssigned else { continue }

            let baseName = running?.localizedName ?? Self.fallbackName(for: bundleID)
            let icon = running?.icon

            if playing.count > 1 {
                for (index, process) in playing.enumerated() {
                    result.append(AudioApp(
                        id: "\(bundleID)/\(process)",
                        bundleID: bundleID,
                        name: "\(baseName) – player \(index + 1)",
                        icon: icon,
                        processObjectIDs: [process]
                    ))
                }
            } else {
                result.append(AudioApp(
                    id: bundleID,
                    bundleID: bundleID,
                    name: baseName,
                    icon: icon,
                    processObjectIDs: processes.map(\.process).sorted()
                ))
            }
        }

        setIfChanged(\.apps, result.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        })

        let known = Set(apps.map(\.id))
        setIfChanged(\.assignments, assignments.filter { known.contains($0.key) })
    }

    private static let bundleAliases: [String: String] = [
        "com.apple.WebKit.GPU": "com.apple.Safari"
    ]

    private static func canonicalBundleID(_ bundleID: String) -> String {
        if let alias = bundleAliases[bundleID] { return alias }
        for app in NSWorkspace.shared.runningApplications {
            guard let appBundleID = app.bundleIdentifier else { continue }
            if bundleID == appBundleID { return appBundleID }
            if bundleID.lowercased().hasPrefix(appBundleID.lowercased() + ".") { return appBundleID }
        }
        return bundleID
    }

    private static func fallbackName(for bundleID: String) -> String {
        bundleID.split(separator: ".").last.map(String.init)?.capitalized ?? bundleID
    }

    private func reconcileAll() {
        var desired: [String: [DeviceRoute.AppAssignment]] = [:]
        for (appID, deviceUID) in assignments {
            guard let app = apps.first(where: { $0.id == appID }),
                  !app.processObjectIDs.isEmpty else { continue }
            desired[deviceUID, default: []].append(
                DeviceRoute.AppAssignment(bundleID: appID, processObjectIDs: app.processObjectIDs)
            )
        }

        for (deviceUID, route) in activeRoutes {
            if let wanted = desired[deviceUID],
               route.matches(wanted),
               route.outputDeviceUIDs == resolvedOutputUIDs(for: deviceUID) {
                route.volume = volume(forDevice: deviceUID)
                desired[deviceUID] = nil
            } else {
                route.stop()
                activeRoutes[deviceUID] = nil
            }
        }

        for (deviceUID, wanted) in desired {
            guard let outputUIDs = resolvedOutputUIDs(for: deviceUID) else { continue }
            let route = DeviceRoute(
                outputDeviceUIDs: outputUIDs,
                assignments: wanted,
                volume: volume(forDevice: deviceUID)
            )
            do {
                try route.start()
                activeRoutes[deviceUID] = route
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                for assignment in wanted {
                    assignments[assignment.bundleID] = nil
                }
            }
        }
    }

    private func resolvedOutputUIDs(for deviceUID: String) -> [String]? {
        guard let device = devices.first(where: { $0.uid == deviceUID }) else { return nil }
        if device.transport == kAudioDeviceTransportTypeAggregate {
            let members = aggregateSubDevices[device.uid] ?? []
            let uids = members.map(\.uid)
            return uids.isEmpty ? nil : uids
        }
        return [deviceUID]
    }

    private func installListeners() {
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyProcessObjectList
        ]
        for selector in selectors {
            var addr = CoreAudioUtils.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            }
            AudioObjectAddPropertyListenerBlock(CoreAudioUtils.systemObject, &addr, .main, block)
            listenerBlocks.append((addr, block))
        }

        var inputAddr = CoreAudioUtils.address(kAudioHardwarePropertyDefaultInputDevice)
        let inputBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.defaultInputChanged() }
        }
        AudioObjectAddPropertyListenerBlock(CoreAudioUtils.systemObject, &inputAddr, .main, inputBlock)
        listenerBlocks.append((inputAddr, inputBlock))
    }

    private func defaultInputChanged() {
        if let pinned = pinnedInputID,
           let deadline = inputPinDeadline,
           Date() < deadline,
           CoreAudioUtils.defaultInputDeviceID() != pinned {
            CoreAudioUtils.setDefaultInputDevice(pinned)
        }
        refresh()
    }
}
