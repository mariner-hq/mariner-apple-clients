import MarinerKit
import SwiftUI

/// Content presentation for the activity feed. Idle and loading both show the
/// loading state, a first-page failure stays retryable, and a pagination
/// failure keeps the loaded entries on screen.
enum ActivityPresentation: Equatable {
    case loading
    case failed(String)
    case empty
    case entries

    init(hasEntries: Bool, hasLoaded: Bool, errorMessage: String?) {
        if hasEntries {
            self = .entries
        } else if let errorMessage {
            self = .failed(errorMessage)
        } else if !hasLoaded {
            self = .loading
        } else {
            self = .empty
        }
    }

    var isStandaloneState: Bool {
        if case .entries = self { return false }
        return true
    }
}

struct ActivityView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(ActivityStore.self) private var store

    private var presentation: ActivityPresentation {
        ActivityPresentation(
            hasEntries: !store.entries.isEmpty,
            hasLoaded: store.hasLoaded,
            errorMessage: store.errorMessage
        )
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.activity.title)
        .task { await store.loadIfNeeded(client: client) }
        .refreshable { await store.refresh(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.activity.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        case .empty:
            MarinerMessageView(
                title: strings.activity.emptyTitle,
                message: strings.activity.emptyMessage
            )
        case .entries:
            entriesContent
        }
    }

    @ViewBuilder
    private var entriesContent: some View {
        VStack(spacing: 8) {
            if store.unreadCount > 0 {
                HStack {
                    Spacer(minLength: 0)
                    Button(strings.activity.markAllRead, action: store.markAllRead)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.accent)
                        .frame(minHeight: 44)
                        .buttonStyle(.plain)
                        .accessibilityLabel(strings.activity.markAllRead)
                }
            }
            ForEach(store.entries) { entry in
                let unread = store.isUnread(entry)
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: iconName(entry.kind))
                        .foregroundStyle(unread ? MarinerPalette.accent : MarinerPalette.textMuted)
                        .frame(width: 36, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(
                                    unread
                                        ? MarinerPalette.accent.opacity(0.12)
                                        : MarinerPalette.surfaceContainerHigh
                                )
                        )
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(strings.activityLabel(for: entry))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MarinerPalette.textFoam)
                                .lineLimit(2)
                            if unread {
                                Image(systemName: "circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(MarinerPalette.accent)
                                    .accessibilityLabel(strings.activity.unread)
                            }
                        }
                        if entry.createdAt == 0 {
                            Text(strings.activity.now)
                                .font(.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                        } else {
                            Text(entry.createdDate, style: .relative)
                                .font(.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(MarinerSpacing.md)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )
                .accessibilityElement(children: .combine)
            }
            if let error = store.errorMessage {
                MarinerInlineErrorView(message: error) {
                    Task {
                        if store.loadMoreError != nil {
                            await store.loadMore(client: client)
                        } else {
                            await store.load(client: client)
                        }
                    }
                }
                .padding(.top, 6)
            } else if store.hasMore {
                LoadMoreButton(isLoading: store.isLoadingMore) {
                    Task { await store.loadMore(client: client) }
                }
                .padding(.top, 6)
            }
        }
    }

    private func iconName(_ kind: ActivityKind) -> String {
        switch kind {
        case .playback: "play.circle.fill"
        case .scan: "books.vertical.fill"
        case .download: "arrow.down.circle.fill"
        case .favorite: "heart.fill"
        case .enrich: "sparkles"
        case .share: "square.and.arrow.up"
        }
    }
}
