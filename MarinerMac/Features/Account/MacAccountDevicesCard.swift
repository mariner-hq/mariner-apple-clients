import MarinerKit
import SwiftUI

/// Device activity wording for the macOS Account list. The shared helper
/// prefixes every status with "Last active", which reads "Last active Active
/// now" for a device seen inside the active window; the Mac list shows the
/// active status on its own while preserving the shared wording otherwise.
enum MacAccountDeviceActivity {
    static func label(
        for device: UserDevice,
        strings: AppStrings,
        now: Date = Date(),
        locale: Locale = .current
    ) -> String {
        if device.isActiveNow(now: now) {
            return strings.account.activeNow
        }
        return device.lastActiveText(strings: strings, now: now, locale: locale)
    }
}

/// Device list for the macOS Account destination with rename, merge and
/// revoke actions through the shared `DevicesStore`. Merge requires explicit
/// confirmation; every mutation refreshes the authoritative server listing.
struct MacAccountDevicesCard: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let devices: DevicesStore
    @Environment(SessionStore.self) private var store
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var renamingDevice: UserDevice?
    @State private var renameDeviceName = ""
    @State private var mergePair: MergePair?

    private struct MergePair: Identifiable {
        let id: String
        let source: UserDevice
        let target: UserDevice
    }

    var body: some View {
        MacAccountSection(title: strings.account.devicesTitle) {
            if let errorMessage = devices.errorMessage, !devices.devices.isEmpty {
                Text(errorMessage)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if devices.devices.isEmpty {
                emptyState
            } else {
                MacAccountChoiceGroup {
                    ForEach(Array(devices.devices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 {
                            MacAccountDivider()
                        }
                        row(device)
                    }
                }
            }
        }
        .task(id: session.client.cacheNamespace) {
            _ = await MacAccountActions.loadDevices(
                devices: devices,
                store: store,
                client: session.client
            )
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

    @ViewBuilder
    private var emptyState: some View {
        if !devices.hasLoaded || (devices.isLoading && devices.errorMessage == nil) {
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.common.loading)
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .padding(.vertical, MarinerSpacing.xs)
            .accessibilityElement(children: .combine)
        } else if let errorMessage = devices.errorMessage {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                Text(errorMessage)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
                Button(strings.common.tryAgain) {
                    Task { await reload() }
                }
                .buttonStyle(MacAccountSecondaryButtonStyle())
                .accessibilityLabel(strings.common.tryAgain)
            }
        } else {
            Text(strings.account.devicesEmpty)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ device: UserDevice) -> some View {
        let isBusy = devices.isMutating(id: device.id)
        let others = devices.devices.filter { $0.id != device.id }
        return HStack(alignment: .top, spacing: MarinerSpacing.ten) {
            VStack(alignment: .leading, spacing: 3) {
                Text(device.displayName)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                if let hardware = device.platformBrowserText {
                    Text(hardware)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let lastActive = MacAccountDeviceActivity.label(
                        for: device,
                        strings: strings,
                        now: context.date,
                        locale: locale
                    )
                    let sessions = String(
                        format: strings.account.sessionCountFormat,
                        device.activeSessionCount
                    )
                    Text("\(lastActive) · \(sessions)")
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: MarinerSpacing.sm)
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
        .padding(.horizontal, layout.density.cardPadding)
        .padding(.vertical, MarinerSpacing.ten)
    }

    private func reload() async {
        _ = await MacAccountActions.loadDevices(
            devices: devices,
            store: store,
            client: session.client
        )
    }

    private func saveRename() {
        guard let target = renamingDevice else { return }
        let name = renameDeviceName
        renamingDevice = nil
        Task {
            _ = await MacAccountActions.renameDevice(
                id: target.id,
                name: name,
                devices: devices,
                store: store,
                client: session.client
            )
        }
    }

    private func merge(_ source: UserDevice, into target: UserDevice) async {
        _ = await MacAccountActions.mergeDevice(
            id: source.id,
            into: target.id,
            devices: devices,
            store: store,
            client: session.client
        )
    }

    private func revoke(_ device: UserDevice) async {
        _ = await MacAccountActions.revokeDevice(
            id: device.id,
            devices: devices,
            store: store,
            client: session.client
        )
    }
}
