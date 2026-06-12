import SwiftUI
import AppKit

public struct ContentView: View {
    @EnvironmentObject private var controller: AudioController

    /// Measured natural height of the scroll content (see onGeometryChange).
    @State private var scrollContentHeight: CGFloat = 0

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    // 1. Output: click a device to make it the system default.
                    sectionLabel("Output")
                    ForEach(controller.devices) { device in
                        DeviceRow(device: device) {
                            controller.setDefaultDevice(device)
                        }
                    }

                    // Shown only while something is capturing the microphone.
                    if controller.micInUse {
                        Divider().padding(.vertical, 6)
                        sectionLabel("Input")
                        ForEach(controller.inputDevices) { device in
                            DeviceRow(device: device) {
                                controller.setDefaultInput(device)
                            }
                        }
                    }

                    // 2. Apps: choose the output for each playing app.
                    Divider().padding(.vertical, 6)
                    sectionLabel("Apps")
                    if controller.apps.isEmpty {
                        Text("No apps playing audio")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(controller.apps) { app in
                            AppAssignmentRow(app: app)
                        }
                    }

                    // 3. Volume for each routed device.
                    if !controller.routedDevices.isEmpty {
                        Divider().padding(.vertical, 6)
                        sectionLabel("Volumes")
                        ForEach(controller.routedDevices) { device in
                            RoutedDeviceVolumeRow(device: device)
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 8)
                // Report the content's real height so the panel hugs it
                // exactly — no estimates, no leftover gap.
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newValue in
                    // Ignore sub-point jitter, and resize without animating —
                    // otherwise every click makes the panel "breathe".
                    guard abs(newValue - scrollContentHeight) > 1 else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        scrollContentHeight = newValue
                    }
                }
            }
            .frame(height: min(scrollContentHeight, 520))

            if let error = controller.lastError {
                Divider()
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(8)
            }

            Divider()
            footer
        }
        .frame(width: 340)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sound").font(.headline)

            // Master volume of the default output device, like the native widget.
            SoundSlider(
                get: { Double(controller.systemVolume ?? 1) },
                set: { controller.setSystemVolume(Float($0)) }
            )
            .disabled(controller.systemVolume == nil)

            // While the mic is live: input gain, aligned under the output slider.
            if controller.micInUse {
                SoundSlider(
                    leadingSymbol: "mic",
                    trailingSymbol: "mic.fill",
                    get: { Double(controller.inputVolume ?? 1) },
                    set: { controller.setInputVolume(Float($0)) }
                )
                .disabled(controller.inputVolume == nil)
            }
        }
        .padding(16)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            ButtonOnList(title: "Sound settings...", action: controller.openSoundSettings)
            ButtonOnList(title: "MIDI options", action: controller.openAudioMIDISetup)
        }
        .padding(.vertical, 4)
    }
}

/// Device row (Output and Input sections): hover-highlighted, click runs
/// `select`. The default device is tinted with the accent color.
private struct DeviceRow: View {
    let device: OutputDevice
    let select: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button {
            select()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: device.symbolName)
                    .foregroundStyle(device.isDefault ? Color.accentColor : .primary)
                    .frame(width: 20)
                Text(device.name)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.1) : .clear)
            )
            .contentShape(Rectangle())
            .animation(.easeInOut(duration: 0.12), value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .padding(.horizontal, 4)
    }
}

/// Apps section row: app icon + name, with a menu to pick its output.
private struct AppAssignmentRow: View {
    @EnvironmentObject private var controller: AudioController
    let app: AudioApp

    var body: some View {
        HStack(spacing: 8) {
            appIcon
            Text(app.name)
                .lineLimit(1)
            Spacer(minLength: 8)
            Menu {
                Button("Default") {
                    controller.assign(app.bundleID, to: nil)
                }
                Divider()
                ForEach(controller.devices) { device in
                    Button(device.name) {
                        controller.assign(app.bundleID, to: device.uid)
                    }
                }
            } label: {
                Text(controller.assignedDeviceName(for: app.bundleID) ?? "Default")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var appIcon: some View {
        if let icon = app.icon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "app.dashed")
                .frame(width: 18, height: 18)
        }
    }
}

/// Routed-devices section row: device + its volume slider.
private struct RoutedDeviceVolumeRow: View {
    @EnvironmentObject private var controller: AudioController
    let device: OutputDevice

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: device.symbolName)
                .frame(width: 20)
            Text(device.name)
                .font(.callout)
                .lineLimit(1)
                .frame(width: 100, alignment: .leading)
            SoundSlider(
                get: { Double(controller.volume(forDevice: device.uid)) },
                set: { controller.setVolume(Float($0), forDevice: device.uid) }
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

#Preview {
    ContentView()
        .environmentObject(AudioController())
}
