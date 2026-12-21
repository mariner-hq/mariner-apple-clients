import MarinerKit
import SwiftUI

/// Lists prepared copies, polls active preparations and offers offline playback
/// once the file has been saved locally.
struct DownloadsView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var store
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @State private var pendingDeletion: DownloadItem?
    @State private var deletingId: String?

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .marinerContentWidth()
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .refreshable {
            await store.refresh(client: client)
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.downloads.title)
        .task {
            await store.load(client: client)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await store.refresh(client: client) }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .confirmationDialog(
            strings.downloadDeleteTitle(pendingDeletion?.title ?? ""),
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { presented in
                    if !presented, deletingId == nil { pendingDeletion = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { _ in
            Button(strings.downloads.delete, role: .destructive) {
                if let download = pendingDeletion {
                    delete(download)
                }
            }
            Button(strings.downloads.cancel, role: .cancel) {
                pendingDeletion = nil
            }
        } message: { _ in
            Text(strings.downloads.deleteBody)
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.items.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.items.isEmpty {
            MarinerMessageView(
                title: strings.downloads.downloadsFailed,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.items.isEmpty {
            MarinerMessageView(
                title: strings.downloads.emptyTitle,
                message: strings.downloads.emptyMessage
            )
        } else {
            VStack(spacing: 10) {
                if let error = store.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: layout.density.rowSpacing)],
                          spacing: layout.density.rowSpacing) {
                    ForEach(store.items) { download in
                        downloadRow(download)
                    }
                }
            }
        }
    }

    private func downloadRow(_ download: DownloadItem) -> some View {
        let busy = store.busyIds.contains(download.id) || deletingId == download.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: store.isSaved(download) ? "checkmark.circle.fill" : iconName(download.status))
                    .font(MarinerTypography.iconTitle2)
                    .foregroundStyle(download.isFailed ? MarinerPalette.error : MarinerPalette.accent)
                    .frame(width: 42, height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                            .fill((download.isFailed ? MarinerPalette.error : MarinerPalette.accent).opacity(0.12))
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(download.title)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .lineLimit(2)
                    Text(metadataText(download))
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if download.isAwaitingPlayback {
                        Text(strings.downloads.waitingForPlayback)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(MarinerPalette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let error = download.error, !error.isEmpty {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.error)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }

            if download.isActive && !download.isAwaitingPlayback {
                if let percent = progressFraction(download) {
                    ProgressView(value: percent)
                        .tint(MarinerPalette.accent)
                        .accessibilityLabel(strings.downloads.progressLabel)
                } else {
                    ProgressView()
                        .tint(MarinerPalette.accent)
                        .accessibilityLabel(strings.downloads.progressLabel)
                }
            } else if store.downloadingIds.contains(download.id) {
                HStack(spacing: 8) {
                    ProgressView().tint(MarinerPalette.accent)
                    Text(strings.downloads.saving)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
            }

            if deletingId == download.id {
                HStack(spacing: 8) {
                    ProgressView().tint(MarinerPalette.accent)
                    Text(strings.downloads.deleting)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                .frame(minHeight: 44)
            } else {
                let actions = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: MarinerSpacing.sm))
                    : AnyLayout(HStackLayout(spacing: MarinerSpacing.md))
                actions {
                    if download.isReady || store.isSaved(download) {
                        if store.isSaved(download) {
                            NavigationLink {
                                PlayerRouteLauncher(
                                    itemId: download.mediaItemId,
                                    client: client,
                                    downloadID: download.id
                                )
                            } label: {
                                MediaActionLabel(title: strings.downloads.playOffline, symbol: "play.fill")
                            }
                            .buttonStyle(.plain)
                        } else if !store.downloadingIds.contains(download.id) {
                            Button(strings.downloads.download) {
                                Task { await store.save(download, client: client) }
                            }
                            .frame(minHeight: 44)
                            .disabled(busy)
                        }
                    }
                    Spacer(minLength: 0)
                    if download.isActive {
                        Button(strings.downloads.cancel) {
                            Task { await store.cancel(download, client: client) }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .frame(minHeight: 44)
                        .disabled(busy)
                        .accessibilityLabel("\(strings.downloads.cancel), \(download.title)")
                    }
                    if download.isFailed {
                        Button(strings.downloads.retry) {
                            Task { await store.retry(download, client: client) }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MarinerPalette.accent)
                        .frame(minHeight: 44)
                        .disabled(busy)
                        .accessibilityLabel("\(strings.downloads.retry), \(download.title)")
                    }
                    Button(strings.downloads.delete) {
                        pendingDeletion = download
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MarinerPalette.error)
                    .frame(minHeight: 44)
                    .disabled(busy)
                    .accessibilityLabel("\(strings.downloads.delete), \(download.title)")
                }
            }
        }
        .padding(MarinerSpacing.compact)
        .background(LinearGradient(colors: [MarinerPalette.accent.opacity(store.isSaved(download) ? 0.13 : 0), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .modifier(ArtworkFrame())
    }

    private func delete(_ download: DownloadItem) {
        guard deletingId == nil else { return }
        deletingId = download.id
        pendingDeletion = nil
        Task {
            await store.delete(download, client: client)
            deletingId = nil
        }
    }

    private func metadataText(_ download: DownloadItem) -> String {
        var parts: [String] = [strings.downloadStatus(download.status)]
        let tier = download.tierName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tier.isEmpty { parts.append(tier.uppercased()) }
        if !download.formatLabel.isEmpty { parts.append(download.formatLabel) }
        parts.append(
            download.hasFinalSize
                ? download.byteCountText
                : strings.downloadEstimatedSize(download.byteCountText)
        )
        if let device = download.deviceLabel?.trimmedNonEmpty {
            parts.append(device)
        }
        if download.isReady {
            if let expiry = download.readyExpiryDate {
                parts.append(strings.downloadExpiresOn(expiryText(expiry)))
            } else {
                parts.append(strings.downloads.noExpiry)
            }
        }
        return parts.joined(separator: " · ")
    }

    private func expiryText(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)
        )
    }

    private func progressFraction(_ download: DownloadItem) -> Double? {
        if let percent = download.progress?.percent {
            return max(0, min(1, percent / 100))
        }
        if let done = download.progress?.done, let total = download.progress?.total, total > 0 {
            return max(0, min(1, Double(done) / Double(total)))
        }
        return nil
    }

    private func iconName(_ status: String) -> String {
        switch status {
        case "ready": "arrow.down.circle.fill"
        case "failed": "exclamationmark.triangle.fill"
        case "cancelled": "xmark.circle.fill"
        case "waiting": "clock.fill"
        default: "arrow.down.circle"
        }
    }
}
