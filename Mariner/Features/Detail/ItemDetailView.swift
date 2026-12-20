import MarinerKit
import SwiftUI

/// Movie, episode or music-track detail screen.
struct ItemDetailView: View {
    @MarinerStrings private var strings
    let itemId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(HomeStore.self) private var homeStore: HomeStore?
    @Environment(DownloadsStore.self) private var downloads
    @Environment(PartyDiscoveryStore.self) private var discovery
    @Environment(\.viewerNavigation) private var navigation
    @Environment(\.marinerShowsRatingText) private var showsRating
    @State private var store = ItemDetailStore()
    @State private var showCollectionsSheet = false
    @State private var showDownloadSheet = false
    @State private var showSubtitlesSheet = false
    @State private var downloadTitle = ""
    @State private var partyStore = PartiesStore()
    @State private var partyDestination: ItemDetailPartyDestination?
    @State private var partyError: String?

    private var partyDiscoveryKey: String? {
        guard case let .loaded(item) = store.state else { return nil }
        guard PartyDiscoveryPolicy.itemDetailEligible(
            fullNavigation: navigation == .full,
            authExpired: discovery.authExpired,
            canTogether: eligibility(for: item).canTogether
        ) else { return nil }
        return "\(itemId)|\(item.id)"
    }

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
        .task(id: partyDiscoveryKey) {
            guard partyDiscoveryKey != nil else { return }
            await discovery.refresh(client: client)
        }
        .task(id: itemId) {
            await downloads.restoreLocalCopies()
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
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
        .sheet(isPresented: $showSubtitlesSheet) {
            SubtitleManagementSheet(
                itemId: itemId,
                itemTitle: store.state.value?.displayTitle ?? "",
                itemFps: store.technicalInfo?.summary?.videoFrameRate,
                client: client
            )
        }
        .sheet(item: $partyDestination, onDismiss: {
            guard partyDiscoveryKey != nil else { return }
            Task { await discovery.refresh(client: client) }
        }) { destination in
            NavigationStack {
                PartyLobbyView(partyId: destination.id, client: client)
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
                eligibility: eligibility(for: item),
                offlineDownloadID: localDownloadID(for: item.id),
                canHaveSubtitles: canHaveSubtitles(for: item),
                existingParty: discovery.party(forItem: itemId),
                showsRating: showsRating,
                isFavorite: store.isFavorite,
                isUpdatingFavorite: store.isUpdatingFavorite,
                isCreatingParty: partyStore.isActing,
                client: client,
                onRetryRefresh: {
                    Task { await store.load(itemId: itemId, client: client, force: true) }
                },
                onRetryTechnicalInfo: {
                    Task { await store.reloadTechnicalInfo(client: client) }
                },
                onAddToCollection: { showCollectionsSheet = true },
                onDownload: { title in
                    downloadTitle = title
                    showDownloadSheet = true
                },
                onSubtitles: { showSubtitlesSheet = true },
                onWatchTogether: { handleTogetherAction() },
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

    private func libraryType(for item: MediaItem) -> String? {
        guard case let .loaded(feed) = homeStore?.state else { return nil }
        return feed.libraries.first { $0.id == item.libraryId }?.type
    }

    private func canHaveSubtitles(for item: MediaItem) -> Bool {
        if let type = libraryType(for: item) {
            return type == "movie" || type == "tv"
        }
        return !eligibility(for: item).isMusic
    }

    private func localDownloadID(for itemId: String) -> String? {
        downloads.items.first { download in
            download.mediaItemId == itemId
                && downloads.localURL(for: itemId, downloadID: download.id) != nil
        }?.id
    }

    private func eligibility(for item: MediaItem) -> ItemActionEligibility {
        ItemActionEligibility(
            item: item,
            libraryType: libraryType(for: item),
            hasLocalCopy: localDownloadID(for: item.id) != nil
        )
    }

    private func handleTogetherAction() {
        if let party = discovery.party(forItem: itemId) {
            partyDestination = ItemDetailPartyDestination(id: party.id)
            return
        }
        partyError = nil
        Task {
            if let party = await partyStore.create(itemId: itemId, client: client) {
                discovery.apply(party, client: client)
                partyDestination = ItemDetailPartyDestination(id: party.id)
            } else {
                partyError = partyStore.actionError ?? strings.party.actionFailed
            }
        }
    }
}

private struct ItemDetailPartyDestination: Identifiable {
    let id: String
}

private struct ItemDetailContent: View {
    @MarinerStrings private var strings
    let item: MediaItem
    let technicalInfo: TechnicalInfo?
    let technicalError: String?
    let refreshError: String?
    let eligibility: ItemActionEligibility
    let offlineDownloadID: String?
    let canHaveSubtitles: Bool
    let existingParty: PartySummary?
    let showsRating: Bool
    let isFavorite: Bool
    let isUpdatingFavorite: Bool
    let isCreatingParty: Bool
    let client: MarinerClient
    let onRetryRefresh: () -> Void
    let onRetryTechnicalInfo: () -> Void
    let onAddToCollection: () -> Void
    let onDownload: (String) -> Void
    let onSubtitles: () -> Void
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
                badge: item.needsReview ? strings.detail.needsReviewBadge : nil,
                secondaryBadge: item.hasOverrides ? strings.detail.customized : nil,
                metadata: item.detailMetadata(showingRating: showsRating, locale: locale),
                overview: item.overview,
                backdropPath: item.backdropUrl,
                posterPath: item.posterUrl,
                client: client
            ) {
                VStack(spacing: MarinerSpacing.md) {
                    if !genres.isEmpty || expectedPlayback != nil {
                        VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                            if !genres.isEmpty {
                                Text(MediaFormatting.metadataLine(genres, locale: locale))
                                    .font(.subheadline)
                                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                            }
                            if let expectedPlayback {
                                Text(expectedPlayback)
                                    .font(MarinerTypography.footnoteSemibold)
                                    .foregroundStyle(MarinerPalette.accent)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let progress = item.progressFraction {
                        WatchTimeline(fraction: progress, duration: item.durationSeconds,
                                      label: strings.home.continueWatching)
                    }
                    if eligibility.isMissing {
                        SourceUnavailableStatus(showsDownloadsLink: navigation == .full)
                    }
                    if eligibility.canPlay {
                        if eligibility.playsOfflineCopyOnly {
                            if let offlineDownloadID {
                                NavigationLink(value: AppRoute.offlinePlayer(itemId: item.id, downloadID: offlineDownloadID)) {
                                    MediaActionLabel(title: strings.downloads.playOffline, symbol: "play.fill")
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(strings.playNamed(item.displayTitle))
                            }
                        } else {
                            NavigationLink(value: AppRoute.player(item.id)) {
                                MediaActionLabel(title: strings.common.play, symbol: "play.fill")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(strings.playNamed(item.displayTitle))
                        }
                    }
                    LazyVGrid(columns: actionColumns, spacing: 12) {
                        FavoriteButton(isFavorite: isFavorite, isUpdating: isUpdatingFavorite, action: onToggleFavorite)
                        if canHaveSubtitles {
                            DetailActionButton(title: strings.subtitles.heading, icon: "captions.bubble",
                                               perform: onSubtitles)
                        }
                        if navigation == .full && eligibility.canDownload {
                            DetailActionButton(title: strings.downloads.download, icon: "arrow.down.circle") {
                                onDownload(item.displayTitle)
                            }
                        }
                        if eligibility.canAddToCollection {
                            DetailActionButton(title: strings.collections.addToCollection, icon: "rectangle.stack.badge.plus",
                                               perform: onAddToCollection)
                        }
                        if navigation == .full && eligibility.canTogether {
                            DetailActionButton(
                                title: partyTitle,
                                icon: existingParty == nil ? "person.2" : "person.2.fill",
                                busy: existingParty == nil && isCreatingParty,
                                perform: onWatchTogether
                            )
                        }
                    }
                }
                .frame(maxWidth: 540)
            }

            CastCrewSectionView(cast: item.cast ?? [], crew: item.crew ?? [], client: client)
            TrailersSectionView(trailers: item.trailers ?? [])

            if !detailRows.isEmpty {
                DetailSectionView(title: strings.detail.details) {
                    DetailCardView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(detailRows.enumerated()), id: \.element.id) { index, row in
                                if index > 0 {
                                    Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                                }
                                DetailInfoRow(label: row.label, value: row.value)
                            }
                        }
                    }
                }
            }

            PlaybackInfoSectionView(
                technicalInfo: technicalInfo,
                errorMessage: technicalError,
                retry: onRetryTechnicalInfo
            )

            RelatedTitlesSectionView(source: .item(item), client: client)
        }
    }

    private var genres: [String] {
        (item.genres ?? []).compactMap { $0.name.trimmedNonEmpty }
    }

    private var expectedPlayback: String? {
        guard eligibility.canPlay, !eligibility.playsOfflineCopyOnly, technicalError == nil,
              let technicalInfo else { return nil }
        return strings.expectedPlayback(technicalInfo)
    }

    private var partyTitle: String {
        if let existingParty {
            return strings.partyJoinWatching(existingParty.seatCount)
        }
        return strings.party.start
    }

    private var detailRows: [DetailMetadataRow] {
        ItemDetailMetadata.rows(
            item: item,
            technicalSummary: technicalInfo?.summary,
            strings: strings,
            locale: locale
        )
    }
}

private struct SourceUnavailableStatus: View {
    @MarinerStrings private var strings
    let showsDownloadsLink: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack(alignment: .top, spacing: MarinerSpacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(MarinerPalette.warning)
                    .accessibilityHidden(true)
                Text(strings.detail.sourceUnavailable)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(strings.detail.sourceUnavailable)
            if showsDownloadsLink {
                NavigationLink(value: AppRoute.downloads) {
                    Label(strings.downloads.title, systemImage: "arrow.down.circle")
                        .frame(minHeight: 44)
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel(strings.downloads.title)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PlaybackInfoSectionView: View {
    @MarinerStrings private var strings
    let technicalInfo: TechnicalInfo?
    let errorMessage: String?
    let retry: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let summary = technicalLine(technicalInfo?.summary)
        if summary != nil || errorMessage != nil {
            DetailSectionView(title: strings.detail.playback) {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    if let summary {
                        DetailCardView {
                            Text(summary)
                                .font(.subheadline)
                                .foregroundStyle(MarinerPalette.onSurfaceVariant)
                        }
                    }
                    if let errorMessage {
                        MarinerInlineErrorView(message: errorMessage, retry: retry)
                    }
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
        if let minutes = MediaFormatting.probeRuntimeMinutes(seconds: summary.durationSeconds),
           let runtime = MediaFormatting.runtimeText(minutes: minutes, locale: locale) {
            parts.append(runtime)
        }
        return parts.isEmpty ? nil : MediaFormatting.metadataLine(parts, locale: locale)
    }
}
