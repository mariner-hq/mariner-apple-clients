import MarinerKit
import SwiftUI

/// Read-only macOS item detail backed by `ItemDetailStore`. Playback,
/// favorite and download actions are intentionally absent in this milestone.
struct MacItemDetailView: View {
    @MarinerStrings private var strings
    let itemId: String
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.locale) private var locale
    @State private var store = ItemDetailStore()

    var body: some View {
        Group {
            switch store.state {
            case .idle, .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.detail.loadingDetails)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.detail.couldNotLoadTitle,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: { reload(force: true) }
                    )
                }
            case let .loaded(item):
                MacLibraryDetailScroll {
                    content(item)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(store.state.value?.displayTitle ?? "")
        .task(id: itemId) {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.load(itemId: itemId, client: session.client)
        }
        .onChange(of: refreshRevision) { _, _ in
            reload(force: true)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
    }

    private func content(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            MacLibraryDetailHeroView(
                title: item.displayTitle,
                eyebrow: item.showTitle,
                warningBadge: item.needsReview ? strings.detail.needsReviewBadge : nil,
                secondaryBadge: item.hasOverrides ? strings.detail.customized : nil,
                metadata: item.detailMetadata(showingRating: showsRating, locale: locale),
                overview: item.overview,
                backdropPath: item.backdropUrl,
                posterPath: item.posterUrl,
                client: session.client
            )

            if let progress = item.progressFraction {
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    Text(strings.home.continueWatching)
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    MacLibraryProgressLine(value: progress)
                }
            }

            if item.missingSince != nil {
                sourceUnavailableStatus
            }

            MacLibraryGenresSection(genres: item.genres ?? [])

            let rows = detailRows(for: item)
            if !rows.isEmpty || store.technicalInfoError != nil {
                MacLibraryDetailSection(title: strings.detail.details) {
                    MacLibraryDetailCard {
                        VStack(alignment: .leading, spacing: MarinerSpacing.ten) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                if index > 0 {
                                    Divider()
                                        .overlay(MarinerPalette.outlineVariant.opacity(0.35))
                                }
                                MacLibraryInfoRow(label: row.label, value: row.value)
                            }
                            if let technicalError = store.technicalInfoError {
                                MacLibraryInlineErrorView(message: technicalError) {
                                    reloadTechnicalInfo()
                                }
                            }
                        }
                    }
                }
            }

            MacLibraryCreditsSection(
                cast: item.cast ?? [],
                crew: item.crew ?? [],
                client: session.client
            )
        }
    }

    private var sourceUnavailableStatus: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MarinerPalette.warning)
                .accessibilityHidden(true)
            Text(strings.detail.sourceUnavailable)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings.detail.sourceUnavailable)
    }

    private func detailRows(for item: MediaItem) -> [DetailMetadataRow] {
        ItemDetailMetadata.rows(
            item: item,
            technicalSummary: store.technicalInfo?.summary,
            strings: strings,
            locale: locale
        )
    }

    private func reload(force: Bool) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.load(itemId: itemId, client: session.client, force: force)
        }
    }

    private func reloadTechnicalInfo() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.reloadTechnicalInfo(client: session.client)
        }
    }
}
