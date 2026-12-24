import CoreGraphics
import MarinerKit
import SwiftUI

extension EnvironmentValues {
    /// Vertical scroll viewport height measured by `MacHomeView`, used to
    /// activate rail artwork near the viewport without hiding row semantics.
    @Entry var macHomeViewportHeight: CGFloat = .infinity

    /// True while a rail is close enough to the viewport to mount its artwork.
    @Entry var macHomeArtworkActive: Bool = true
}

enum MacHomeViewport {
    static let coordinateSpaceName = "MacHomeScroll"
    static let prefetchMargin: CGFloat = 260

    static func isNearViewport(
        frame: CGRect,
        viewportHeight: CGFloat,
        margin: CGFloat = prefetchMargin
    ) -> Bool {
        guard !frame.isNull, !frame.isEmpty else { return false }
        guard viewportHeight.isFinite, viewportHeight > 0 else { return true }
        return frame.maxY >= -margin && frame.minY <= viewportHeight + margin
    }
}

/// Titled horizontal rail preserving server order. macOS keyboard focus moves
/// through each card button; arrow keys move within the focus section. Rows
/// stay in the vertical stack so VoiceOver sees every title and card, while
/// artwork only mounts once the rail is near the viewport.
struct MacHomeRow<Item: Identifiable, Content: View>: View {
    let title: String
    let items: [Item]
    let metrics: MacHomeLayoutMetrics
    @ViewBuilder let content: (Item) -> Content
    @Environment(\.marinerLayout) private var layout
    @Environment(\.macHomeViewportHeight) private var viewportHeight
    @State private var isNearViewport = false

    var body: some View {
        let measuredViewportHeight = viewportHeight
        VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
            Text(title)
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: metrics.cardSpacing) {
                    ForEach(items) { item in
                        content(item)
                            .fixedSize(horizontal: false, vertical: true)
                            .environment(\.macHomeArtworkActive, isNearViewport)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 4)
            }
            .scrollTargetBehavior(.viewAligned)
            .focusSection()
        }
        .onGeometryChange(for: Bool.self) { proxy in
            MacHomeViewport.isNearViewport(
                frame: proxy.frame(in: .named(MacHomeViewport.coordinateSpaceName)),
                viewportHeight: measuredViewportHeight
            )
        } action: { isNearViewport = $0 }
    }
}

/// Mounts authenticated card artwork only while the owning rail is near the
/// viewport; far rails keep the same Port Light placeholder without queuing
/// network or decode work.
struct MacHomeCardArtwork: View {
    let client: MarinerClient
    let path: String?
    var rendition: MacArtworkRendition = .card
    @Environment(\.macHomeArtworkActive) private var isActive

    var body: some View {
        if isActive {
            MacArtwork(client: client, path: path, rendition: rendition)
        } else {
            MacArtworkPlaceholder()
        }
    }
}

struct MacHomeContinueWatchingRow: View {
    @MarinerStrings private var strings
    let cards: [MacHomeWideCardData]
    let client: MarinerClient
    let metrics: MacHomeLayoutMetrics
    let onOpen: (MacMediaTarget) -> Void

    var body: some View {
        if !cards.isEmpty {
            MacHomeRow(
                title: strings.home.continueWatching,
                items: cards,
                metrics: metrics
            ) { data in
                MacHomeWideCard(
                    data: data,
                    client: client,
                    metrics: metrics,
                    onOpen: onOpen,
                    isContinueWatching: true
                )
            }
        }
    }
}

private struct MacHomeCardEnrichmentRequest: Equatable {
    let entryID: String
    let namespace: UUID
    let localOnly: Bool
    let needsMetadata: Bool
    let refreshRevision: UInt64
}

struct MacHomeWideCard: View {
    @Environment(HomeStore.self) private var home: HomeStore?
    @Environment(SessionStore.self) private var sessionStore: SessionStore?
    @MarinerStrings private var strings
    let data: MacHomeWideCardData
    let client: MarinerClient
    let metrics: MacHomeLayoutMetrics
    let onOpen: (MacMediaTarget) -> Void
    var isContinueWatching = false
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.macPlay) private var macPlay
    @Environment(\.macPlayOnline) private var macPlayOnline
    @Environment(\.macPlayOffline) private var macPlayOffline

    private var artHeight: CGFloat {
        metrics.wideCardWidth * 9.0 / 16.0
    }

    private var playDiameter: CGFloat {
        max(44, layout.targets.minimumTargetHeight)
    }

    private var accessibilityLabel: String {
        if isContinueWatching {
            return data.opensDetails ? strings.openDetails(data.title) : playLabel
        }
        return [data.title, data.subtitle?.trimmedNonEmpty]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    private var playLabel: String {
        HomePlayAction(
            hasProgress: isContinueWatching && data.progress != nil,
            local: data.localDownloadID != nil,
            serverAllowsResume: home?.serverAllowsResume(for: client) == true
        ).label(for: data.title, in: strings)
    }

    private var playIdentifier: String {
        isContinueWatching ? "home.continueWatching.play.\(data.id)" : "home.upNext.play.\(data.id)"
    }

    private var progressValue: String? {
        data.progress.map { MacHomeFormatting.percentText($0, locale: locale) }
    }

    private var enrichmentRequest: MacHomeCardEnrichmentRequest {
        MacHomeCardEnrichmentRequest(
            entryID: data.id,
            namespace: client.cacheNamespace,
            localOnly: data.isLocalOnly,
            needsMetadata: data.isLocalOnly && !data.opensDetails,
            refreshRevision: sessionStore?.itemEnrichment?.refreshRevision ?? 0
        )
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            MacHomeFocusableButton(
                accessibilityLabel: accessibilityLabel,
                cornerRadius: MarinerRadius.medium,
                action: {
                    if data.opensDetails {
                        onOpen(data.target)
                    } else if let downloadID = data.localDownloadID {
                        macPlayOffline?(data.id, downloadID)
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: layout.density.textSpacing) {
                    MacHomeCardArtwork(client: client, path: data.artPath)
                        .frame(width: metrics.wideCardWidth, height: artHeight)
                        .overlay(alignment: .bottom) {
                            if let progress = data.progress {
                                progressOverlay(progress)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .strokeBorder(
                                    MarinerPalette.onSurface.opacity(
                                        layout.chrome.usesSolidChrome ? 0.22 : 0.1
                                    ),
                                    lineWidth: layout.focus.borderWidth
                                )
                        )
                        .accessibilityHidden(true)
                    Text(data.title)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle = data.subtitle?.trimmedNonEmpty {
                        Text(subtitle)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: metrics.wideCardWidth, alignment: .leading)
            }
            .macAccessibilityValue(data.opensDetails ? progressValue : playbackValue)
            .help(accessibilityLabel)
            .disabled(!data.opensDetails && macPlayOffline == nil)
            .accessibilityIdentifier(data.opensDetails ? "home.details.\(data.id)" : playIdentifier)
            if !data.opensDetails {
                if macPlayOffline != nil {
                    playIcon
                        .padding(MarinerSpacing.sm)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            } else if let downloadID = data.localDownloadID, let macPlayOffline {
                playButton {
                    macPlayOffline(data.id, downloadID)
                }
            } else if let item = data.serverPlayableItem {
                let action: MacPlayAction? = data.requiresServerPlayback
                    ? macPlayOnline
                    : (macPlay ?? macPlayOnline)
                if let action {
                    playButton {
                        action(item)
                    }
                }
            }
        }
        .task(id: enrichmentRequest) {
            guard data.isLocalOnly,
                  sessionStore?.isCurrent(client) == true,
                  let enrichment = sessionStore?.itemEnrichment
            else { return }
            if !enrichmentRequest.needsMetadata,
               enrichment.item(for: data.id) == nil,
               !enrichment.isMetadataUnavailable(for: data.id) {
                return
            }
            await enrichment.enrich(itemID: data.id, client: client)
            if enrichment.authExpired, sessionStore?.isCurrent(client) == true {
                sessionStore?.handleUnauthorized(for: client)
            }
        }
    }

    private var playbackValue: String? {
        guard isContinueWatching else { return nil }
        return [progressValue, data.subtitle].compactMap { $0 }.joined(separator: ", ").trimmedNonEmpty
    }

    private var playIcon: some View {
        Image(systemName: "play.fill")
            .font(MarinerTypography.iconBody)
            .foregroundStyle(MarinerPalette.onPrimary)
            .frame(width: playDiameter, height: playDiameter)
            .background(MarinerPalette.accent, in: Circle())
            .contentShape(Circle())
    }

    private func playButton(action: @escaping () -> Void) -> some View {
        MacHomeFocusableButton(
            accessibilityLabel: playLabel,
            cornerRadius: playDiameter / 2,
            action: action
        ) {
            playIcon
        }
        .padding(MarinerSpacing.sm)
        .accessibilityIdentifier(playIdentifier)
        .macAccessibilityValue(playbackValue)
        .help(playLabel)
    }

    private func progressOverlay(_ progress: Double) -> some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, MarinerPalette.overlayScrim.opacity(0.85)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 40)
            .frame(maxWidth: .infinity)
            MacHomeProgressLine(
                value: progress,
                track: MarinerPalette.onMedia.opacity(0.35),
                fill: MarinerPalette.accent
            )
            .padding(.horizontal, MarinerSpacing.ten)
            .padding(.bottom, MarinerSpacing.sm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }
}

struct MacHomePosterCard: View {
    let data: MacHomePosterCardData
    let client: MarinerClient
    let metrics: MacHomeLayoutMetrics
    let onOpen: (MacMediaTarget) -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale

    private var artHeight: CGFloat {
        guard metrics.cardAspectRatio > 0 else { return metrics.cardWidth }
        return metrics.cardWidth / metrics.cardAspectRatio
    }

    private var accessibilityLabel: String {
        [data.title, data.subtitle?.trimmedNonEmpty]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    private var progressValue: String? {
        data.progress.map { MacHomeFormatting.percentText($0, locale: locale) }
    }

    var body: some View {
        MacHomeFocusableButton(
            accessibilityLabel: accessibilityLabel,
            cornerRadius: MarinerRadius.medium,
            action: { onOpen(data.target) }
        ) {
            VStack(alignment: .leading, spacing: layout.density.textSpacing) {
                MacHomeCardArtwork(
                    client: client,
                    path: data.artPath,
                    rendition: metrics.posterRendition
                )
                    .frame(width: metrics.cardWidth, height: artHeight)
                    .overlay(alignment: .bottom) {
                        if let progress = data.progress {
                            progressOverlay(progress)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                            .strokeBorder(
                                MarinerPalette.onSurface.opacity(
                                    layout.chrome.usesSolidChrome ? 0.22 : 0.1
                                ),
                                lineWidth: layout.focus.borderWidth
                            )
                    )
                    .accessibilityHidden(true)
                Text(data.title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                if let subtitle = data.subtitle?.trimmedNonEmpty {
                    Text(subtitle)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: metrics.cardWidth, alignment: .leading)
        }
        .macAccessibilityValue(progressValue)
    }

    private func progressOverlay(_ progress: Double) -> some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, MarinerPalette.overlayScrim.opacity(0.85)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            MacHomeProgressLine(
                value: progress,
                track: MarinerPalette.onMedia.opacity(0.35),
                fill: MarinerPalette.accent
            )
            .padding(.horizontal, MarinerSpacing.sm)
            .padding(.bottom, MarinerSpacing.sm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }
}
