import MarinerKit
import SwiftUI

/// Player-triggered Home refreshes carry the originating account namespace so
/// a late completion cannot refresh a different signed-in account. Generic
/// mutations such as favorites post without an object and stay unscoped.
enum HomeFeedRefreshScope {
    static func matches(_ object: Any?, client: MarinerClient) -> Bool {
        guard let scope = object as? String else { return object == nil }
        return scope == client.cacheNamespace.uuidString
    }
}

enum HomeOfflineDownloadsRoutePolicy {
    static func showsRoute(
        navigation: MarinerNavSet,
        isCurrentViewer: Bool,
        hasValidatedLocalCopies: Bool
    ) -> Bool {
        guard isCurrentViewer, hasValidatedLocalCopies else { return false }
        return OfflineDownloadsNavigationPolicy.allowsDownloads(
            for: navigation,
            hasLocalCopies: hasValidatedLocalCopies
        )
    }
}

private struct HomeOfflineDownloadsTrigger: Equatable {
    let namespace: UUID
    let snapshotGeneration: UInt64
    let currentViewer: Bool
    let requested: Bool
}

private struct HomeLocalContinueWatchingTrigger: Equatable {
    let namespace: UUID
    let snapshotGeneration: UInt64
    let resumeRevision: UInt64
    let currentViewer: Bool
    let requested: Bool
}

struct HomeView: View {
    @MarinerStrings private var strings
    let store: HomeStore
    let client: MarinerClient
    let displayName: String
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var downloads: DownloadsStore?
    @Environment(ThemeStore.self) private var theme: ThemeStore?
    @Environment(PlayerSession.self) private var player: PlayerSession?
    @Environment(\.localItemShellObstructed) private var shellObstructed
    @Environment(\.localItemSheetGate) private var shellSheetGate: LocalItemSheetGate?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.viewerNavigation) private var navigation
    @Environment(\.marinerLayout) private var layout
    @Environment(PartyDiscoveryStore.self) private var partyDiscovery
    @State private var partyStore = PartiesStore()
    @State private var isVisible = false
    @State private var partyDestination: HomePartyDestination?
    @State private var offlineDownloads = OfflinePlaybackAvailability()
    @State private var localContinueWatching = HomeLocalContinueWatchingStore()
    @AppStorage("mariner.selectedTab") private var selectedTab = 0

    private var pollsPartyDiscovery: Bool {
        PartyDiscoveryPolicy.homePolling(
            isVisible: isVisible,
            selectedTab: selectedTab,
            sceneActive: scenePhase == .active,
            fullNavigation: navigation == .full,
            showsSpotlight: layout.hero.showsSpotlight,
            authExpired: partyDiscovery.authExpired,
            sheetPresented: partyDestination != nil || shellSheetGate?.isPresented == true,
            layoutReady: theme?.isBootSettled ?? true
        )
    }

    private var isHomeFailed: Bool { if case .failed = store.state { true } else { false } }

    private var isCurrentViewer: Bool {
        session.isCurrent(client) && !store.authExpired
            && downloads.map { !$0.isInvalidated && !$0.authExpired } == true
    }

    private var offlineDownloadsTrigger: HomeOfflineDownloadsTrigger {
        let snapshot = downloads?.localCopiesSnapshot ?? .empty
        let currentViewer = isCurrentViewer
        return HomeOfflineDownloadsTrigger(
            namespace: client.cacheNamespace,
            snapshotGeneration: snapshot.generation,
            currentViewer: currentViewer,
            requested: isHomeFailed && isVisible && scenePhase == .active && currentViewer
        )
    }

    private var showsDownloadsRoute: Bool {
        HomeOfflineDownloadsRoutePolicy.showsRoute(
            navigation: navigation,
            isCurrentViewer: isCurrentViewer,
            hasValidatedLocalCopies: offlineDownloads.hasValidatedPlayableCopies
        )
    }

    private var localContinueWatchingTrigger: HomeLocalContinueWatchingTrigger {
        let snapshot = downloads?.localCopiesSnapshot ?? .empty
        let currentViewer = isCurrentViewer
        return HomeLocalContinueWatchingTrigger(
            namespace: client.cacheNamespace,
            snapshotGeneration: snapshot.generation,
            resumeRevision: downloads?.localResumeRevision ?? 0,
            currentViewer: currentViewer,
            requested: isVisible && scenePhase == .active && currentViewer
        )
    }

    private var demandAllowed: Bool {
        LocalItemDemandPolicy.allows(
            isCurrentViewer: isCurrentViewer,
            isSurfaceVisible: isVisible && selectedTab == 0,
            isSceneActive: scenePhase == .active,
            isPlayerObstructed: player?.isFullPlayerPresented == true || shellObstructed,
            isSheetObstructed: partyDestination != nil || shellSheetGate?.isPresented == true
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .marinerContentWidth()
                    .padding(.bottom, 32)
            }
            .environment(\.localItemDemandAllowed, demandAllowed)
            .scrollIndicators(.hidden)
            .cinemaScrollSurface()
            .marinerScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .marinerDestinations(client: client)
            .refreshable {
                if isCurrentViewer { session.itemEnrichment?.refresh(client: client) }
                if pollsPartyDiscovery {
                    async let feed: Void = store.refresh(client: client)
                    async let parties: Void = partyDiscovery.refresh(client: client)
                    _ = await (feed, parties)
                } else {
                    await store.refresh(client: client)
                }
            }
            .task {
                await store.load(client: client)
            }
            .task(id: offlineDownloadsTrigger) {
                guard offlineDownloadsTrigger.requested else {
                    offlineDownloads.reset()
                    return
                }
                await offlineDownloads.refresh(downloads: downloads) {
                    isCurrentViewer
                }
            }
            .task(id: localContinueWatchingTrigger) {
                guard localContinueWatchingTrigger.requested, let downloads else {
                    localContinueWatching.reset()
                    return
                }
                await localContinueWatching.refresh(downloads: downloads) {
                    isCurrentViewer
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .homeFeedDidChange)) { notification in
                guard session.isCurrent(client),
                      HomeFeedRefreshScope.matches(notification.object, client: client)
                else { return }
                Task { await store.refresh(client: client) }
            }
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .task(id: pollsPartyDiscovery) {
                guard pollsPartyDiscovery else { return }
                await partyDiscovery.monitor(client: client)
            }
            .onChange(of: partyStore.authExpired) { _, expired in
                if expired { session.handleUnauthorized(for: client) }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, isCurrentViewer else { return }
                session.itemEnrichment?.refresh(client: client)
            }
            .onChange(of: store.feedRevision) { _, _ in
                guard isCurrentViewer else { return }
                session.itemEnrichment?.refresh(client: client)
            }
            .sheet(item: $partyDestination) { destination in
                NavigationStack {
                    PartyLobbyView(partyId: destination.id, client: client)
                        .marinerDestinations(client: client)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            let entries = resolvedContinueWatching(server: [])
            if entries.isEmpty {
                HomeLoadingView()
            } else {
                VStack(spacing: layout.density.sectionSpacing) {
                    HomeContinueWatchingRail(entries: entries, client: client)
                    ProgressView(strings.home.loadingAccessibility)
                        .tint(MarinerPalette.accent)
                }
                .padding(.top, layout.density.screenMargin)
            }
        case let .failed(message):
            failedContent(message)
        case let .loaded(feed):
            VStack(alignment: .leading, spacing: layout.density.sectionSpacing) {
                if let refreshError = store.refreshError {
                    MarinerInlineErrorView(message: refreshError) {
                        Task { await store.refresh(client: client) }
                    }
                    .padding(.horizontal, layout.density.screenMargin)
                }
                HomeFeedView(
                    feed: feed,
                    continueWatching: resolvedContinueWatching(server: feed.videoFeed.continueWatching),
                    client: client,
                    displayName: displayName,
                    discovery: partyDiscovery,
                    partyStore: partyStore,
                    partyDestination: $partyDestination
                )
            }
        }
    }

    @ViewBuilder
    private func failedContent(_ message: String) -> some View {
        let entries = resolvedContinueWatching(server: [])
        VStack(spacing: MarinerSpacing.sm) {
            MarinerMessageView(
                title: strings.home.couldNotLoad,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: {
                    Task { await store.refresh(client: client) }
                }
            )
            if showsDownloadsRoute {
                NavigationLink(value: AppRoute.downloads) {
                    Label(strings.downloads.title, systemImage: "arrow.down.circle")
                        .frame(minHeight: 44)
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel(strings.downloads.title)
                .accessibilityIdentifier("home.downloads.route")
                .padding(.bottom, 32)
            }
            if !entries.isEmpty {
                HomeContinueWatchingRail(entries: entries, client: client)
                    .padding(.top, MarinerSpacing.sm)
            }
        }
        .padding(.top, 48)
    }

    private func resolvedContinueWatching(
        server items: [MediaItem]
    ) -> [HomeContinueWatchingEntry] {
        guard isCurrentViewer else { return [] }
        var libraryItems: [String: LocalItemMetadata] = [:]
        for local in localContinueWatching.resolution.inProgress {
            let fallback = store.localItemMetadata(for: local.itemID)
            if let enrichment = session.itemEnrichment {
                if let metadata = enrichment.metadata(for: local.itemID, fallback: fallback) {
                    libraryItems[local.itemID] = metadata
                }
            } else if let fallback {
                libraryItems[local.itemID] = fallback
            }
        }
        let events = items.map { HomeServerContinueWatchingEvent(item: $0) }
        return HomeContinueWatching.resolve(
            server: events,
            local: localContinueWatching.resolution,
            libraryItems: libraryItems
        )
    }
}
