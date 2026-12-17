import MarinerKit
import SwiftUI

/// Lists prepared copies, polls active preparations and offers offline playback
/// once the file has been saved locally.
struct DownloadsView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var store

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.downloads.title)
        .task {
            await store.load(client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.items.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.items.isEmpty {
            MarinerMessageView(
                title: strings.downloads.couldNotLoad,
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
                }
                ForEach(store.items) { download in
                    downloadRow(download)
                }
            }
        }
    }

    private func downloadRow(_ download: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: iconName(download.status))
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
                    Text([strings.downloadStatus(download.status), download.tierName.uppercased(), download.byteCountText]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(2)
                    if let error = download.error, !error.isEmpty {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.error)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }

            if download.isActive {
                if let percent = progressFraction(download) {
                    ProgressView(value: percent)
                        .tint(MarinerPalette.accent)
                        .accessibilityLabel(strings.downloads.statusPreparing)
                } else {
                    ProgressView()
                        .tint(MarinerPalette.accent)
                }
            } else if store.downloadingIds.contains(download.id) {
                HStack(spacing: 8) {
                    ProgressView().tint(MarinerPalette.accent)
                    Text(strings.downloads.saving)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
            }

            HStack(spacing: 10) {
                if download.isReady || store.isSaved(download) {
                    if store.isSaved(download) {
                        NavigationLink {
                            PlayerView(itemId: download.mediaItemId, client: client, downloadID: download.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                Text(strings.downloads.playOffline)
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MarinerPalette.accent)
                            .padding(.horizontal, MarinerSpacing.md)
                            .frame(minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                    .fill(MarinerPalette.accent.opacity(0.12))
                            )
                        }
                        .buttonStyle(.plain)
                    } else if !store.downloadingIds.contains(download.id) {
                        Button(strings.downloads.download) {
                            Task { await store.save(download, client: client) }
                        }
                        .frame(minHeight: 44)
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
                }
                if download.isFailed {
                    Button(strings.downloads.retry) {
                        Task { await store.retry(download, client: client) }
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MarinerPalette.accent)
                    .frame(minHeight: 44)
                }
                Button(strings.downloads.delete) {
                    Task { await store.delete(download, client: client) }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MarinerPalette.error)
                .frame(minHeight: 44)
            }
        }
        .padding(MarinerSpacing.compact)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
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
