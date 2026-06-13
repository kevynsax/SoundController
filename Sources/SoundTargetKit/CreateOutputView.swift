import SwiftUI
import CoreAudio

struct CreateOutputView: View {
    @EnvironmentObject private var controller: AudioController
    var editing: OutputDevice?
    let onBack: () -> Void

    @State private var name = ""
    @State private var selectedIDs: [AudioObjectID] = []

    private static let maxBluetoothDevices = 2

    private var selectableDevices: [OutputDevice] {
        controller.devices.filter { $0.transport != kAudioDeviceTransportTypeAggregate }
    }

    private var selectedBluetoothCount: Int {
        selectableDevices
            .filter { selectedIDs.contains($0.id) && isBluetooth($0) }
            .count
    }

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && selectedIDs.count >= 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            VStack(alignment: .leading, spacing: 8) {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                Text("Devices")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)

                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(selectableDevices) { device in
                            deviceRow(device)
                        }
                    }
                }
                .frame(height: min(CGFloat(selectableDevices.count) * 30 + 8, 280))

                if selectedBluetoothCount >= Self.maxBluetoothDevices {
                    Text("Maximum of \(Self.maxBluetoothDevices) Bluetooth devices.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 10)

            Divider()
            footer
        }
        .frame(width: 340)
        .onAppear {
            if let editing {
                name = editing.name
                selectedIDs = (controller.aggregateSubDevices[editing.uid] ?? []).map(\.id)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.borderless)
            .help("Back")
            Text(editing == nil ? "Create new output" : "Edit output")
                .font(.headline)
            Spacer()
            if let editing {
                Button {
                    controller.destroyMultiOutput(editing)
                    onBack()
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .help("Delete this output")
            }
        }
        .padding(16)
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button(editing == nil ? "Create" : "Save") {
                let ordered = selectableDevices
                    .filter { selectedIDs.contains($0.id) }
                    .sorted { selectedIDs.firstIndex(of: $0.id)! < selectedIDs.firstIndex(of: $1.id)! }
                let trimmedName = name.trimmingCharacters(in: .whitespaces)
                let uids = ordered.map(\.uid)

                let success: Bool
                if let editing {
                    success = controller.updateMultiOutput(editing, name: trimmedName, deviceUIDs: uids)
                } else {
                    success = controller.createMultiOutput(name: trimmedName, deviceUIDs: uids)
                }
                if success { onBack() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canCreate)
        }
        .padding(12)
    }

    private func deviceRow(_ device: OutputDevice) -> some View {
        let isSelected = selectedIDs.contains(device.id)
        let isLocked = !isSelected
            && isBluetooth(device)
            && selectedBluetoothCount >= Self.maxBluetoothDevices

        return Button {
            if isSelected {
                selectedIDs.removeAll { $0 == device.id }
            } else {
                selectedIDs.append(device.id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: device.symbolName)
                    .frame(width: 20)
                Text(device.name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
        .opacity(isLocked ? 0.4 : 1)
        .padding(.horizontal, 4)
    }

    private func isBluetooth(_ device: OutputDevice) -> Bool {
        device.transport == kAudioDeviceTransportTypeBluetooth
            || device.transport == kAudioDeviceTransportTypeBluetoothLE
    }
}
