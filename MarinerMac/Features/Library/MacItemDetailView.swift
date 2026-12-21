import MarinerKit
import SwiftUI

/// Actionable macOS item detail backed by `ItemDetailStore`: metadata,
/// credits, missing-source status, Play and Download handlers when supplied by
/// the shell, and favorites with optimistic refresh and rollback.
struct MacItemDetailView: View {
    @MarinerStrings private var strings
    let itemId: String
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.macPlay) private var macPlay
    @Environment(\.macDownload) private var macDownload
    @Environment(PartyDiscoveryStore.self) private var partyDiscovery: PartyDiscoveryStore?
    @Environment(\.macPartyEnabled) private var partyEnabled
    @Environment(\.macOpenParty) private var openParty
    @State private var store = ItemDetailStore()
    @State private var partyStore = PartiesStore()
    @State private var partyError: String?

    private var effectiveShowsRating: Bool {
        MacDetailActionPolicy.showsRating(
            themeAllows: showsRating,
            profileKind: session.user.profile.kind
        )
    }

    private var partyDiscoveryKey: String? {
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
    }

    private func content(_ item: MediaItem) -> some View {
        let eligibility = MacDetailActionPolicy.itemEligibility(item: item)
        let showsPlay = macPlay != nil && eligibility.canPlay
        let showsDownload = macDownload != nil && eligibility.canDownload
        let existingParty = partyDiscovery?.party(forItem: item.id)
        let showsTogether = partyEnabled
            && partyDiscovery != nil
            && openParty != nil
            && eligibility.canTogether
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
                client: session.client
            ) {
                actions(
                    item: item,
                    showsPlay: showsPlay,
                    showsDownload: showsDownload,
                    existingParty: existingParty,
                    showsTogether: showsTogether
                )
            }

            if let progress = item.progressFraction {
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    Text(strings.home.continueWatching)
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    MacLibraryProgressLine(value: progress)
                }
            }

            if eligibility.isMissing {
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

            if !(item.trailers ?? []).isEmpty {
                MacLibraryTrailersSection(trailers: item.trailers ?? [])
            }

            MacLibraryCreditsSection(
                cast: item.cast ?? [],
                crew: item.crew ?? [],
                client: session.client
            )
        }
    }

    @ViewBuilder
    private func actions(
        item: MediaItem,
        showsPlay: Bool,
        showsDownload: Bool,
        existingParty: PartySummary?,
        showsTogether: Bool
    ) -> some View {
        let favoriteTitle = store.isFavorite ? strings.common.favorited : strings.common.favorite
        let favoriteAccessibility = store.isFavorite
            ? strings.common.removeFavorite
            : strings.common.addFavorite
        let partyTitle: String = {
            if let existingParty {
                return strings.partyJoinWatching(existingParty.seatCount)
            }
            return strings.party.start
        }()
        let stack: AnyLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.sm))
        stack {
            if showsPlay, let macPlay {
                MacHomeFocusableButton(
                    accessibilityLabel: strings.playNamed(item.displayTitle),
                    action: { macPlay(item) }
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
                action: toggleFavorite
            ) {
                MacHomeButtonLabel(
                    title: favoriteTitle,
                    symbol: store.isFavorite ? "heart.fill" : "heart",
                    primary: !showsPlay,
                    busy: store.isUpdatingFavorite
                )
            }
            .disabled(store.isUpdatingFavorite)
            .help(favoriteAccessibility)
            if showsDownload, let macDownload {
                MacHomeFocusableButton(
                    accessibilityLabel: strings.downloadNamed(item.displayTitle),
                    action: { macDownload(item) }
                ) {
                    MacHomeButtonLabel(
                        title: strings.downloads.download,
                        symbol: "arrow.down.circle",
                        primary: false
                    )
                }
                .help(strings.downloadNamed(item.displayTitle))
            }
            if showsTogether {
                MacHomeFocusableButton(
                    accessibilityLabel: partyTitle,
                    action: { handleTogetherAction(itemId: item.id) }
                ) {
                    MacHomeButtonLabel(
                        title: partyTitle,
                        symbol: existingParty == nil ? "person.2" : "person.2.fill",
                        primary: !showsPlay && !showsDownload,
                        busy: existingParty == nil && partyStore.isActing
                    )
                }
                .disabled(partyStore.isActing)
                .help(partyTitle)
            }
        }
        .padding(.top, MarinerSpacing.xs)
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
            await store.toggleFavorite(client: session.client)
            if store.favoriteError == nil, !store.authExpired {
                NotificationCenter.default.post(name: .homeFeedDidChange, object: nil)
            }
        }
    }
}
