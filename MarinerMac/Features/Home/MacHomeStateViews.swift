import MarinerKit
import SwiftUI

struct MacHomeMasthead: View {
    @MarinerStrings private var strings
    let displayName: String
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(alignment: .center, spacing: layout.density.rowSpacing + 4) {
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            Text(strings.welcome(displayName))
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
    }
}

enum MacHomeSkeletonHeroStyle: Equatable {
    case overlay
    case stacked
    case simple

    static func resolve(usesCinematicStage: Bool, stacksSpotlight: Bool) -> Self {
        guard usesCinematicStage else { return .simple }
        return stacksSpotlight ? .stacked : .overlay
    }
}

/// Stable loading skeleton shaped like the active hero mode and rails. It never
/// shows fabricated titles and exposes one localized loading label.
struct MacHomeSkeletonView: View {
    @MarinerStrings private var strings
    let metrics: MacHomeLayoutMetrics
    @Environment(\.marinerLayout) private var layout

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
            if metrics.showsSpotlight {
                heroPlaceholder
            }
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
                    skeletonBar(width: 148, height: 22)
                    HStack(alignment: .top, spacing: metrics.cardSpacing) {
                        ForEach(0..<4, id: \.self) { _ in
                            skeletonCard
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.home.loadingAccessibility)
    }

    @ViewBuilder
    private var heroPlaceholder: some View {
        let barMax = max(120, min(320, metrics.spotlightTextMaxWidth))
        let style = MacHomeSkeletonHeroStyle.resolve(
            usesCinematicStage: metrics.usesCinematicStage,
            stacksSpotlight: metrics.stacksSpotlight
        )
        switch style {
        case .stacked:
            stackedHeroPlaceholder(barMax: barMax)
        case .overlay:
            overlayHeroPlaceholder(barMax: barMax)
        case .simple:
            simpleHeroPlaceholder(barMax: barMax)
        }
    }

    private func stackedHeroPlaceholder(barMax: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MarinerPalette.maritimeGradient
                .frame(height: metrics.stageStackedArtHeight)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                skeletonBar(width: 112, height: 14)
                skeletonBar(width: barMax, height: metrics.isAccessibilityType ? 44 : 34)
                skeletonBar(width: barMax * 0.72, height: 18)
                skeletonBar(width: 124, height: 44)
            }
            .padding(metrics.stageInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(MarinerPalette.surfaceContainerLow)
        .clipShape(shape)
        .overlay(shape.strokeBorder(
            MarinerPalette.outlineVariant.opacity(0.55),
            lineWidth: layout.focus.borderWidth
        ))
    }

    private func overlayHeroPlaceholder(barMax: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            MarinerPalette.maritimeGradient
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                skeletonBar(width: 112, height: 14)
                skeletonBar(width: barMax, height: metrics.isAccessibilityType ? 44 : 34)
                skeletonBar(width: barMax * 0.72, height: 18)
                skeletonBar(width: 124, height: 44)
            }
            .padding(metrics.stageInset)
        }
        .frame(
            maxWidth: .infinity,
            minHeight: metrics.stageArtHeight,
            alignment: .bottomLeading
        )
        .clipShape(shape)
        .overlay(shape.strokeBorder(
            MarinerPalette.outlineVariant.opacity(0.35),
            lineWidth: layout.focus.borderWidth
        ))
    }

    private func simpleHeroPlaceholder(barMax: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            skeletonBar(width: 112, height: 14)
            skeletonBar(width: barMax, height: metrics.isAccessibilityType ? 44 : 34)
            skeletonBar(width: barMax * 0.72, height: 18)
            skeletonBar(width: 124, height: 44)
        }
        .padding(metrics.stageInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(MarinerPalette.surfaceContainer))
        .overlay(shape.strokeBorder(
            MarinerPalette.outlineVariant.opacity(0.45),
            lineWidth: layout.focus.borderWidth
        ))
    }

    private var skeletonCard: some View {
        let artHeight = metrics.cardAspectRatio > 0
            ? metrics.cardWidth / metrics.cardAspectRatio
            : metrics.cardWidth
        return VStack(alignment: .leading, spacing: layout.density.textSpacing + 4) {
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
                .frame(width: metrics.cardWidth, height: artHeight)
            skeletonBar(width: metrics.cardWidth * 0.78, height: 14)
            skeletonBar(width: metrics.cardWidth * 0.5, height: 11)
        }
    }

    private func skeletonBar(width: CGFloat, height: CGFloat) -> some View {
        Capsule()
            .fill(MarinerPalette.surfaceContainerHigh)
            .frame(width: width, height: height)
    }
}

enum MacHomeDownloadsRoutePolicy {
    static func showsRoute(
        navigationSet: MarinerNavSet,
        isCurrentViewer: Bool,
        hasValidatedLocalCopies: Bool
    ) -> Bool {
        guard isCurrentViewer, hasValidatedLocalCopies else { return false }
        return MacLibraryNavigationPolicy.allowedDestinations(
            for: navigationSet,
            hasLocalDownloads: true
        ).contains(.downloads)
    }
}

/// Shared empty and error state with the Port Light placeholder, a heading,
/// a plain-language message and an optional single retry action.
struct MacHomeMessageStateView: View {
    let title: String
    let message: String
    let client: MarinerClient
    var actionTitle: String?
    var action: (() -> Void)?
    var secondaryActionTitle: String? = nil
    var secondaryActionSymbol: String? = nil
    var secondaryAction: (() -> Void)? = nil
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(spacing: layout.density.rowSpacing + 4) {
            MacArtwork(client: client, path: nil)
                .frame(width: 164, height: 104)
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .strokeBorder(
                            MarinerPalette.outlineVariant.opacity(0.5),
                            lineWidth: layout.focus.borderWidth
                        )
                )
            Text(title)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                MacHomeFocusableButton(accessibilityLabel: actionTitle, action: action) {
                    MacHomeButtonLabel(
                        title: actionTitle,
                        symbol: "arrow.clockwise",
                        primary: true
                    )
                }
                .padding(.top, MarinerSpacing.xs)
            }
            if let secondaryActionTitle, let secondaryAction {
                MacHomeFocusableButton(
                    accessibilityLabel: secondaryActionTitle,
                    action: secondaryAction
                ) {
                    MacHomeButtonLabel(
                        title: secondaryActionTitle,
                        symbol: secondaryActionSymbol,
                        primary: false
                    )
                }
                .accessibilityIdentifier("home.downloads.route")
            }
        }
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity)
        .padding(.vertical, layout.density.sectionSpacing)
    }
}

struct MacHomeErrorStateView: View {
    @MarinerStrings private var strings
    let title: String
    let message: String
    let client: MarinerClient
    let navigationSet: MarinerNavSet
    let homeAuthExpired: Bool
    let isVisible: Bool
    let retry: () -> Void
    let onOpenDownloads: (() -> Void)?
    @Environment(DownloadsStore.self) private var downloads: DownloadsStore?
    @Environment(SessionStore.self) private var sessionStore: SessionStore?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.macSheetPresented) private var sheetPresented
    @State private var offlineDownloads = OfflinePlaybackAvailability()

    private var isCurrentViewer: Bool {
        sessionStore?.isCurrent(client) == true && !homeAuthExpired
            && downloads.map { !$0.isInvalidated && !$0.authExpired } == true
    }

    private var localCopiesTrigger: MacHomeOfflineDownloadsTrigger {
        let snapshot = downloads?.localCopiesSnapshot ?? .empty
        let currentViewer = isCurrentViewer
        return MacHomeOfflineDownloadsTrigger(
            namespace: client.cacheNamespace,
            snapshotGeneration: snapshot.generation,
            currentViewer: currentViewer,
            requested: isVisible && scenePhase == .active && currentViewer && !sheetPresented
        )
    }

    private var showsDownloadsAction: Bool {
        onOpenDownloads != nil && MacHomeDownloadsRoutePolicy.showsRoute(
            navigationSet: navigationSet,
            isCurrentViewer: isCurrentViewer,
            hasValidatedLocalCopies: offlineDownloads.hasValidatedPlayableCopies
        )
    }

    var body: some View {
        MacHomeMessageStateView(
            title: title,
            message: message,
            client: client,
            actionTitle: strings.common.tryAgain,
            action: retry,
            secondaryActionTitle: showsDownloadsAction ? strings.downloads.title : nil,
            secondaryActionSymbol: showsDownloadsAction ? "arrow.down.circle" : nil,
            secondaryAction: showsDownloadsAction ? onOpenDownloads : nil
        )
        .task(id: localCopiesTrigger) {
            guard localCopiesTrigger.requested else {
                offlineDownloads.reset()
                return
            }
            await offlineDownloads.refresh(downloads: downloads) {
                isCurrentViewer
            }
        }
    }
}

private struct MacHomeOfflineDownloadsTrigger: Equatable {
    let namespace: UUID
    let snapshotGeneration: UInt64
    let currentViewer: Bool
    let requested: Bool
}

struct MacHomeRefreshErrorView: View {
    @MarinerStrings private var strings
    let message: String
    let retry: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.md))
        stack {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.error)
                .accessibilityHidden(true)
            Text(message)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.error)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            MacHomeFocusableButton(accessibilityLabel: strings.common.tryAgain, action: retry) {
                MacHomeButtonLabel(title: strings.common.tryAgain, symbol: nil, primary: false)
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.error.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .strokeBorder(MarinerPalette.error.opacity(0.35), lineWidth: layout.focus.borderWidth)
        )
    }
}
