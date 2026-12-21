import MarinerKit
import SwiftUI

/// Activity feed inside the full-navigation macOS shell. The shell owns the
/// shared `ActivityStore` so the first successful page stays the read
/// baseline and session-local unread state survives switching destinations.
/// There is no polling or fabricated count: the view loads once when opened,
/// refreshes when the shell refresh revision changes, keeps loaded rows across
/// paging or refresh failures, and marks all read locally.
struct MacActivityView: View {
    @MarinerStrings private var strings
    let store: ActivityStore
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        store: ActivityStore,
        session: SessionStore.Session,
        refreshRevision: UInt64
    ) {
        self.store = store
        self.session = session
        self.refreshRevision = refreshRevision
    }

    private var presentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: !store.entries.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    var body: some View {
        Group {
            switch presentation {
            case .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.activity.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: reload
                    )
                }
            case .empty:
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.activity.emptyTitle,
                        message: strings.activity.emptyMessage
                    )
                }
            case .populated:
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.activity.title)
        .task {
            await loadIfNeeded()
        }
        .onChange(of: refreshRevision) { _, _ in
            refresh()
        }
        .onChange(of: store.authExpired, initial: true) { _, expired in
            if expired {
                MacDiscoverySession.handleExpiry(for: session, in: sessionStore)
            }
        }
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                if store.unreadCount > 0 || store.isLoading {
                    statusRow
                }
                if let errorMessage = store.errorMessage, store.loadMoreError == nil {
                    MacLibraryInlineErrorView(message: errorMessage, retry: reload)
                }
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    ForEach(store.entries) { entry in
                        MacActivityRow(entry: entry, unread: store.isUnread(entry))
                    }
                }
                if let loadMoreError = store.loadMoreError {
                    MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
                } else if store.errorMessage == nil, store.hasMore {
                    MacLibraryLoadMoreButton(isLoading: store.isLoadingMore, action: loadMore)
                        .frame(maxWidth: .infinity)
                        .padding(.top, MarinerSpacing.xs)
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.automatic)
    }

    @ViewBuilder
    private var statusRow: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.md))
        layout {
            if store.unreadCount > 0 {
                Text(strings.activityUnreadCount(store.unreadCount))
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.accent)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                }
                Button(strings.activity.markAllRead, action: markAllRead)
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .accessibilityLabel(strings.activity.markAllRead)
            } else if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
            if store.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.common.loading)
            }
        }
    }

    private func loadIfNeeded() async {
        await MacDiscoverySession.ifCurrent(session, in: sessionStore) {
            await store.loadIfNeeded(client: session.client)
        }
    }

    private func reload() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.load(client: session.client)
        }
    }

    private func refresh() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.refresh(client: session.client)
        }
    }

    private func loadMore() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.loadMore(client: session.client)
        }
    }

    private func markAllRead() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        store.markAllRead()
    }
}

/// One real activity feed row with localized event label, relative timestamp
/// and a non-color-only unread dot plus accessibility label.
struct MacActivityRow: View {
    @MarinerStrings private var strings
    let entry: ActivityEntry
    let unread: Bool
    @Environment(\.marinerLayout) private var layout

    private var iconName: String {
        switch entry.kind {
        case .playback: "play.circle.fill"
        case .scan: "books.vertical.fill"
        case .download: "arrow.down.circle.fill"
        case .party: "person.3.fill"
        case .enrich: "sparkles"
        case .unknown: "bell.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.md) {
            Image(systemName: iconName)
                .font(MarinerTypography.iconBody)
                .foregroundStyle(unread ? MarinerPalette.accent : MarinerPalette.textMuted)
                .frame(width: 36, height: 36)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous)
                        .fill(
                            unread
                                ? MarinerPalette.accent.opacity(0.12)
                                : MarinerPalette.surfaceContainerHigh
                        )
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
                    Text(strings.activityLabel(for: entry))
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if unread {
                        Image(systemName: "circle.fill")
                            .font(MarinerTypography.caption2)
                            .foregroundStyle(MarinerPalette.accent)
                            .accessibilityLabel(strings.activity.unread)
                    }
                }
                Text(entry.createdDate, style: .relative)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.65 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
    }
}
