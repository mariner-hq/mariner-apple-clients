import MarinerKit
import SwiftUI

/// Device list with rename, merge and revoke actions. Lives in its own view so
/// the Account screen stays within the module size budget.
struct AccountDevicesCard: View {
    let client: MarinerClient
    let onUnauthorized: () -> Void
    @State private var devices: [UserDevice] = []
    @State private var errorMessage: String?
    @State private var renamingDevice: UserDevice?
    @State private var renameDeviceName = ""
    @State private var mergePair: MergePair?

    private struct MergePair: Identifiable {
        let id: String
        let source: UserDevice
        let target: UserDevice
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.devicesTitle)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MarinerPalette.textFoam)
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
            }
            if devices.isEmpty, errorMessage == nil {
                ProgressView()
                    .tint(MarinerPalette.accent)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 {
                            Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                        }
                        row(device)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )
            }
        }
        .task { await loadDevices() }
        .alert(
            strings.account.renameDevice,
            isPresented: Binding(
                get: { renamingDevice != nil },
                set: { if !$0 { renamingDevice = nil } }
            )
        ) {
            TextField(strings.account.deviceNamePlaceholder, text: $renameDeviceName)
            Button(strings.account.save) { saveRename() }
            Button(strings.collections.cancel, role: .cancel) { renamingDevice = nil }
        }
        .confirmationDialog(
            strings.account.mergeDevice,
            isPresented: Binding(
                get: { mergePair != nil },
                set: { if !$0 { mergePair = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pair = mergePair {
                Button(
                    "\(strings.account.mergeInto) \(pair.target.displayName)",
                    role: .destructive
                ) {
                    mergePair = nil
                    Task { await merge(pair.source, into: pair.target) }
                }
            }
            Button(strings.collections.cancel, role: .cancel) { mergePair = nil }
        }
    }

    private func row(_ device: UserDevice) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(device.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                Text(String(format: strings.account.sessionCountFormat, device.activeSessionCount))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                Text(device.lastSeenDate, style: .relative)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            Spacer(minLength: 8)
            Menu {
                Button {
                    renameDeviceName = device.name ?? device.displayName
                    renamingDevice = device
                } label: {
                    Label(strings.account.renameDevice, systemImage: "pencil")
                }
                let others = devices.filter { $0.id != device.id }
                if !others.isEmpty {
                    Menu {
                        ForEach(others) { target in
                            Button(target.displayName) {
                                mergePair = MergePair(
                                    id: "\(device.id)-\(target.id)",
                                    source: device,
                                    target: target
                                )
                            }
                        }
                    } label: {
                        Label(strings.account.mergeInto, systemImage: "arrow.triangle.merge")
                    }
                }
                Button(role: .destructive) {
                    Task { await revoke(device) }
                } label: {
                    Label(strings.account.revokeDevice, systemImage: "xmark.circle")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 36, height: 44)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .accessibilityLabel(device.displayName)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func loadDevices() async {
        do {
            devices = try await client.devices()
            errorMessage = nil
        } catch MarinerError.unauthorized {
            onUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveRename() {
        guard let target = renamingDevice else { return }
        let name = renameDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingDevice = nil
        errorMessage = nil
        Task {
            do {
                try await client.renameDevice(id: target.id, name: name.isEmpty ? nil : name)
                await loadDevices()
            } catch MarinerError.unauthorized {
                onUnauthorized()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func merge(_ source: UserDevice, into target: UserDevice) async {
        errorMessage = nil
        do {
            try await client.mergeDevice(id: source.id, targetId: target.id)
            await loadDevices()
        } catch MarinerError.unauthorized {
            onUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func revoke(_ device: UserDevice) async {
        errorMessage = nil
        do {
            try await client.revokeDevice(id: device.id)
            await loadDevices()
        } catch MarinerError.unauthorized {
            onUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
