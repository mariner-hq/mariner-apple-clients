import MarinerKit
import SwiftUI

/// Actionable macOS item detail backed by `ItemDetailStore`: metadata,
/// credits, missing-source status, Play and Download handlers when supplied by
/// the shell, favorites with optimistic refresh and rollback, and the
/// full-navigation add-to-collection sheet for eligible items.
struct MacItemDetailView: View {
    @MarinerStrings private var strings
    let itemId: String
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Environment(SessionStore.self) private var sessionStore
    @Environment(DownloadsStore.self) private var downloads: DownloadsStore?
    @Environment(ThemeStore.self) private var theme: ThemeStore?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.macPlay) private var macPlay
    @Environment(\.macDownload) private var macDownload
    @Environment(\.macBrowseLibraries) private var libraries
    @Environment(PartyDiscoveryStore.self) private var partyDiscovery: PartyDiscoveryStore?
    @Environment(\.macPartyEnabled) private var partyEnabled
    @Environment(\.macOpenParty) private var openParty
    @State private var store = ItemDetailStore()
    @State private var partyStore = PartiesStore()
    @State private var partyError: String?
    @State private var isAddToCollectionPresented = false
    @State private var isSubtitleSheetPresented = false

    private var effectiveShowsRating: Bool {
        MacDetailActionPolicy.showsRating(
            themeAllows: showsRating,
            profileKind: session.user.profile.kind
        )
    }

    private var partyDiscoveryKey: String? {
        guard scenePhase == .active else { return nil }
        guard case let .loaded(item) = store.state else { return nil }
        guard partyEnabled, let partyDiscovery else { return nil }
        guard PartyDiscoveryPolicy.itemDetailEligible(
            fullNavigation: partyEnabled,
            authExpired: partyDiscovery.authExpired,
            canTogether: MacDetailActionPolicy.itemEligibility(item: item).canTogether
        ) else { return nil }
        return "\(itemId)|\(item.id)"
    }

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
        .task(id: store.state.value?.id) {
            guard let item = store.state.value,
                  item.id == itemId,
                  sessionStore.isCurrent(session.client)
            else { return }
            sessionStore.itemEnrichment?.seed(item, client: session.client)
        }
        .task(id: downloads?.localCopyToken(for: itemId)) {
            guard sessionStore.isCurrent(session.client) else { return }
            await downloads?.validatePlaybackIfNeeded(for: itemId)
        }
        .task(id: partyDiscoveryKey) {
            guard partyDiscoveryKey != nil,
                  let partyDiscovery,
                  sessionStore.isCurrent(session.client)
            else { return }
            await partyDiscovery.refresh(client: session.client)
        }
        .onChange(of: refreshRevision) { _, _ in
            reload(force: true)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
        .onChange(of: partyStore.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
        .sheet(isPresented: $isAddToCollectionPresented) {
            if let item = store.state.value {
                MacAddToCollectionView(item: item, session: session)
                    .environment(sessionStore)
            }
        }
        .sheet(isPresented: $isSubtitleSheetPresented) {
            if let item = store.state.value {
                MacSubtitleManagementSheet(
                    itemId: itemId,
                    itemTitle: item.displayTitle,
                    itemFps: store.technicalInfo?.summary?.videoFrameRate,
                    session: session
                )
                .environment(sessionStore)
            }
        }
    }

    private func content(_ item: MediaItem) -> some View {
        let eligibility = MacDetailActionPolicy.itemEligibility(item: item)
        let showsPlay = macPlay != nil && eligibility.canPlay
        let showsDownload = macDownload != nil && eligibility.canDownload
        let showsSubtitles = MacDetailActionPolicy.canHaveSubtitles(
            item: item,
            libraryType: libraryType(for: item)
        )
        let existingParty = partyDiscovery?.party(forItem: item.id)
        let showsTogether = partyEnabled
            && partyDiscovery != nil
            && openParty != nil
            && eligibility.canTogether
        let showsAddToCollection = MacCollectionActionPolicy.showsAddToCollection(
            item: item,
            theme: theme,
            layout: layout,
            profileKind: session.user.profile.kind
        )
        let genres = MacDetailActionPolicy.heroGenres(
            item.genres ?? [],
            strings: strings
        )
        let playbackMode = MacDetailActionPolicy.itemPlaybackMode(
            technicalInfo: store.technicalInfo,
            technicalError: store.technicalInfoError,
            showsPlay: showsPlay,
            strings: strings
        )
        return VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if let refreshError = store.errorMessage {
                MacLibraryInlineErrorView(message: refreshError) {
                    reload(force: true)
                }
            }

            if let favoriteError = store.favoriteError {
                MacLibraryInlineErrorView(message: favoriteError) {
                    toggleFavorite()
                }
            }

            if let partyError {
                MacLibraryInlineErrorView(message: partyError) {
                    handleTogetherAction(itemId: item.id)
                }
            }

            MacLibraryDetailHeroView(
                title: item.displayTitle,
                eyebrow: item.showTitle,
                warningBadge: item.needsReview ? strings.detail.needsReviewBadge : nil,
                secondaryBadge: item.hasOverrides ? strings.detail.customized : nil,
                metadata: item.detailMetadata(showingRating: effectiveShowsRating, locale: locale),
                overview: item.overview,
                backdropPath: item.backdropUrl,
                posterPath: item.posterUrl,
                client: session.client,
                genres: genres,
                playbackMode: playbackMode
            ) {
                MacItemDetailActionButtons(
                    item: item,
                    isFavorite: store.isFavorite,
                    isUpdatingFavorite: store.isUpdatingFavorite,
                    showsPlay: showsPlay,
                    showsDownload: showsDownload,
                    showsAddToCollection: showsAddToCollection,
                    onPlay: { macPlay?(item) },
                    onFavorite: toggleFavorite,
                    onDownload: { macDownload?(item) },
                    onAddToCollection: { isAddToCollectionPresented = true },
                    showsTogether: showsTogether,
                    existingPartySeatCount: existingParty?.seatCount,
                    isActingOnParty: partyStore.isActing,
                    onTogether: { handleTogetherAction(itemId: item.id) },
                    showsSubtitles: showsSubtitles,
                    onSubtitles: { isSubtitleSheetPresented = true }
                )
            }

            if let progress = ItemWatchProgress(item: item, downloads: downloads) {
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    Text(strings.home.continueWatching)
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    MacHomeWatchTimeline(
                        fraction: progress.fraction,
                        duration: progress.duration,
                        label: strings.home.continueWatching
                    )
                }
            }

            if eligibility.isMissing {
                sourceUnavailableStatus
            }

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

            if !(item.trailers ?? []).isEmpty {
                MacLibraryTrailersSection(trailers: item.trailers ?? [])
            }

            MacLibraryCreditsSection(
                itemID: item.id,
                cast: item.cast ?? [],
                crew: item.crew ?? [],
                client: session.client
            )

            MacRelatedTitlesSection(source: .item(item), client: session.client)
        }
    }

    private func handleTogetherAction(itemId: String) {
        guard sessionStore.isCurrent(session.client) else { return }
        if let party = partyDiscovery?.party(forItem: itemId) {
            partyError = nil
            openParty?(party.id)
            return
        }
        partyError = nil
        Task {
            guard let party = await partyStore.create(itemId: itemId, client: session.client) else {
                if !partyStore.authExpired {
                    partyError = partyStore.actionError
                        ?? partyStore.errorMessage
                        ?? strings.party.actionFailed
                }
                return
            }
            guard sessionStore.isCurrent(session.client) else { return }
            partyDiscovery?.apply(party, client: session.client)
            openParty?(party.id)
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

    private func libraryType(for item: MediaItem) -> String? {
        libraries.first { $0.id == item.libraryId }?.type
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

    private func toggleFavorite() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            let previous = store.isFavorite
            await store.toggleFavorite(client: session.client)
            if store.isFavorite != previous, !store.isUpdatingFavorite,
               store.favoriteError == nil, !store.authExpired {
                FavoriteChanges.publish(for: session.client)
            }
        }
    }
}

/// Adaptive item detail action row. Buttons flow onto new lines when the
/// window is narrow or translated labels are long, and each label wraps
/// instead of clipping; action eligibility and callbacks stay owned by the
/// item detail view and shell.
struct MacItemDetailActionButtons: View {
    @MarinerStrings private var strings
    let item: MediaItem
    let isFavorite: Bool
    let isUpdatingFavorite: Bool
    let showsPlay: Bool
    let showsDownload: Bool
    let showsAddToCollection: Bool
    let onPlay: () -> Void
    let onFavorite: () -> Void
    let onDownload: () -> Void
    let onAddToCollection: () -> Void
    var showsTogether: Bool = false
    var existingPartySeatCount: Int?
    var isActingOnParty: Bool = false
    var onTogether: (() -> Void)?
    var showsSubtitles = false
    var onSubtitles: (() -> Void)?

    private var partyTitle: String {
        if let existingPartySeatCount {
            return strings.partyJoinWatching(existingPartySeatCount)
        }
        return strings.party.start
    }

    private var favoriteTitle: String {
        isFavorite ? strings.common.favorited : strings.common.favorite
    }

    private var favoriteAccessibility: String {
        isFavorite ? strings.common.removeFavorite : strings.common.addFavorite
    }

    var body: some View {
        MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
            if showsPlay {
                MacHomeFocusableButton(
                    accessibilityLabel: strings.playNamed(item.displayTitle),
                    action: onPlay
                ) {
                    MacHomeButtonLabel(
                        title: strings.common.play,
                        symbol: "play.fill",
                        primary: true
                    )
                }
                .help(strings.playNamed(item.displayTitle))
            }
            MacHomeFocusableButton(
                accessibilityLabel: favoriteAccessibility,
                action: onFavorite
            ) {
                MacHomeButtonLabel(
                    title: favoriteTitle,
                    symbol: isFavorite ? "heart.fill" : "heart",
                    primary: !showsPlay,
                    busy: isUpdatingFavorite
                )
            }
            .disabled(isUpdatingFavorite)
            .help(favoriteAccessibility)
            if showsSubtitles, let onSubtitles {
                MacHomeFocusableButton(
                    accessibilityLabel: strings.subtitles.heading,
                    action: onSubtitles
                ) {
                    MacHomeButtonLabel(
                        title: strings.subtitles.heading,
                        symbol: "captions.bubble",
                        primary: false
                    )
                }
                .help(strings.subtitles.heading)
            }
            if showsDownload {
                MacHomeFocusableButton(
                    accessibilityLabel: strings.downloadNamed(item.displayTitle),
                    action: onDownload
                ) {
                    MacHomeButtonLabel(
                        title: strings.downloads.download,
                        symbol: "arrow.down.circle",
                        primary: false
                    )
                }
                .help(strings.downloadNamed(item.displayTitle))
            }
            if showsAddToCollection {
                let addAccessibility = strings.addToCollectionNamed(item.displayTitle)
                MacHomeFocusableButton(
                    accessibilityLabel: addAccessibility,
                    action: onAddToCollection
                ) {
                    MacHomeButtonLabel(
                        title: strings.collections.addToCollection,
                        symbol: "rectangle.stack.badge.plus",
                        primary: false
                    )
                }
                .help(addAccessibility)
            }
            if showsTogether, let onTogether {
                MacHomeFocusableButton(
                    accessibilityLabel: partyTitle,
                    action: onTogether
                ) {
                    MacHomeButtonLabel(
                        title: partyTitle,
                        symbol: existingPartySeatCount == nil ? "person.2" : "person.2.fill",
                        primary: false,
                        busy: existingPartySeatCount == nil && isActingOnParty
                    )
                }
                .disabled(isActingOnParty)
                .help(partyTitle)
            }
        }
        .padding(.top, MarinerSpacing.xs)
    }
}
