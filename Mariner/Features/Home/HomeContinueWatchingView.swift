import MarinerKit
import SwiftUI

/// Dedicated Continue Watching rail. Server and local records are already
/// merged by identity; every eligible title stays in this row, including a
/// single title that is also promoted to the spotlight.
struct HomeContinueWatchingRail: View {
    @MarinerStrings private var strings
    let entries: [HomeContinueWatchingEntry]
    let client: MarinerClient

    var body: some View {
        if !entries.isEmpty {
            MediaRowView(title: strings.home.continueWatching, items: entries) { entry in
                HomeContinueWatchingCard(entry: entry, client: client)
            }
        }
    }
}

enum HomeContinueWatchingCopy {
    static func subtitle(
        for entry: HomeContinueWatchingEntry,
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool
    ) -> String? {
        let metadata: String?
        if entry.serverItem != nil || entry.libraryItem != nil {
            let details = MediaFormatting.metadataLine(
                entry.detailMetadata(showingRating: showsRating, locale: locale),
                locale: locale
            ).trimmedNonEmpty
            if entry.hasEpisodeContext {
                metadata = entry.contextLabel(locale: locale)?.trimmedNonEmpty ?? details
            } else {
                metadata = details
            }
        } else {
            metadata = nil
        }
        let minutesLeft = strings.homeMinutesLeft(minutes: entry.remainingMinutesRoundedUp)
        let parts = [metadata, minutesLeft].compactMap { $0?.trimmedNonEmpty }
        return MediaFormatting.metadataLine(parts, locale: locale).trimmedNonEmpty
    }
}

private struct HomeContinueWatchingEnrichmentRequest: Equatable {
    let entryID: String
    let namespace: UUID
    let localOnly: Bool
    let needsMetadata: Bool
    let refreshRevision: UInt64
}

extension HomeContinueWatchingEntry {
    var homePlayRoute: AppRoute? {
        if let playDownloadID {
            return .offlinePlayer(itemId: id, downloadID: playDownloadID)
        }
        guard let serverItem, serverItem.albumId == nil,
              ItemActionEligibility(item: serverItem).canPlay else { return nil }
        return requiresServerPlayback ? .onlinePlayer(id) : .player(id)
    }

    func homePlayAction(serverAllowsResume: Bool) -> HomePlayAction {
        HomePlayAction(hasProgress: progressFraction != nil, local: usesLocalPlayback, serverAllowsResume: serverAllowsResume)
    }
}

/// One wide Continue Watching card. Progress and play route always come from
/// the same selected source: local plays route to the exact saved rendition,
/// while server-selected cards force the server route so a saved copy cannot
/// silently replace the displayed position.
struct HomeContinueWatchingCard: View {
    @MarinerStrings private var strings
    @Environment(HomeStore.self) private var home: HomeStore?
    @Environment(SessionStore.self) private var sessionStore: SessionStore?
    let entry: HomeContinueWatchingEntry
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.locale) private var locale

    private let width: CGFloat = 212

    private var subtitle: String? {
        HomeContinueWatchingCopy.subtitle(
            for: entry,
            strings: strings,
            locale: locale,
            showsRating: showsRating
        )
    }

    private var artPath: String? {
        entry.artworkPath
    }

    private var enrichmentRequest: HomeContinueWatchingEnrichmentRequest {
        HomeContinueWatchingEnrichmentRequest(
            entryID: entry.id,
            namespace: client.cacheNamespace,
            localOnly: entry.isLocalOnly,
            needsMetadata: entry.isLocalOnly && !entry.canOpenDetails,
            refreshRevision: sessionStore?.itemEnrichment?.refreshRevision ?? 0
        )
    }

    private var playbackValue: String {
        let percent = entry.progressFraction?.formatted(.percent.precision(.fractionLength(0)).locale(locale))
        return [percent, subtitle].compactMap { $0 }.joined(separator: ", ")
    }

    private var playIcon: some View {
        Image(systemName: "play.fill")
            .font(MarinerTypography.iconBody)
            .foregroundStyle(MarinerPalette.onPrimary)
            .frame(width: 44, height: 44)
            .background(Circle().fill(MarinerPalette.accent))
            .contentShape(Circle())
            .padding(MarinerSpacing.sm)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if entry.canOpenDetails {
                ArtworkLink(value: AppRoute.item(entry.id)) {
                    cardContent
                }
                .buttonStyle(.plain)
                .accessibilityLabel(strings.openDetails(entry.displayTitle))
                .accessibilityValue(playbackValue)
                .accessibilityIdentifier("home.continueWatching.details.\(entry.id)")
            }
            if let route = entry.homePlayRoute {
                let action = entry.homePlayAction(serverAllowsResume: home?.serverAllowsResume(for: client) == true)
                NavigationLink(value: route) {
                    if !entry.canOpenDetails, entry.isLocalOnly {
                        cardContent
                            .overlay(alignment: .topTrailing) { playIcon.accessibilityHidden(true) }
                    } else {
                        playIcon
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.label(for: entry.displayTitle, in: strings))
                .accessibilityValue(playbackValue)
                .accessibilityIdentifier("home.continueWatching.play.\(entry.id)")
            }
        }
        .frame(width: width, alignment: .leading)
        .task(id: enrichmentRequest) {
            guard entry.isLocalOnly,
                  sessionStore?.isCurrent(client) == true,
                  let enrichment = sessionStore?.itemEnrichment
            else { return }
            if !enrichmentRequest.needsMetadata,
               enrichment.item(for: entry.id) == nil,
               !enrichment.isMetadataUnavailable(for: entry.id) {
                return
            }
            await enrichment.enrich(itemID: entry.id, client: client)
            if enrichment.authExpired, sessionStore?.isCurrent(client) == true {
                sessionStore?.handleUnauthorized(for: client)
            }
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            RemoteImage(path: artPath, client: client)
                .frame(width: width, height: width * 9.0 / 16.0)
                .overlay(alignment: .bottom) {
                    if let progress = entry.progressFraction {
                        ProgressLine(value: progress)
                            .padding(MarinerSpacing.ten)
                            .background(
                                LinearGradient(
                                    colors: [.clear, MarinerPalette.overlayScrim],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    }
                }
                .modifier(ArtworkFrame())
            Text(entry.displayTitle)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}
