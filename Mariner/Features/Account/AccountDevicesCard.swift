import MarinerKit
import SwiftUI

/// Device list with rename, merge and revoke actions. Lives in its own view so
/// the Account screen stays within the module size budget.
struct AccountDevicesCard: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    let onUnauthorized: () -> Void
    @Environment(DevicesStore.self) private var store
    @State private var didLoad = false
    @State private var renamingDevice: UserDevice?
    @State private var renameDeviceName = ""
    @State private var mergePair: MergePair?
    @Environment(\.locale) private var locale

    private struct MergePair: Identifiable {
        let id: String
        let source: UserDevice
        let target: UserDevice
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.devicesTitle)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)

            if let errorMessage = store.errorMessage, !store.devices.isEmpty {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.devices.isEmpty {
                if !didLoad || (store.isLoading && store.errorMessage == nil) {
                    ProgressView()
                        .tint(MarinerPalette.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, MarinerSpacing.xs)
                } else if let errorMessage = store.errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            Task { await reload() }
                        } label: {
                            Text(strings.common.tryAgain)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                } else {
                    Text(strings.account.devicesEmpty)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.devices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 {
                            Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                        }
                        row(device)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )
            }
        }
        .task {
            await store.load(client: client)
            didLoad = true
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { onUnauthorized() }
        }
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
        let isBusy = store.isMutating(id: device.id)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(device.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                if let hardware = device.platformBrowserText {
                    Text(hardware)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let lastActive = device.lastActiveText(
                        strings: strings,
                        now: context.date,
                        locale: locale
                    )
                    Text("\(lastActive) · \(String(format: strings.account.sessionCountFormat, device.activeSessionCount))")
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(strings.common.loading)
            }
            Menu {
                Button {
                    renameDeviceName = device.name ?? device.displayName
                    renamingDevice = device
                } label: {
                    Label(strings.account.renameDevice, systemImage: "pencil")
                }
                .disabled(isBusy)
                let others = store.devices.filter { $0.id != device.id }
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
                    .disabled(isBusy)
                }
                Button(role: .destructive) {
                    Task { await revoke(device) }
                } label: {
                    Label(
                        isBusy ? strings.account.revokingDevice : strings.account.revokeDevice,
                        systemImage: "xmark.circle"
                    )
                }
                .disabled(isBusy)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .disabled(isBusy)
            .accessibilityLabel(String(format: strings.account.deviceActionsFormat, device.displayName))
        }
        .padding(.horizontal, MarinerSpacing.compact)
        .padding(.vertical, MarinerSpacing.ten)
    }

    private func reload() async {
        await store.load(client: client)
        didLoad = true
    }

    private func saveRename() {
        guard let target = renamingDevice else { return }
        let name = renameDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingDevice = nil
        Task { _ = await store.rename(id: target.id, name: name.isEmpty ? nil : name, client: client) }
    }

    private func merge(_ source: UserDevice, into target: UserDevice) async {
        _ = await store.merge(id: source.id, into: target.id, client: client)
    }

    private func revoke(_ device: UserDevice) async {
        _ = await store.revoke(id: device.id, client: client)
    }
}
