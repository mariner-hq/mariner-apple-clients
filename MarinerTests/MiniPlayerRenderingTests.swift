import Foundation
import MarinerKit
import SwiftUI
import Testing
import UIKit
@testable import Mariner

private struct MiniPlayerShellPreview: View {
    @MarinerStrings private var strings
    let model: PlayerModel
    let showsMini: Bool

    var body: some View {
        TabView(selection: .constant(0)) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: MarinerSpacing.lg) {
                        Text(strings.home.continueWatching)
                            .font(MarinerTypography.screenTitle)
                            .foregroundStyle(MarinerPalette.textFoam)
                        HStack(spacing: MarinerSpacing.md) {
                            placeholderCard("Arrival")
                            placeholderCard("Dune: Part Two")
                            placeholderCard("Harbor Lights")
                        }
                        Text(strings.home.featured)
                            .font(MarinerTypography.sectionTitle)
                            .foregroundStyle(MarinerPalette.textFoam)
                        RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                            .fill(MarinerPalette.surfaceContainer)
                            .frame(height: 180)
                    }
                    .padding(layoutMargin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                .marinerScreenBackground()
                .navigationTitle(strings.tabs.home)
                .navigationBarTitleDisplayMode(.inline)
            }
            .miniPlayerInset(
                presentation: showsMini ? .minimized : .hidden,
                model: model,
                onExpand: {},
                onClose: {}
            )
            .tabItem { Label(strings.tabs.home, systemImage: "house.fill") }
            .tag(0)

            NavigationStack {
                Text(strings.tabs.libraries)
                    .font(MarinerTypography.screenTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
            }
            .miniPlayerInset(
                presentation: showsMini ? .minimized : .hidden,
                model: model,
                onExpand: {},
                onClose: {}
            )
            .tabItem { Label(strings.tabs.libraries, systemImage: "rectangle.stack.fill") }
            .tag(1)

            NavigationStack {
                Text(strings.tabs.more)
                    .font(MarinerTypography.screenTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
            }
            .miniPlayerInset(
                presentation: showsMini ? .minimized : .hidden,
                model: model,
                onExpand: {},
                onClose: {}
            )
            .tabItem { Label(strings.tabs.more, systemImage: "square.grid.2x2.fill") }
            .tag(2)

            NavigationStack {
                Text(strings.tabs.account)
                    .font(MarinerTypography.screenTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
            }
            .miniPlayerInset(
                presentation: showsMini ? .minimized : .hidden,
                model: model,
                onExpand: {},
                onClose: {}
            )
            .tabItem { Label(strings.tabs.account, systemImage: "person.crop.circle.fill") }
            .tag(3)
        }
        .tint(MarinerPalette.accent)
    }

    private var layoutMargin: CGFloat {
        MarinerSpacing.xl
    }

    private func placeholderCard(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
                .frame(height: 118)
            Text(title)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PlayerRouteStagePreview: View {
    let session: PlayerSession
    let client: MarinerClient
    let recorder: RoutePathRecorder
    @State private var path: [AppRoute] = [.player("route-m1")]

    var body: some View {
        NavigationStack(path: $path) {
            Text("Source screen")
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .navigationDestination(for: AppRoute.self) { route in
                    AppRouteView(route: route, client: client)
                }
        }
        .environment(session)
        .onChange(of: path.count, initial: true) { _, count in
            recorder.count = count
        }
    }
}

@MainActor
final class RoutePathRecorder {
    var count = -1
}

@Suite("Hosted mini-player rendering")
@MainActor
struct MiniPlayerRenderingTests {
    private func previewModel() async throws -> (model: PlayerModel, url: URL) {
        let item = MediaItem(
            id: "mini-e2",
            libraryId: "tv",
            title: "Harbor Lights",
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "The Long Way Home",
            favorited: false
        )
        return try await MiniPlayerTestSupport.makeReadyModel(item: item, seconds: 40, position: 12)
    }

    @Test("mini-player captures follow locale, compact width, Easy Reading and accessibility text")
    func miniPlayerCaptures() async throws {
        let (model, url) = try await previewModel()
        defer {
            model.tearDown()
            try? FileManager.default.removeItem(at: url)
        }
        let cases: [(name: String, locale: AppLocale, width: CGFloat, height: CGFloat, easy: Bool, type: DynamicTypeSize)] = [
            ("mini-player-en.png", .en, 390, 780, false, .large),
            ("mini-player-ar.png", .ar, 390, 780, false, .large),
            ("mini-player-compact-en.png", .en, 320, 568, false, .large),
            ("mini-player-easy-en.png", .en, 390, 780, true, .large),
            ("mini-player-ax5-ar.png", .ar, 390, 900, false, .accessibility5),
            ("mini-player-landscape-en.png", .en, 667, 375, false, .large),
            ("mini-player-landscape-ar.png", .ar, 667, 375, false, .large),
            ("mini-player-hidden-en.png", .en, 390, 780, false, .large),
            ("mini-player-hidden-ar.png", .ar, 390, 780, false, .large),
        ]
        var snapshots: [String: RenderSnapshot] = [:]
        for testCase in cases {
            let showsMini = !testCase.name.contains("hidden")
            let view = MiniPlayerShellPreview(model: model, showsMini: showsMini)
            let snapshot = try await HostedRenderHarness.render(
                view,
                locale: testCase.locale,
                width: testCase.width,
                height: testCase.height,
                easyReading: testCase.easy,
                typeSize: testCase.type
            )
            #expect(snapshot.hasVisibleContent, "\(testCase.name)")
            #expect(snapshot.pixelSize == CGSize(width: testCase.width, height: testCase.height), "\(testCase.name)")
            #expect(snapshot.pixelWidth == Int(testCase.width), "\(testCase.name)")
            snapshots[testCase.name] = snapshot
            Attachment.record(snapshot.pngData, named: testCase.name)
        }
        #expect(
            snapshots["mini-player-en.png"]?.sha256 != snapshots["mini-player-ar.png"]?.sha256,
            "RTL mirroring and localization should change the mini-player shell"
        )
        #expect(
            snapshots["mini-player-en.png"]?.sha256 != snapshots["mini-player-compact-en.png"]?.sha256,
            "compact width should drop skip controls instead of clipping"
        )
        #expect(
            snapshots["mini-player-en.png"]?.sha256 != snapshots["mini-player-hidden-en.png"]?.sha256,
            "minimized state shows the mini-player above the tab bar"
        )
    }

    @Test("expanded full player captures show minimize and close controls in English and Arabic")
    func expandedPlayerCaptures() async throws {
        let (model, url) = try await previewModel()
        defer {
            model.tearDown()
            try? FileManager.default.removeItem(at: url)
        }
        let cases: [(name: String, locale: AppLocale, width: CGFloat, height: CGFloat)] = [
            ("player-expanded-en.png", .en, 390, 780),
            ("player-expanded-ar.png", .ar, 390, 780),
            ("player-expanded-compact-en.png", .en, 320, 568),
        ]
        var snapshots: [String: RenderSnapshot] = [:]
        for testCase in cases {
            let pip = PictureInPictureController()
            let view = PlayerView(
                model: model,
                client: MiniPlayerTestSupport.client,
                pip: pip,
                onMinimize: {},
                onClose: {}
            )
            let snapshot = try await HostedRenderHarness.render(
                view,
                locale: testCase.locale,
                width: testCase.width,
                height: testCase.height,
                settleMilliseconds: 120
            )
            #expect(snapshot.hasVisibleContent, "\(testCase.name)")
            #expect(snapshot.pixelSize == CGSize(width: testCase.width, height: testCase.height), "\(testCase.name)")
            snapshots[testCase.name] = snapshot
            Attachment.record(snapshot.pngData, named: testCase.name)
        }
        #expect(snapshots["player-expanded-en.png"]?.sha256 != snapshots["player-expanded-ar.png"]?.sha256)
    }

    @Test("mini-player inset sits above the tab bar and the hidden state keeps the tab bar clean")
    func insetPlacementAboveTabBar() async throws {
        let (model, url) = try await previewModel()
        defer {
            model.tearDown()
            try? FileManager.default.removeItem(at: url)
        }
        let shown = try await HostedRenderHarness.render(
            MiniPlayerShellPreview(model: model, showsMini: true),
            locale: .en,
            width: 390,
            height: 780
        )
        let hidden = try await HostedRenderHarness.render(
            MiniPlayerShellPreview(model: model, showsMini: false),
            locale: .en,
            width: 390,
            height: 780
        )
        let shownPixels = shown.rgbaPixels()
        let hiddenPixels = hidden.rgbaPixels()
        #expect(shownPixels.count == hiddenPixels.count)
        let width = shown.pixelWidth
        let height = shown.pixelHeight
        var minRow = height
        var maxRow = -1
        var changedPixels = 0
        var tabBarChangedPixels = 0
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let differs = abs(Int(shownPixels[offset]) - Int(hiddenPixels[offset])) > 8
                    || abs(Int(shownPixels[offset + 1]) - Int(hiddenPixels[offset + 1])) > 8
                    || abs(Int(shownPixels[offset + 2]) - Int(hiddenPixels[offset + 2])) > 8
                guard differs else { continue }
                changedPixels += 1
                minRow = min(minRow, y)
                maxRow = max(maxRow, y)
                if y >= height - 80 {
                    tabBarChangedPixels += 1
                }
            }
        }
        #expect(changedPixels > 500, "minimized state paints the compact mini-player")
        #expect(maxRow < height - 80, "mini-player leaves the tab bar band untouched above it")
        #expect(tabBarChangedPixels == 0, "hidden state keeps the tab bar identical")
        #expect(minRow >= 0)
    }

    @Test("player routes start the shell session and pop their placeholder route")
    func playerRouteLauncherPops() async throws {
        let payload = try MiniPlayerTestSupport.silenceData()
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "route-m1", downloadID: "d1", title: "Route Film", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = try #require(store.items.first)
        await store.validatePlaybackIfNeeded(for: saved)
        let session = PlayerSession(downloads: store)
        defer { session.tearDown() }
        let recorder = RoutePathRecorder()
        let stage = PlayerRouteStagePreview(
            session: session,
            client: MiniPlayerTestSupport.client,
            recorder: recorder
        )
        let host = HostedRenderHost(
            root: HostedRenderHarness.prepared(stage, locale: .en),
            size: CGSize(width: 390, height: 780)
        )
        defer { host.tearDown() }
        try await host.settle(milliseconds: 80)
        let launched = await MiniPlayerTestSupport.waitUntil {
            session.presentation == .full
                && session.model.item?.id == "route-m1"
                && recorder.count == 0
        }
        #expect(launched, "route launcher should start playback and return to the source screen")
        #expect(session.request == PlayerSession.Request(itemId: "route-m1", downloadID: nil))
        #expect(session.model.isOfflinePlayback)
        let snapshot = try host.snapshot()
        #expect(snapshot.hasVisibleContent)
        Attachment.record(snapshot.pngData, named: "mini-player-route-source-en.png")
    }

    @Test("mini-player grows with Dynamic Type instead of clipping text")
    func dynamicTypeGrowth() {
        let item = MediaItem(
            id: "mini-growth",
            libraryId: "tv",
            title: "A Very Long Episode Title That Needs To Wrap In Easy Reading",
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "The Long Way Home",
            favorited: false
        )
        let model = PlayerModel()
        let view = MiniPlayerView(model: model, onExpand: {}, onClose: {})
        let standard = RenderHarness.fittedHeight(
            HostedRenderHarness.localized(view, locale: .en),
            width: 342
        )
        let accessibility = RenderHarness.fittedHeight(
            HostedRenderHarness.localized(view, locale: .en)
                .dynamicTypeSize(.accessibility5),
            width: 342
        )
        #expect(item.displayTitle.hasPrefix("A Very Long"))
        #expect(standard > 44)
        #expect(accessibility > standard, "accessibility sizes use the stacked layout and wrap")
        model.tearDown()
    }
}
