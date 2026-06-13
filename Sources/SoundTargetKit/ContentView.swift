import SwiftUI
import AppKit
import CoreAudio

public struct ContentView: View {
    @EnvironmentObject private var controller: AudioController

    @State private var scrollContentHeight: CGFloat = 0
    @State private var showingCreateOutput = false
    @State private var editingDevice: OutputDevice?

    public init() {}

    public var body: some View {
        Group {
            if showingCreateOutput {
                CreateOutputView(editing: editingDevice) {
                    showingCreateOutput = false
                    editingDevice = nil
                }
            } else {
                mainView
            }
        }
        .frame(width: 340)
    }

    private var mainView: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        sectionLabel("Output")
                        Spacer()
                        Button {
                            showingCreateOutput = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.borderless)
                        .padding(.trailing, 12)
                        .help("Create a multi-output device")
                    }
                    ForEach(controller.devices) { device in
                        DeviceRow(
                            device: device,
                            select: { controller.setDefaultDevice(device) },
                            onEdit: device.transport == kAudioDeviceTransportTypeAggregate
                                ? {
                                    editingDevice = device
                                    showingCreateOutput = true
                                }
                                : nil
                        )
                    }

                    if controller.micInUse {
                        Divider().padding(.vertical, 6)
                        sectionLabel("Input")
                        ForEach(controller.inputDevices) { device in
                            DeviceRow(device: device) {
                                controller.setDefaultInput(device)
                            }
                        }
                    }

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

                    if !controller.routedDevices.isEmpty {
                        Divider().padding(.vertical, 6)
                        sectionLabel("Volumes")
                        ForEach(controller.routedDevices) { device in
                            if let members = controller.aggregateSubDevices[device.uid],
                               !members.isEmpty {
                                ForEach(members) { sub in
                                    RoutedDeviceVolumeRow(
                                        device: sub,
                                        get: { Double(controller.hardwareVolume(for: sub.id) ?? 1) },
                                        set: { controller.setHardwareVolume(Float($0), for: sub) }
                                    )
                                }
                            } else {
                                RoutedDeviceVolumeRow(
                                    device: device,
                                    get: { Double(controller.volume(forDevice: device.uid)) },
                                    set: { controller.setVolume(Float($0), forDevice: device.uid) }
                                )
                            }
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 8)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newValue in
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

            if controller.defaultSubDevices.isEmpty {
                SoundSlider(
                    get: { Double(controller.systemVolume ?? 1) },
                    set: { controller.setSystemVolume(Float($0)) }
                )
                .disabled(controller.systemVolume == nil)
            } else {
                ForEach(controller.defaultSubDevices) { sub in
                    HStack(spacing: 8) {
                        Text(sub.name)
                            .font(.caption)
                            .lineLimit(1)
                            .frame(width: 90, alignment: .leading)
                        SoundSlider(
                            leadingSymbol: sub.symbolName,
                            get: { Double(controller.hardwareVolume(for: sub.id) ?? 1) },
                            set: { controller.setHardwareVolume(Float($0), for: sub) }
                        )
                        .disabled(controller.hardwareVolume(for: sub.id) == nil)
                    }
                }
            }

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
        }
        .padding(.vertical, 4)
    }
}

private struct DeviceRow: View {
    let device: OutputDevice
    let select: () -> Void
    var onEdit: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Edit this output")
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovering ? Color.primary.opacity(0.1) : .clear)
        )
        .animation(.easeInOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
        .padding(.horizontal, 4)
    }
}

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
                    controller.assign(app.id, to: nil)
                }
                Divider()
                ForEach(controller.devices) { device in
                    Button(device.name) {
                        controller.assign(app.id, to: device.uid)
                    }
                }
            } label: {
                Text(controller.assignedDeviceName(for: app.id) ?? "Default")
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

private struct RoutedDeviceVolumeRow: View {
    let device: OutputDevice
    let get: () -> Double
    let set: (Double) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: device.symbolName)
                .frame(width: 20)
            Text(device.name)
                .font(.callout)
                .lineLimit(1)
                .frame(width: 100, alignment: .leading)
            SoundSlider(get: get, set: set)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

#Preview {
    ContentView()
        .environmentObject(AudioController())
}
