import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import Mariner
import UIKit

private struct HostedFixtureSubtitleSource: SubtitleFetching {
    let tracks: [SubtitleTrack]
    let vtt: String

    func subtitles(itemId: String) async throws -> [SubtitleTrack] { tracks }
    func subtitleVTT(itemId: String, trackId: String) async throws -> String { vtt }
}

@MainActor
private enum HostedFixtures {
    static let client = MarinerClient(baseURL: URL(string: "http://mariner.test:7797")!)

    static let textTrack = SubtitleTrack(
        id: "t1",
        mediaItemId: "m1",
        format: "srt",
        source: "embedded",
        servable: true,
        forced: true,
        language: "eng",
        title: "English"
    )

    static let imageTrack = SubtitleTrack(
        id: "t2",
        mediaItemId: "m1",
        format: "hdmv_pgs_subtitle",
        source: "embedded",
        servable: false,
        burnable: true,
        hearingImpaired: true,
        language: "eng",
        title: "English (PGS)"
    )

    static let cue = "We should turn back before the storm arrives."

    static let introMarker = MediaMarker(
        id: "i1",
        kind: "intro",
        startSeconds: 5,
        endSeconds: 40
    )

    static func partyModel() async -> PartyLivePlayerModel {
        let model = PartyLivePlayerModel(partyId: "p1", client: client)
        model.subtitleSession.reset(itemID: "m1")
        let source = HostedFixtureSubtitleSource(
            tracks: [textTrack, imageTrack],
            vtt: "WEBVTT\n\n00:00:00.000 --> 00:00:12.000\n\(cue)\n"
        )
        _ = await model.subtitleSession.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .always, preferredLanguage: "eng")
        )
        _ = await model.subtitleSession.selectSubtitle("t1", using: source)
        model.subtitleSession.updatePosition(4)
        model.subtitleSession.setSyncOffset(0.5)
        model.subtitleSession.setStyle(
            SubtitleStyle(size: .large, color: .yellow, background: .translucent, position: .low)
        )
        model.subtitleDiscoveryPhase = .loaded
        model.burnableSubtitleTracks = [imageTrack]
        model.markers = MarkersResponse(markers: [
            MediaMarker(id: "c1", kind: "chapter", startSeconds: 0, title: "Cold Open"),
            MediaMarker(id: "c2", kind: "chapter", startSeconds: 240, title: "The Signal"),
            MediaMarker(id: "c3", kind: "chapter", startSeconds: 900),
        ])
        return model
    }

    static func cast(count: Int = 10) -> [CastSummary] {
        let names = [
            "Ada Rivera", "Marcus Chen", "Lena Okafor", "Theo Nakamura", "Priya Shah",
            "Jonas Weber", "Maya Alvarez", "Elias Brandt", "Sofia Marino", "Noah Bennett",
            "Amara Diallo", "Lucas Pereira",
        ]
        return (0..<count).map { index in
            CastSummary(
                id: "cast-\(index)",
                personId: "person-\(index)",
                name: names[index % names.count],
                characterName: index % 2 == 0 ? "Captain" : "Navigator",
                billingOrder: index,
                headshotUrl: nil
            )
        }
    }

    static func crew(count: Int = 8) -> [CrewSummary] {
        let names = [
            "Hannah Cole", "Rafael Ortiz", "Yuki Tanaka", "Owen Price",
            "Nadia Hassan", "Felix Moreau", "Iris Novak", "Caleb Stone",
        ]
        let jobs = ["Director", "Writer", "Producer", "Editor", "Composer", "Cinematographer"]
        return (0..<count).map { index in
            CrewSummary(
                id: "crew-\(index)",
                personId: "crew-person-\(index)",
                name: names[index % names.count],
                job: jobs[index % jobs.count],
                headshotUrl: nil
            )
        }
    }

    static let playable = MediaItem(
        id: "m1",
        libraryId: "movies",
        title: "Arrival",
        year: 2016,
        overview: "A linguist meets visitors.",
        positionSeconds: 600,
        durationSeconds: 6_900,
        favorited: false
    )

    static let missing = MediaItem(
        id: "m2",
        libraryId: "movies",
        title: "Missing Source",
        year: 2020,
        missingSince: 1_700_000_000,
        favorited: false
    )
}

@MainActor
private final class LayoutHeightRecorder {
    var value: CGFloat = 0
}

/// Hosted fixture for the party live stage using the production subtitle
/// overlay, skip pill, shared timeline, compact volume control and real UIKit
/// slider. It mirrors the production bottom-chrome structure: the skip pill
/// and transport controls share one measured bottom band and low subtitles
/// reserve its height.
private struct PartyLiveStagePreview: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    let subtitleText: String
    let style: SubtitleStyle
    let volumePercent: Double
    let compactHeight: Bool
    let showsSkip: Bool
    @State private var bottomChromeHeight: CGFloat = 0
    @State private var topBarHeight: CGFloat = 0
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    private var panelFill: Color { MarinerPalette.overlayScrim }
    private var controlFill: Color { MarinerPalette.overlayScrim.opacity(0.85) }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [MarinerPalette.surfaceContainer, MarinerPalette.surfaceContainerLowest],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            SubtitleOverlayView(
                text: subtitleText,
                style: style,
                reservedTop: topBarHeight + MarinerSpacing.sm,
                reservedBottom: bottomChromeHeight + MarinerSpacing.sm
            )

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, layout.density.screenMargin - 4)
                    .padding(.top, MarinerSpacing.md)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        if abs(topBarHeight - height) > 0.5 {
                            topBarHeight = height
                        }
                    }
                Spacer(minLength: 0)
                bottomChrome
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.bottom, MarinerSpacing.xxl)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        if abs(bottomChromeHeight - height) > 0.5 {
                            bottomChromeHeight = height
                        }
                    }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: MarinerSpacing.sm) {
            PlayerSymbolView(systemName: "xmark", size: 20)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(controlFill))
                .accessibilityLabel(strings.party.leaveParty)

            VStack(alignment: .leading, spacing: 2) {
                Text(strings.party.live)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MarinerPalette.accent)
                Text("The Long Way Home")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.onMedia)
                    .lineLimit(2)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.65 : 0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 6)
            HStack(spacing: 3) {
                PlayerSymbolView(systemName: "person.2.fill", size: 12)
                Text("3")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(MarinerPalette.onMedia)
            .padding(.horizontal, 7)
            .frame(minHeight: 26)
            .background(Capsule().fill(controlFill))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(strings.partyWatching(3))
        }
    }

    private var bottomChrome: some View {
        VStack(spacing: compactHeight ? MarinerSpacing.xs : MarinerSpacing.sm) {
            if showsSkip {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    SkipMarkerPillButton(marker: HostedFixtures.introMarker, fill: panelFill) {}
                }
            }
            PlayerTimelineView(
                position: 42,
                duration: 5_760,
                client: HostedFixtures.client,
                compactHeight: compactHeight,
                isDisabled: false,
                onSeek: { _ in }
            )
            transportRow
        }
    }

    private var transportRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                leadingTransport
                Spacer(minLength: 4)
                trailingTransport
            }
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    leadingTransport
                    Spacer(minLength: 0)
                }
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    trailingTransport
                }
            }
        }
    }

    private var leadingTransport: some View {
        HStack(spacing: 4) {
            PlayerVolumeControlView(
                volumePercent: volumePercent,
                isMuted: false,
                fill: controlFill,
                onSetVolume: { _ in },
                onToggleMute: {}
            )
            PlayerSymbolView(systemName: "gobackward.10", size: 24)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
            PlayerSymbolView(systemName: "pause.fill", size: 28)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 64, height: 64)
                .background(Circle().fill(controlFill))
            PlayerSymbolView(systemName: "goforward.10", size: 24)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
        }
    }

    private var trailingTransport: some View {
        HStack(spacing: 4) {
            PlayerSymbolView(systemName: "captions.bubble", size: 20)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(controlFill))
                .accessibilityLabel(strings.player.subtitles)
            PlayerSymbolView(systemName: "pip.enter", size: 20)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(controlFill))
            PlayerSymbolView(systemName: "airplayvideo", size: 20)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(controlFill))
        }
    }
}

private struct DetailParityPreview: View {
    @MarinerStrings private var strings
    let locale: AppLocale
    let client: MarinerClient
    let expanded: Bool

    var body: some View {
        let foundation = locale.foundationLocale
        let overview: String = {
            if locale == .ar {
                return "يطارد الطاقم إشارة باهتة خارج حدود المسار المعروف ويعثر على مرحل قديم لا يزال يبث."
            }
            return "The crew follows a faint signal beyond the edge of the charted route and finds an old relay still broadcasting."
        }()
        VStack(alignment: .leading, spacing: MarinerSpacing.xl) {
            DetailHeroView(
                title: "The Long Way Home",
                eyebrow: "Far Orbit",
                metadata: [
                    "S2 E4",
                    "2025",
                    MediaFormatting.runtimeText(minutes: 47, locale: foundation) ?? "47m",
                ],
                overview: overview,
                backLinkTitle: strings.backToSeason(2),
                backLinkDestination: .season("s2"),
                client: client
            )
            GenreChipRow(genres: [
                GenreSummary(id: "g1", name: strings.genres.drama, key: "drama"),
                GenreSummary(id: "g2", name: strings.genres.scienceFiction, key: "science_fiction"),
                GenreSummary(id: "g3", name: strings.genres.thriller, key: "thriller"),
            ])
            CastCrewSectionView(
                cast: HostedFixtures.cast(count: 10),
                crew: HostedFixtures.crew(count: 8),
                client: client,
                castInitiallyExpanded: expanded,
                crewInitiallyExpanded: expanded
            )
        }
        .padding(.vertical, MarinerSpacing.sm)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
    }
}

private struct HomeParityPreview: View {
    @MarinerStrings private var strings
    let client: MarinerClient

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            Text(strings.home.continueWatching)
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.textFoam)
            HStack(alignment: .top, spacing: 12) {
                HomeWideCard(item: HostedFixtures.playable, client: client)
                HomeWideCard(item: HostedFixtures.missing, client: client)
            }
            Text(HomeRailCopy.featuredTitle(hasPromotedFeatured: true, strings: strings))
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.textFoam)
        }
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
    }
}

@Suite("Hosted party rendering")
@MainActor
struct HostedPartyRenderingTests {
    private func volumeBackground() -> some View {
        PlayerVolumePopoverView(
            volumePercent: 60,
            isMuted: false,
            onSetVolume: { _ in },
            onToggleMute: {}
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(MarinerPalette.background)
    }

    @Test("volume popover renders a real hosted slider without the flattened placeholder")
    func volumeControlHostedSlider() async throws {
        var hostSnapshots: [RenderSnapshot] = []
        for locale in AppLocale.allCases {
            for typeSize in [DynamicTypeSize.large, .accessibility5] {
                let root = HostedRenderHarness.prepared(
                    volumeBackground(),
                    locale: locale,
                    typeSize: typeSize
                )
                let host = HostedRenderHost(
                    root: root,
                    size: CGSize(width: 320, height: 280)
                )
                defer { host.tearDown() }
                try await host.settle()
                let snapshot = try host.snapshot()
                #expect(host.sliderCount() == 1, "\(locale.rawValue) \(typeSize)")
                #expect(snapshot.sliderPlaceholderPixelCount() == 0, "\(locale.rawValue) \(typeSize)")
                #expect(snapshot.hasVisibleContent, "\(locale.rawValue) \(typeSize)")
                #expect(snapshot.pixelSize == CGSize(width: 320, height: 280))
                let bright = snapshot.pixelCount { red, green, blue in
                    red > 190 && green > 190 && blue > 190
                }
                #expect(bright > 100, "slider track/thumb should paint: \(locale.rawValue) \(typeSize)")
                hostSnapshots.append(snapshot)
            }
        }
        #expect(!hostSnapshots.isEmpty)
    }

    @Test("party live captures render real sliders without the placeholder")
    func partyLiveStageCaptures() async throws {
        func stage(
            locale: AppLocale,
            style: SubtitleStyle = SubtitleStyle(
                size: .medium,
                color: .yellow,
                background: .solid,
                position: .low
            ),
            compactHeight: Bool = false,
            showsSkip: Bool = true,
            volume: Double = 60
        ) -> some View {
            PartyLiveStagePreview(
                client: HostedFixtures.client,
                subtitleText: HostedFixtures.cue,
                style: style,
                volumePercent: volume,
                compactHeight: compactHeight,
                showsSkip: showsSkip
            )
        }

        let standardCases: [(String, AppLocale, CGFloat, CGFloat)] = [
            ("party-live-en.png", .en, 390, 780),
            ("party-live-ar.png", .ar, 390, 780),
            ("party-live-se-en.png", .en, 375, 667),
            ("party-live-se-ar.png", .ar, 375, 667),
            ("party-live-compact-en.png", .en, 320, 568),
            ("party-live-landscape-en.png", .en, 667, 375),
        ]
        for (name, locale, width, height) in standardCases {
            let root = HostedRenderHarness.prepared(
                stage(locale: locale, compactHeight: width > height),
                locale: locale
            )
            let host = HostedRenderHost(root: root, size: CGSize(width: width, height: height))
            defer { host.tearDown() }
            try await host.settle()
            let snapshot = try host.snapshot()
            #expect(host.sliderCount() == 1, "\(name): single seek slider")
            #expect(snapshot.sliderPlaceholderPixelCount() == 0, "\(name)")
            #expect(snapshot.hasVisibleContent, "\(name)")
            #expect(snapshot.pixelSize == CGSize(width: width, height: height))
            Attachment.record(snapshot.pngData, named: name)
        }

        let easy = try await HostedRenderHarness.render(
            stage(locale: .en),
            locale: .en,
            width: 390,
            height: 844,
            easyReading: true
        )
        #expect(easy.sliderPlaceholderPixelCount() == 0)
        #expect(easy.hasVisibleContent)
        Attachment.record(easy.pngData, named: "party-live-easy-en.png")

        let accessible = try await HostedRenderHarness.render(
            stage(locale: .ar),
            locale: .ar,
            width: 390,
            height: 844,
            typeSize: .accessibility5
        )
        #expect(accessible.sliderPlaceholderPixelCount() == 0)
        #expect(accessible.hasVisibleContent)
        Attachment.record(accessible.pngData, named: "party-live-ax5-ar.png")

        let compactAccessible = try await HostedRenderHarness.render(
            stage(locale: .en, compactHeight: true),
            locale: .en,
            width: 320,
            height: 568,
            typeSize: .accessibility5
        )
        #expect(compactAccessible.sliderPlaceholderPixelCount() == 0)
        #expect(compactAccessible.hasVisibleContent)
        Attachment.record(compactAccessible.pngData, named: "party-live-ax5-compact-en.png")
    }

    @Test("subtitle overlay keeps cues above measured bottom chrome at compact sizes and accessibility text")
    func subtitleOverlayReservedBottom() async throws {
        let sizes: [(CGSize, CGFloat)] = [
            (CGSize(width: 390, height: 844), 250),
            (CGSize(width: 375, height: 667), 250),
            (CGSize(width: 320, height: 568), 230),
            (CGSize(width: 667, height: 375), 150),
        ]
        for (size, reserved) in sizes {
            for typeSize in [DynamicTypeSize.large, .accessibility5] {
                for locale in [AppLocale.en, .ar] {
                    let cue: String = locale == .ar
                        ? "يجب أن نعود قبل أن تصل العاصفة إلى الميناء القديم."
                        : HostedFixtures.cue
                    let content = ZStack {
                        MarinerPalette.accent
                        SubtitleOverlayView(
                            text: cue,
                            style: SubtitleStyle(
                                size: .large,
                                color: .yellow,
                                background: .solid,
                                position: .low
                            ),
                            reservedBottom: reserved
                        )
                    }
                    let snapshot = try await HostedRenderHarness.render(
                        content,
                        locale: locale,
                        width: size.width,
                        height: size.height,
                        typeSize: typeSize
                    )
                    let strip = CGRect(
                        x: 0,
                        y: size.height - reserved + 8,
                        width: size.width,
                        height: reserved - 8
                    )
                    let yellowInStrip = snapshot.pixelCount(in: strip) { red, green, blue in
                        red > 190 && green > 170 && blue < 120
                    }
                    let darkInStrip = snapshot.pixelCount(in: strip) { red, green, blue in
                        red < 45 && green < 45 && blue < 45
                    }
                    #expect(yellowInStrip == 0, "\(size) \(typeSize) \(locale.rawValue) yellow in reserved strip")
                    #expect(darkInStrip == 0, "\(size) \(typeSize) \(locale.rawValue) backing in reserved strip")
                }
            }
        }

        let topReserved: CGFloat = 90
        for typeSize in [DynamicTypeSize.large, .accessibility5] {
            let content = ZStack {
                MarinerPalette.accent
                SubtitleOverlayView(
                    text: HostedFixtures.cue,
                    style: SubtitleStyle(
                        size: .large,
                        color: .yellow,
                        background: .solid,
                        position: .low
                    ),
                    reservedTop: topReserved,
                    reservedBottom: 220
                )
            }
            let snapshot = try await HostedRenderHarness.render(
                content,
                locale: .en,
                width: 320,
                height: 568,
                typeSize: typeSize
            )
            let strip = CGRect(x: 0, y: 0, width: 320, height: topReserved - 8)
            let yellow = snapshot.pixelCount(in: strip) { red, green, blue in
                red > 190 && green > 170 && blue < 120
            }
            let dark = snapshot.pixelCount(in: strip) { red, green, blue in
                red < 45 && green < 45 && blue < 45
            }
            #expect(yellow == 0, "\(typeSize) top reserved strip yellow")
            #expect(dark == 0, "\(typeSize) top reserved strip backing")
        }
    }

    @Test("party settings notes wrap and style options adapt at 390pt, compact width and Easy Reading")
    func partySettingsLayout() async throws {
        // Pure layout checks for the adaptive option flow.
        let ideal: [CGFloat] = [112, 70, 60]
        let wideWidths = SubtitleStyleOptionSizing.itemWidths(
            idealWidths: ideal,
            minimumItemWidth: 88,
            availableWidth: 322
        )
        #expect(wideWidths == [112, 88, 88])
        #expect(wideWidths[0] > (322 - 16) / 3)
        #expect(
            SubtitleStyleOptionSizing.rows(widths: wideWidths, spacing: 8, availableWidth: 322)
                == [[0, 1, 2]]
        )
        #expect(
            SubtitleStyleOptionSizing.rows(widths: wideWidths, spacing: 8, availableWidth: 252)
                == [[0, 1], [2]]
        )
        let clamped = SubtitleStyleOptionSizing.itemWidths(
            idealWidths: [280, 120, 90],
            minimumItemWidth: 88,
            availableWidth: 200
        )
        #expect(clamped.allSatisfy { $0 <= 200 })
        #expect(clamped[0] == 200)

        // Notes must grow taller instead of truncating when space shrinks or
        // Easy Reading raises the Dynamic Type floor.
        for locale in [AppLocale.en, .ar] {
            let strings = AppStrings.forLocale(locale)
            func notes(easyReading: Bool) -> some View {
                VStack(alignment: .leading, spacing: 12) {
                    PartySettingsInfoSection(
                        title: strings.player.quality,
                        note: strings.party.qualityNote,
                        symbol: "slider.horizontal.3"
                    )
                    PartySettingsInfoSection(
                        title: strings.player.playbackSpeed,
                        note: strings.party.speedNote,
                        symbol: "speedometer"
                    )
                }
                .environment(\.locale, locale.foundationLocale)
                .environment(\.marinerLayout, MarinerThemeLayout())
                .modifier(EasyReadingModifier(enabled: easyReading))
            }
            let wide = RenderHarness.fittedHeight(notes(easyReading: false), width: 390)
            let narrow = RenderHarness.fittedHeight(notes(easyReading: false), width: 320)
            let easy = RenderHarness.fittedHeight(notes(easyReading: true), width: 390)
            #expect(wide > 80, "\(locale.rawValue) notes should wrap to multiple lines")
            #expect(narrow >= wide, "\(locale.rawValue) compact width should not shorten notes")
            #expect(easy > wide, "\(locale.rawValue) Easy Reading should grow notes")
        }

        let model = await HostedFixtures.partyModel()
        defer { model.tearDown() }
        let sheet = PartySettingsSheet(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MarinerPalette.background)

        for locale in AppLocale.allCases {
            let snapshot = try await HostedRenderHarness.render(
                sheet,
                locale: locale,
                width: 390,
                height: 1600
            )
            #expect(snapshot.hasVisibleContent, "\(locale.rawValue)")
            #expect(snapshot.pixelSize == CGSize(width: 390, height: 1600))
            if locale == .en {
                Attachment.record(snapshot.pngData, named: "party-settings-en.png")
            } else if locale == .ar {
                Attachment.record(snapshot.pngData, named: "party-settings-ar.png")
            }
        }

        let compact = try await HostedRenderHarness.render(
            sheet,
            locale: .en,
            width: 320,
            height: 1900
        )
        #expect(compact.hasVisibleContent)
        Attachment.record(compact.pngData, named: "party-settings-compact-en.png")

        let easy = try await HostedRenderHarness.render(
            sheet,
            locale: .en,
            width: 390,
            height: 2200,
            easyReading: true
        )
        #expect(easy.hasVisibleContent)
        Attachment.record(easy.pngData, named: "party-settings-easy-en.png")

        let accessible = try await HostedRenderHarness.render(
            sheet,
            locale: .en,
            width: 320,
            height: 2000,
            typeSize: .accessibility5,
            settleMilliseconds: 200
        )
        #expect(accessible.hasVisibleContent)
        #expect(accessible.pixelSize == CGSize(width: 320, height: 2000))
        Attachment.record(accessible.pngData, named: "party-settings-ax5-en.png")

        // Style controls alone grow vertically rather than clipping at
        // accessibility text sizes on a compact phone width.
        func controls(locale: AppLocale) -> some View {
            PlayerSubtitleStyleControls(
                syncOffset: 0.5,
                style: SubtitleStyle(
                    size: .large,
                    color: .yellow,
                    background: .translucent,
                    position: .low
                ),
                onAdjustSync: { _ in },
                onResetSync: {},
                onStyleChange: { _ in }
            )
            .padding(20)
            .environment(\.locale, locale.foundationLocale)
            .environment(\.layoutDirection, locale.direction == .rtl ? .rightToLeft : .leftToRight)
            .environment(\.marinerLayout, MarinerThemeLayout())
        }
        for locale in AppLocale.allCases {
            let standardHeight = RenderHarness.fittedHeight(controls(locale: locale), width: 320)
            let accessibleHeight = RenderHarness.fittedHeight(
                controls(locale: locale).dynamicTypeSize(.accessibility5),
                width: 320
            )
            #expect(standardHeight > 200, "\(locale.rawValue) style controls")
            #expect(
                accessibleHeight > standardHeight,
                "\(locale.rawValue) accessibility options should grow vertically, not clip"
            )
            let snapshot = try await HostedRenderHarness.render(
                PlayerSubtitleStyleControls(
                    syncOffset: 0.5,
                    style: SubtitleStyle(
                        size: .large,
                        color: .yellow,
                        background: .translucent,
                        position: .low
                    ),
                    onAdjustSync: { _ in },
                    onResetSync: {},
                    onStyleChange: { _ in }
                )
                .padding(20)
                .background(MarinerPalette.background),
                locale: locale,
                width: 320,
                height: 1800,
                typeSize: .accessibility5
            )
            #expect(snapshot.hasVisibleContent, "\(locale.rawValue)")
            if locale == .en {
                Attachment.record(snapshot.pngData, named: "party-style-ax5-en.png")
            } else if locale == .ar {
                Attachment.record(snapshot.pngData, named: "party-style-ax5-ar.png")
            }
        }
    }
}

@Suite("Hosted detail and home rendering")
@MainActor
struct HostedDetailRenderingTests {
    @Test("Continue Watching wraps large titles and isolates localized time from server metadata")
    func hostedLocalResume() async throws {
        func local(_ title: String) -> HomeLocalContinueWatching {
            HomeLocalContinueWatching(
                itemID: "m1", downloadID: "chosen", title: title,
                resume: PlaybackState(
                    mediaItemId: "m1", positionSeconds: 180, durationSeconds: 240,
                    completed: false, updatedAt: 12
                )
            )
        }
        let client = HostedFixtures.client
        let merged = HomeContinueWatchingEntry(serverItem: HostedFixtures.playable, localResume: local("Arrival"))
        let server = HomeContinueWatchingEntry(serverItem: HostedFixtures.playable, hasLocalCopy: true)
        let missing = HomeContinueWatchingEntry(serverItem: HostedFixtures.missing)
        let localOnly = HomeContinueWatchingEntry(localResume: local("Arrival"))
        #expect(localOnly.homePlayRoute == .offlinePlayer(itemId: "m1", downloadID: "chosen"))
        #expect(merged.homePlayRoute == localOnly.homePlayRoute)
        #expect(server.homePlayRoute == .onlinePlayer("m1"))
        #expect(missing.homePlayRoute == nil)
        for language in AppLocale.allCases {
            let strings = AppStrings.forLocale(language)
            #expect(merged.homePlayAction(serverAllowsResume: false).label(for: merged.displayTitle, in: strings)
                == "\(strings.home.resume), Arrival")
            #expect(server.homePlayAction(serverAllowsResume: false).label(for: server.displayTitle, in: strings)
                == strings.playNamed("Arrival"))
            #expect(server.homePlayAction(serverAllowsResume: true) == .resume)
            let fresh = HomeContinueWatchingEntry(serverItem: MediaItem(
                id: "fresh", libraryId: "movies", title: "Harbor"
            ))
            #expect(fresh.homePlayAction(serverAllowsResume: true).label(for: fresh.displayTitle, in: strings)
                == strings.playNamed("Harbor"))
            let subtitle = try #require(HomeContinueWatchingCopy.subtitle(
                for: merged, strings: strings, locale: language.foundationLocale, showsRating: false
            ))
            let time = try #require(strings.homeMinutesLeft(minutes: 1))
            #expect(subtitle.contains(time))
            if language == .ar {
                #expect(subtitle.contains("\u{2068}\(time)\u{2069}"))
            }
        }
        for language in [AppLocale.en, .ar] {
            let words = language == .ar ? "ضوء الفجر فوق الميناء" : "First light over the harbor"
            func height(_ count: Int) -> CGFloat {
                let title = Array(repeating: words, count: count).joined(separator: " ")
                return RenderHarness.fittedHeight(
                    HostedRenderHarness.prepared(
                        HomeContinueWatchingCard(entry: .init(localResume: local(title)), client: client),
                        locale: language, easyReading: true, typeSize: .accessibility3
                    ), width: 212
                )
            }
            #expect(height(4) > height(2))
            for width: CGFloat in [390, 820] {
                let entries: [HomeContinueWatchingEntry] = width == 390
                    ? [.init(localResume: local(words))]
                    : [merged, .init(serverItem: HostedFixtures.missing)]
                let capture = try await HostedRenderHarness.render(
                    NavigationStack {
                        HomeContinueWatchingRail(entries: entries, client: client)
                            .navigationDestination(for: AppRoute.self) { _ in EmptyView() }
                            .navigationDestination(for: ArtworkDestination.self) { _ in EmptyView() }
                    },
                    locale: language, width: width, height: 620,
                    easyReading: true, typeSize: .accessibility2
                )
                #expect(capture.hasVisibleContent)
                Attachment.record(capture.pngData, named: "resume-\(language.rawValue)-\(Int(width)).png")
            }
        }
    }

    @Test("Episode detail art does not advertise Play and accessibility titles grow past two lines")
    func episodeDetailArtAndTitle() throws {
        func row(_ title: String, missing: Bool = false) -> some View {
            EpisodeRowView(
                item: MediaItem(
                    id: "first", libraryId: "shows", title: title,
                    positionSeconds: 30, durationSeconds: 90, episodeNumber: 1,
                    missingSince: missing ? 1 : nil
                ),
                client: HostedFixtures.client
            )
        }

        for width: CGFloat in [240, 640] {
            let present = try #require(RenderHarness.render(row("First Light"), width: width, height: 110))
            let missing = try #require(RenderHarness.render(row("First Light", missing: true), width: width, height: 110))
            #expect(present.hasVisibleContent)
            // The detail thumbnail and progress are independent of playback eligibility.
            let artwork = CGRect(x: 0, y: 0, width: 120, height: 110)
            let first = try #require(present.image.cgImage?.cropping(to: artwork))
            let second = try #require(missing.image.cgImage?.cropping(to: artwork))
            #expect(UIImage(cgImage: first).pngData() == UIImage(cgImage: second).pngData())
        }

        for locale in [AppLocale.en, .ar] {
            let words = locale == .ar ? "ضوء الفجر فوق الميناء" : "First light over the harbor"
            func height(_ repeats: Int) -> CGFloat {
                let title = Array(repeating: words, count: repeats).joined(separator: " ")
                return RenderHarness.fittedHeight(
                    RenderHarness.localized(row(title), locale: locale)
                        .dynamicTypeSize(.accessibility3),
                    width: 288
                )
            }
            #expect(height(4) > height(2))
        }
    }

    private func castCrew(expanded: Bool) -> some View {
        CastCrewSectionView(
            cast: HostedFixtures.cast(count: 10),
            crew: [],
            client: HostedFixtures.client,
            castInitiallyExpanded: expanded
        )
        .padding(.vertical, MarinerSpacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
    }

    @Test("cast cards paint in hosted collapsed and expanded rails")
    func hostedCastCrewCards() async throws {
        let collapsed = try await HostedRenderHarness.render(
            castCrew(expanded: false),
            locale: .en,
            width: 1600,
            height: 360
        )
        let expanded = try await HostedRenderHarness.render(
            castCrew(expanded: true),
            locale: .en,
            width: 1600,
            height: 360
        )
        guard let background = collapsed.pixelColor(atX: 1540, y: 330) else {
            Issue.record("missing background sample")
            return
        }
        let backgroundRGB = (background.red, background.green, background.blue)
        let farRightCards = CGRect(x: 1000, y: 40, width: 240, height: 190)
        let collapsedCards = collapsed.nonBackgroundPixelCount(
            in: farRightCards,
            background: backgroundRGB
        )
        let expandedCards = expanded.nonBackgroundPixelCount(
            in: farRightCards,
            background: backgroundRGB
        )
        let firstCards = CGRect(x: 0, y: 40, width: 390, height: 200)
        let firstRow = collapsed.nonBackgroundPixelCount(
            in: firstCards,
            background: backgroundRGB
        )
        #expect(collapsed.hasVisibleContent)
        #expect(expanded.hasVisibleContent)
        #expect(firstRow > 2500, "visible cast cards should paint in the hosted rail")
        #expect(collapsedCards < 50, "collapsed rail hides cards beyond the first eight")
        #expect(expandedCards > 1500, "expanded rail paints the extra cast cards")
        #expect(collapsed.sha256 != expanded.sha256)
    }

    @Test("collapsed credit rails size to their card content inside a tall container")
    func collapsedCreditRailHeight() async throws {
        let recorder = LayoutHeightRecorder()
        let content = VStack(spacing: 0) {
            CastCrewSectionView(
                cast: HostedFixtures.cast(count: 10),
                crew: HostedFixtures.crew(count: 8),
                client: HostedFixtures.client
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                recorder.value = height
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        let root = HostedRenderHarness.prepared(content, locale: .en)
        let host = HostedRenderHost(root: root, size: CGSize(width: 390, height: 900))
        defer { host.tearDown() }
        try await host.settle()
        let snapshot = try host.snapshot()
        #expect(snapshot.hasVisibleContent)
        #expect(recorder.value > 300, "credit rails should include populated cards")
        #expect(recorder.value < 560, "horizontal rails must not absorb extra vertical space")
    }

    @Test("detail parity captures render populated cast and crew in collapsed, expanded, RTL and Easy Reading")
    func detailParityCaptures() async throws {
        func capture(
            locale: AppLocale,
            expanded: Bool,
            width: CGFloat,
            height: CGFloat,
            easyReading: Bool = false,
            name: String
        ) async throws {
            let view = DetailParityPreview(
                locale: locale,
                client: HostedFixtures.client,
                expanded: expanded
            )
            let snapshot = try await HostedRenderHarness.render(
                view,
                locale: locale,
                width: width,
                height: height,
                easyReading: easyReading
            )
            #expect(snapshot.hasVisibleContent, Comment(rawValue: name))
            #expect(snapshot.pixelSize == CGSize(width: width, height: height), Comment(rawValue: name))
            Attachment.record(snapshot.pngData, named: name)
        }
        try await capture(locale: .en, expanded: false, width: 390, height: 1000, name: "detail-parity-en.png")
        try await capture(locale: .ar, expanded: false, width: 390, height: 1000, name: "detail-parity-ar.png")
        try await capture(
            locale: .en,
            expanded: true,
            width: 390,
            height: 1000,
            name: "detail-parity-expanded-en.png"
        )
        try await capture(
            locale: .ar,
            expanded: true,
            width: 390,
            height: 1000,
            name: "detail-parity-expanded-ar.png"
        )
        try await capture(
            locale: .en,
            expanded: false,
            width: 390,
            height: 1000,
            easyReading: true,
            name: "detail-parity-easy-en.png"
        )
        try await capture(
            locale: .ar,
            expanded: false,
            width: 390,
            height: 1000,
            easyReading: true,
            name: "detail-parity-easy-ar.png"
        )
    }

    @Test("home parity captures render hosted wide cards in English and Arabic")
    func homeParityCaptures() async throws {
        for locale in [AppLocale.en, .ar] {
            let snapshot = try await HostedRenderHarness.render(
                HomeParityPreview(client: HostedFixtures.client),
                locale: locale,
                width: 460,
                height: 380
            )
            #expect(snapshot.hasVisibleContent)
            #expect(snapshot.pixelSize == CGSize(width: 460, height: 380))
            Attachment.record(snapshot.pngData, named: "home-parity-\(locale.rawValue).png")
        }
    }
}
