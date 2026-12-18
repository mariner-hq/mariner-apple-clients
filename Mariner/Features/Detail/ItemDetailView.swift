import MarinerKit
import SwiftUI

/// Movie, episode or music-track detail screen.
struct ItemDetailView: View {
    @MarinerStrings private var strings
    let itemId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerShowsRatingText) private var showsRating
    @State private var store = ItemDetailStore()
    @State private var relatedStore = RelatedTitlesStore()
    @State private var showCollectionsSheet = false
    @State private var showDownloadSheet = false
    @State private var downloadTitle = ""
    @State private var partyStore = PartiesStore()
    @State private var createdParty: PartyDetail?
    @State private var partyError: String?

    private var isStandaloneState: Bool {
        store.state.value == nil
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: isStandaloneState) {
            content
                .marinerContentWidth()
                .padding(.bottom, 32)
        }
        .cinemaScrollSurface()
        .marinerScreenBackground()
        .marinerDetailChrome()
        .task(id: itemId) {
            await store.load(itemId: itemId, client: client)
        }
        .task(id: store.state.value?.id) {
            guard let item = store.state.value else { return }
            await relatedStore.load(item: item, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
        }
        .onChange(of: relatedStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: partyStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .sheet(isPresented: $showCollectionsSheet) {
            AddToCollectionView(target: .item(itemId), client: client)
        }
        .sheet(isPresented: $showDownloadSheet) {
            DownloadOptionsView(itemId: itemId, title: downloadTitle, client: client)
        }
        .sheet(item: $createdParty) { party in
            NavigationStack {
                PartyLobbyView(partyId: party.id, client: client)
                    .marinerDestinations(client: client)
            }
        }
        .alert(
            strings.detail.couldNotLoadTitle,
            isPresented: Binding(
                get: { store.favoriteError != nil || partyError != nil },
                set: {
                    if !$0 {
                        store.clearFavoriteError()
                        partyError = nil
                    }
                }
            )
        ) {
            Button(strings.common.ok, role: .cancel) {
                store.clearFavoriteError()
                partyError = nil
            }
        } message: {
            Text(store.favoriteError ?? partyError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            LoadingStateView(label: strings.detail.loadingDetails)
        case let .failed(message):
            MarinerMessageView(
                title: strings.detail.couldNotLoadTitle,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: {
                    Task { await store.load(itemId: itemId, client: client, force: true) }
                }
            )
        case let .loaded(item):
            ItemDetailContent(
                item: item,
                technicalInfo: store.technicalInfo,
                technicalError: store.technicalInfoError,
                refreshError: store.errorMessage,
                showsRating: showsRating,
                isFavorite: store.isFavorite,
                isUpdatingFavorite: store.isUpdatingFavorite,
                isCreatingParty: partyStore.isActing,
                relatedStore: relatedStore,
                client: client,
                onRetryRefresh: {
                    Task { await store.load(itemId: itemId, client: client, force: true) }
                },
                onRetryRelated: {
                    Task {
                        guard let item = store.state.value else { return }
                        await relatedStore.load(item: item, client: client, force: true)
                    }
                },
                onRetryTechnicalInfo: {
                    Task { await store.reloadTechnicalInfo(client: client) }
                },
                onAddToCollection: { showCollectionsSheet = true },
                onDownload: { title in
                    downloadTitle = title
                    showDownloadSheet = true
                },
                onWatchTogether: {
                    Task {
                        if let party = await partyStore.create(itemId: itemId, client: client) {
                            createdParty = party
                        } else {
                            partyError = partyStore.actionError ?? strings.party.actionFailed
                        }
                    }
                },
                onToggleFavorite: {
                    Task {
                        await store.toggleFavorite(client: client)
                        if store.favoriteError == nil {
                            NotificationCenter.default.post(name: .homeFeedDidChange, object: nil)
                        }
                    }
                }
            )
        }
    }
}

private struct ItemDetailContent: View {
    @MarinerStrings private var strings
    let item: MediaItem
    let technicalInfo: TechnicalInfo?
    let technicalError: String?
    let refreshError: String?
    let showsRating: Bool
    let isFavorite: Bool
    let isUpdatingFavorite: Bool
    let isCreatingParty: Bool
    let relatedStore: RelatedTitlesStore
    let client: MarinerClient
    let onRetryRefresh: () -> Void
    let onRetryRelated: () -> Void
    let onRetryTechnicalInfo: () -> Void
    let onAddToCollection: () -> Void
    let onDownload: (String) -> Void
    let onWatchTogether: () -> Void
    let onToggleFavorite: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.viewerNavigation) private var navigation
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @Environment(\.verticalSizeClass) private var verticalSize

    private var actionColumns: [GridItem] {
        let wideGrid = verticalSize != .compact && navigation == .full && typeSize <= .large
        let count = typeSize.isAccessibilitySize ? 1 : (wideGrid ? 4 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if let refreshError {
                MarinerInlineErrorView(message: refreshError, retry: onRetryRefresh)
                    .padding(.horizontal, layout.density.screenMargin)
            }

            DetailHeroView(
                title: item.displayTitle,
                eyebrow: item.showTitle,
                metadata: item.detailMetadata(showingRating: showsRating, locale: locale),
                overview: item.overview,
                backdropPath: item.backdropUrl,
                posterPath: item.posterUrl,
                client: client
            ) {
                VStack(spacing: MarinerSpacing.md) {
                    if let progress = item.progressFraction {
                        WatchTimeline(fraction: progress, duration: item.durationSeconds,
                                      label: strings.home.continueWatching)
                    }
                    NavigationLink(value: AppRoute.player(item.id)) {
                        MediaActionLabel(title: strings.common.play, symbol: "play.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.playNamed(item.displayTitle))
                    LazyVGrid(columns: actionColumns, spacing: 12) {
                        FavoriteButton(isFavorite: isFavorite, isUpdating: isUpdatingFavorite, action: onToggleFavorite)
                        if navigation == .full {
                            DetailActionButton(title: strings.downloads.download, icon: "arrow.down.circle") {
                                onDownload(item.displayTitle)
                            }
                        }
                        DetailActionButton(title: strings.collections.addToCollection, icon: "rectangle.stack.badge.plus",
                                           perform: onAddToCollection)
                        if navigation == .full {
                            DetailActionButton(title: strings.party.start, icon: "person.2", busy: isCreatingParty,
                                               perform: onWatchTogether)
                        }
                    }
                }
                .frame(maxWidth: 540)
            }

            GenreChipRow(genres: item.genres ?? [])

            CastCrewSectionView(cast: item.cast ?? [], crew: item.crew ?? [], client: client)
            TrailersSectionView(trailers: item.trailers ?? [])

            if !detailRows.isEmpty {
                DetailSectionView(title: strings.detail.details) {
                    DetailCardView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(detailRows.enumerated()), id: \.offset) { index, row in
                                if index > 0 {
                                    Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                                }
                                DetailInfoRow(label: row.label, value: row.value)
                            }
                        }
                    }
                }
            }

            if technicalInfo != nil || technicalError != nil {
                PlaybackInfoSectionView(
                    technicalInfo: technicalInfo,
                    errorMessage: technicalError,
                    retry: onRetryTechnicalInfo
                )
            }

            RelatedTitlesSectionView(
                store: relatedStore,
                client: client,
                onRetry: onRetryRelated
            )
        }
    }

    private var detailRows: [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let tagline = item.tagline?.trimmedNonEmpty {
            rows.append((strings.detail.tagline, tagline))
        }
        if let releaseDate = item.releaseDate?.trimmedNonEmpty {
            rows.append((strings.detail.released, releaseDate))
        }
        if let status = item.status?.trimmedNonEmpty {
            rows.append((strings.detail.status, status))
        }
        if let code = MediaFormatting.episodeCode(
            season: item.seasonNumber,
            episode: item.episodeNumber,
            locale: locale
        ) {
            rows.append((strings.detail.episode, code))
        }
        if let companies = item.companies?.map(\.name), !companies.isEmpty {
            rows.append((strings.detail.studio, companies.joined(separator: ", ")))
        }
        return rows
    }
}

private struct PlaybackInfoSectionView: View {
    @MarinerStrings private var strings
    let technicalInfo: TechnicalInfo?
    let errorMessage: String?
    let retry: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        DetailSectionView(title: strings.detail.playback) {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                if let technicalInfo {
                    playbackCard(technicalInfo)
                }
                if let errorMessage {
                    MarinerInlineErrorView(message: errorMessage, retry: retry)
                }
            }
        }
    }

    private func playbackCard(_ technicalInfo: TechnicalInfo) -> some View {
        let plan = PlaybackPlanner.plan(for: technicalInfo)
        return DetailCardView {
            VStack(alignment: .leading, spacing: 6) {
                Text(plan.mode == .direct ? strings.player.directPlay : strings.player.adaptiveStream)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.accent)
                if let summary = technicalLine(technicalInfo.summary) {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
            }
        }
    }

    private func technicalLine(_ summary: TechnicalSummary?) -> String? {
        guard let summary else { return nil }
        var parts: [String] = []
        if let video = summary.videoCodec?.trimmedNonEmpty { parts.append(video.uppercased()) }
        if let audio = summary.audioCodec?.trimmedNonEmpty { parts.append(audio.uppercased()) }
        if let width = summary.resolutionWidth, let height = summary.resolutionHeight {
            parts.append("\(width)x\(height)")
        }
        if let duration = summary.durationSeconds, duration > 0 {
            if let runtime = MediaFormatting.runtimeText(minutes: Int(duration / 60), locale: locale) {
                parts.append(runtime)
            }
        }
        return parts.isEmpty ? nil : MediaFormatting.metadataLine(parts, locale: locale)
    }
}
