import Foundation
import AppKit
import CoreAudio
import Combine

/// Central state: output devices, playing apps, and device-centric routes.
@MainActor
public final class AudioController: ObservableObject {

    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var inputDevices: [OutputDevice] = []
    /// True while any process is capturing from the microphone.
    @Published private(set) var micInUse = false
    @Published private(set) var defaultDeviceName: String = ""
    /// Hardware volume of the default output device; nil when it has no
    /// volume control (e.g. multi-output devices).
    @Published private(set) var systemVolume: Float?
    /// Input gain of the default input device; nil when not adjustable.
    @Published private(set) var inputVolume: Float?
    /// App bundle ID -> output device UID it is assigned to.
    @Published private(set) var assignments: [String: String] = [:]
    /// Output device UID -> volume (0...1) applied to everything routed there.
    @Published private(set) var deviceVolumes: [String: Float] = [:]
    @Published var lastError: String?
    @Published private(set) var diagnostics: String = ""

    /// Output device UID -> active route.
    private var activeRoutes: [String: DeviceRoute] = [:]

    /// Input pinning: after we change the output, macOS may auto-switch the
    /// input (Bluetooth mic grab). While the deadline is active, any change
    /// of the default input is immediately reverted to the pinned device.
    private var pinnedInputID: AudioObjectID?
    private var inputPinDeadline: Date?
    private var refreshTimer: Timer?
    private var listenerBlocks: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    public init() {
        refresh()
        installListeners()
        // Periodic refresh keeps the playing-apps list current.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    // MARK: - Public API (used by the UI)

    /// Apps currently routed to the given device.
    func apps(on deviceUID: String) -> [AudioApp] {
        apps.filter { assignments[$0.bundleID] == deviceUID }
    }

    /// Playing apps not yet routed to the given device (candidates for "Add").
    func availableApps(for deviceUID: String) -> [AudioApp] {
        apps.filter { assignments[$0.bundleID] != deviceUID }
    }

    /// Assign an app to a device; `nil` removes the assignment (app plays
    /// normally on the system default again).
    func assign(_ bundleID: String, to deviceUID: String?) {
        assignments[bundleID] = deviceUID
        reconcileAll()
    }

    /// Menu bar icon mirroring the current default output device
    /// (public: read by the app target for the MenuBarExtra label).
    public var menuBarSymbolName: String {
        devices.first(where: \.isDefault)?.symbolName ?? "speaker.wave.2"
    }

    /// Name of the current default input device.
    var defaultInputName: String {
        inputDevices.first(where: \.isDefault)?.name ?? ""
    }

    /// Devices that currently have at least one app routed to them.
    var routedDevices: [OutputDevice] {
        devices.filter { device in assignments.values.contains(device.uid) }
    }

    /// Makes a device the system default input. Explicit user choice
    /// overrides any active pin.
    func setDefaultInput(_ device: OutputDevice) {
        pinnedInputID = device.id
        if CoreAudioUtils.setDefaultInputDevice(device.id) {
            refresh()
        } else {
            lastError = "Could not set \(device.name) as default input."
        }
    }

    /// Sets the hardware volume of the current default output device.
    func setSystemVolume(_ volume: Float) {
        guard let defaultID = CoreAudioUtils.defaultOutputDeviceID() else { return }
        if CoreAudioUtils.setOutputVolume(volume, for: defaultID) {
            systemVolume = volume
        }
    }

    /// Sets the input gain of the current default input device.
    func setInputVolume(_ volume: Float) {
        guard let defaultID = CoreAudioUtils.defaultInputDeviceID() else { return }
        if CoreAudioUtils.setInputVolume(volume, for: defaultID) {
            inputVolume = volume
        }
    }

    /// Makes a device the system default output (native widget behavior).
    /// The current input is pinned for a window of time; the input listener
    /// reverts any automatic switch the OS attempts (Bluetooth mic grab).
    func setDefaultDevice(_ device: OutputDevice) {
        pinnedInputID = CoreAudioUtils.defaultInputDeviceID()
        inputPinDeadline = Date().addingTimeInterval(10)

        guard CoreAudioUtils.setDefaultOutputDevice(device.id) else {
            lastError = "Could not set \(device.name) as default output."
            return
        }
        refresh()
    }

    /// Display name of the device an app is assigned to, or nil for Default.
    func assignedDeviceName(for bundleID: String) -> String? {
        guard let uid = assignments[bundleID] else { return nil }
        return devices.first { $0.uid == uid }?.name
    }

    func volume(forDevice deviceUID: String) -> Float {
        deviceVolumes[deviceUID] ?? 1.0
    }

    func setVolume(_ volume: Float, forDevice deviceUID: String) {
        deviceVolumes[deviceUID] = volume
        // Fast path: adjust the live route's gain without rebuilding.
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

    // MARK: - Refresh

    /// Assigns only when the value changed: @Published fires on every
    /// assignment regardless of equality, and each firing re-evaluates
    /// every view observing this object. Skipping no-op assignments means
    /// the 3-second refresh leaves untouched sections alone.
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
            // Skip our own private aggregates (normally hidden, but be safe).
            if name.hasPrefix("SoundTarget") { continue }
            found.append(OutputDevice(
                id: id,
                uid: uid,
                name: name,
                transport: CoreAudioUtils.transportType(id),
                isDefault: id == defaultID
            ))
        }
        // Stable, alphabetical order — the default device is highlighted,
        // not moved, so rows don't jump when you click one.
        setIfChanged(\.devices, found.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        })

        setIfChanged(\.defaultDeviceName, devices.first(where: \.isDefault)?.name ?? "")
        setIfChanged(\.systemVolume, defaultID.flatMap { CoreAudioUtils.outputVolume($0) })

        // Input devices, with the default input flagged.
        let defaultInputID = CoreAudioUtils.defaultInputDeviceID()
        var inputs: [OutputDevice] = []
        for id in CoreAudioUtils.inputDeviceIDs() {
            guard let uid = CoreAudioUtils.deviceUID(id),
                  let name = CoreAudioUtils.deviceName(id) else { continue }
            if name.hasPrefix("SoundTarget") { continue }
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
        // Mic in use = the default input device has active IO. (Scanning
        // processes for input is unreliable: system daemons report input
        // while merely syncing multi-output devices.)
        setIfChanged(\.micInUse, defaultInputID.map { CoreAudioUtils.isDeviceRunningSomewhere($0) } ?? false)
    }

    private func refreshApps() {
        let ownBundleID = Bundle.main.bundleIdentifier ?? "com.kevyn.soundtarget"

        // Group Core Audio process objects by their host app's bundle ID.
        var audioByBundle: [String: (ids: [AudioObjectID], playing: Bool)] = [:]
        for process in CoreAudioUtils.processObjectList() {
            guard let rawBundleID = CoreAudioUtils.readString(process, kAudioProcessPropertyBundleID),
                  !rawBundleID.isEmpty else { continue }
            let appBundleID = Self.canonicalBundleID(rawBundleID)
            if appBundleID == ownBundleID { continue }

            let isPlaying = (CoreAudioUtils.readInt32(process, kAudioProcessPropertyIsRunningOutput) ?? 0) == 1

            var entry = audioByBundle[appBundleID] ?? ([], false)
            entry.ids.append(process)
            entry.playing = entry.playing || isPlaying
            audioByBundle[appBundleID] = entry
        }

        var result: [AudioApp] = []
        for (bundleID, entry) in audioByBundle {
            // Keep apps that are playing now, or already assigned somewhere
            // (so a paused-but-routed app doesn't vanish from its device).
            guard entry.playing || assignments[bundleID] != nil else { continue }

            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first

            // Hide background daemons (CoreSpeech, PowerChime, ...): only
            // Dock-visible apps are listed, unless already assigned.
            guard running?.activationPolicy == .regular || assignments[bundleID] != nil else { continue }

            result.append(AudioApp(
                bundleID: bundleID,
                name: running?.localizedName ?? Self.fallbackName(for: bundleID),
                icon: running?.icon,
                processObjectIDs: entry.ids.sorted()
            ))
        }

        setIfChanged(\.apps, result.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        })

        // Drop assignments for apps that disappeared entirely.
        let known = Set(apps.map(\.bundleID))
        setIfChanged(\.assignments, assignments.filter { known.contains($0.key) })
    }

    /// Maps helper-process bundle IDs to their host app where possible
    /// (e.g. "com.google.Chrome.helper" -> "com.google.Chrome").
    private static func canonicalBundleID(_ bundleID: String) -> String {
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

    // MARK: - Route reconciliation

    /// Builds the desired per-device assignment groups and diffs them
    /// against the active routes: untouched routes keep running, changed
    /// ones are rebuilt, abandoned ones are stopped.
    private func reconcileAll() {
        // Desired state: device UID -> app assignments (only apps that
        // currently have audio processes can be tapped).
        var desired: [String: [DeviceRoute.AppAssignment]] = [:]
        for (bundleID, deviceUID) in assignments {
            guard let app = apps.first(where: { $0.bundleID == bundleID }),
                  !app.processObjectIDs.isEmpty else { continue }
            desired[deviceUID, default: []].append(
                DeviceRoute.AppAssignment(bundleID: bundleID, processObjectIDs: app.processObjectIDs)
            )
        }

        // Stop or rebuild existing routes that no longer match.
        for (deviceUID, route) in activeRoutes {
            if let wanted = desired[deviceUID], route.matches(wanted) {
                route.volume = volume(forDevice: deviceUID)
                desired[deviceUID] = nil   // up to date, nothing to start
            } else {
                route.stop()
                activeRoutes[deviceUID] = nil
            }
        }

        // Start routes for what's left in the desired state.
        for (deviceUID, wanted) in desired {
            let route = DeviceRoute(
                outputDeviceUID: deviceUID,
                assignments: wanted,
                volume: volume(forDevice: deviceUID)
            )
            do {
                try route.start()
                activeRoutes[deviceUID] = route
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                // Revert these assignments so the UI reflects reality.
                for assignment in wanted {
                    assignments[assignment.bundleID] = nil
                }
            }
        }
    }

    // MARK: - Change listeners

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

        // Default input gets its own listener so we can enforce the pin.
        var inputAddr = CoreAudioUtils.address(kAudioHardwarePropertyDefaultInputDevice)
        let inputBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.defaultInputChanged() }
        }
        AudioObjectAddPropertyListenerBlock(CoreAudioUtils.systemObject, &inputAddr, .main, inputBlock)
        listenerBlocks.append((inputAddr, inputBlock))
    }

    private func defaultInputChanged() {
        // Inside the pin window, undo any switch we didn't ask for.
        if let pinned = pinnedInputID,
           let deadline = inputPinDeadline,
           Date() < deadline,
           CoreAudioUtils.defaultInputDeviceID() != pinned {
            CoreAudioUtils.setDefaultInputDevice(pinned)
        }
        refresh()
    }
}
