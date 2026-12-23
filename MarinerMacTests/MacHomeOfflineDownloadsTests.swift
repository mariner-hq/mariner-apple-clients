import AVFoundation
import Foundation
@testable import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private func macHomeAudioData() throws -> Data {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let frameCount: AVAudioFrameCount = 3_200
    do {
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channel = try #require(buffer.floatChannelData)
        channel[0].update(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
    }
    return try Data(contentsOf: url)
}

@MainActor
private final class MacHomePlayCapture {
    private(set) var calls: [(itemID: String, downloadID: String)] = []

    func record(_ itemID: String, _ downloadID: String) {
        calls.append((itemID, downloadID))
    }
}

private final class MacHomeBlockingGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var released = false

    func wait() {
        semaphore.wait()
    }

    func release() {
        lock.lock()
        if released {
            lock.unlock()
            return
        }
        released = true
        lock.unlock()
        semaphore.signal()
    }
}

@MainActor
private func macHomeShellRoot(
    session: SessionStore.Session,
    sessionStore: SessionStore,
    playOffline: MacPlayOfflineAction?
) -> some View {
    let theme = ThemeStore()
    let language = LanguageStore(deviceLanguage: "en")
    return MacLibraryShell(session: session)
        .environment(sessionStore)
        .environment(theme)
        .environment(language)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.scenePhase, .active)
        .environment(\.macPlayOffline, playOffline)
        .marinerThemeContext(.marinerDark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
}

@ViewBuilder
@MainActor
private func macHomeDirectRoot(
    home: HomeStore,
    session: SessionStore.Session,
    sessionStore: SessionStore,
    navigationSet: MarinerNavSet,
    onOpenDownloads: @escaping () -> Void
) -> some View {
    let content = MacHomeView(
        store: home,
        session: session,
        isVisible: true,
        fullNavigation: navigationSet == .full,
        onOpen: { _ in },
        navigationSet: navigationSet,
        onOpenDownloads: onOpenDownloads
    )
    .environment(sessionStore)
    .environment(PartyDiscoveryStore(client: session.client))
    .environment(\.marinerLayout, MarinerThemeLayout())
    .environment(\.locale, Locale(identifier: "en"))
    .environment(\.colorScheme, .dark)
    .environment(\.scenePhase, .active)
    .marinerThemeContext(.marinerDark)
    if let downloads = sessionStore.downloads {
        content.environment(downloads)
    } else {
        content
    }
}

@Suite("Mac Home offline downloads route")
@MainActor
struct MacHomeOfflineDownloadsRouteTests {
    @Test("route policy respects current viewer and navigation restrictions")
    func routePolicy() {
        for navigation in MarinerNavSet.allCases {
            #expect(
                MacHomeDownloadsRoutePolicy.showsRoute(
                    navigationSet: navigation,
                    isCurrentViewer: true,
                    hasValidatedLocalCopies: true
                )
            )
            #expect(
                !MacHomeDownloadsRoutePolicy.showsRoute(
                    navigationSet: navigation,
                    isCurrentViewer: false,
                    hasValidatedLocalCopies: true
                )
            )
            #expect(
                !MacHomeDownloadsRoutePolicy.showsRoute(
                    navigationSet: navigation,
                    isCurrentViewer: true,
                    hasValidatedLocalCopies: false
                )
            )
        }
    }
}

@Suite("Mac Home offline downloads hosted", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacHomeOfflineDownloadsHostedTests {
    private let strings = AppStrings.forLocale(.en)
    private let hostSize = CGSize(width: 1280, height: 900)

    @Test("cold offline failure opens local Downloads only with a validated copy")
    func coldFailureAndLocalRoute() async throws {
        let log = MacPartyRequestLog()
        let stub = MacPartyStubSession { request in
            log.append(request)
            throw URLError(.notConnectedToInternet)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let downloads = try #require(sessionStore.downloads)
        try macPlayerSeedDownload(
            root: downloads.directory,
            downloadID: "d1",
            mediaItemID: "local-film",
            title: "Offline Film",
            container: "wav",
            data: try macHomeAudioData()
        )
        let playCapture = MacHomePlayCapture()
        let host = MacPartyHost(
            root: macHomeShellRoot(
                session: session,
                sessionStore: sessionStore,
                playOffline: { itemID, downloadID in
                    playCapture.record(itemID, downloadID)
                }
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }

        try await macPartyWait("offline Home failure and validated route") {
            log.count(path: "/api/v1/home") >= 1
                && host.accessibilitySnapshot().contains(strings.home.couldNotLoad)
                && host.exists(identifier: "home.downloads.route")
        }
        try await host.settle()
        #expect(host.isEnabled(label: strings.common.tryAgain) == true)
        #expect(host.accessibilitySnapshot().contains(strings.home.couldNotLoad))
        #expect(host.press(identifier: "home.downloads.route"))
        let playLabel = "\(strings.downloads.playOffline), Offline Film"
        try await macPartyWait("local Downloads row appears without network") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Offline Film")
                && host.isEnabled(label: playLabel) == true
        }
        #expect(host.press(label: playLabel))
        try await macPartyWait("Play offline uses local copy") {
            playCapture.calls.contains {
                $0.itemID == "local-film" && $0.downloadID == "d1"
            }
        }
    }

    @Test("saved Play stays available while Downloads load is blocked and after it fails")
    func savedPlayWhileDownloadsLoadBlocked() async throws {
        let log = MacPartyRequestLog()
        let gate = MacHomeBlockingGate()
        let stub = MacPartyStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/downloads" {
                gate.wait()
            }
            throw URLError(.notConnectedToInternet)
        }
        defer { await stub.invalidate() }
        defer { gate.release() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let downloads = try #require(sessionStore.downloads)
        try macPlayerSeedDownload(
            root: downloads.directory,
            downloadID: "d1",
            mediaItemID: "local-film",
            title: "Offline Film",
            container: "wav",
            data: try macHomeAudioData()
        )
        let playCapture = MacHomePlayCapture()
        let host = MacPartyHost(
            root: macHomeShellRoot(
                session: session,
                sessionStore: sessionStore,
                playOffline: { itemID, downloadID in
                    playCapture.record(itemID, downloadID)
                }
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }
        let playLabel = "\(strings.downloads.playOffline), Offline Film"

        try await macPartyWait("offline Home failure and route") {
            host.exists(identifier: "home.downloads.route")
        }
        #expect(host.press(identifier: "home.downloads.route"))
        try await macPartyWait("blocked local Downloads keeps saved Play") {
            log.count(path: "/api/v1/downloads") == 1
                && downloads.isLoading
                && host.accessibilitySnapshot().contains("Offline Film")
                && host.isEnabled(label: playLabel) == true
        }
        #expect(host.press(label: playLabel))
        try await macPartyWait("Play offline works while refresh is blocked") {
            playCapture.calls.count == 1
        }

        gate.release()
        try await macPartyWait("failed Downloads refresh keeps saved Play") {
            !downloads.isLoading
                && downloads.errorMessage != nil
                && host.accessibilitySnapshot().contains("Offline Film")
                && host.isEnabled(label: playLabel) == true
        }
        try await host.settle()
        #expect(host.press(label: playLabel))
        try await macPartyWait("Play offline works after refresh failure") {
            playCapture.calls.count == 2
        }
        #expect(playCapture.calls.last?.itemID == "local-film")
        #expect(playCapture.calls.last?.downloadID == "d1")
    }

    @Test("Home resumes while loading, on failure and through online recovery")
    func onlineRecovery() async throws {
        let log = MacPartyRequestLog()
        let gate = MacHomeBlockingGate()
        let stub = MacPartyStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/home", log.count(path: "/api/v1/home") == 1 {
                gate.wait()
            }
            throw URLError(.notConnectedToInternet)
        }
        defer { await stub.invalidate() }
        defer { gate.release() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let downloads = try #require(sessionStore.downloads)
        try macPlayerSeedDownload(
            root: downloads.directory,
            downloadID: "d1",
            mediaItemID: "local-film",
            title: "Offline Film",
            container: "wav",
            data: try macHomeAudioData()
        )
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: "local-film", downloadID: "d1"))
        try #require(await downloads.saveLocalResume(for: copy, position: 40, duration: 100))
        let playCapture = MacHomePlayCapture()
        let resumeLabel = "\(strings.home.resume), Offline Film"
        let home = HomeStore()
        let load = Task { await home.load(client: session.client) }
        let host = MacPartyHost(
            root: macHomeDirectRoot(
                home: home,
                session: session,
                sessionStore: sessionStore,
                navigationSet: .full,
                onOpenDownloads: {}
            ).environment(\.macPlayOffline, { playCapture.record($0, $1) }),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }

        try await macPartyWait("stalled Home exposes the local resume and loading feedback") {
            guard case .loading = home.state else { return false }
            return log.count(path: "/api/v1/home") == 1
                && host.accessibilitySnapshot().contains(strings.home.loadingAccessibility)
                && host.isEnabled(label: resumeLabel) == true
        }
        try #require(host.press(identifier: "home.continueWatching.play.local-film"))
        try await macPartyWait("stalled Home resumes the validated rendition") {
            playCapture.calls.count == 1
        }
        #expect(playCapture.calls.first?.itemID == "local-film")
        #expect(playCapture.calls.first?.downloadID == "d1")
        Attachment.record(try host.bitmap().png, named: "mac-home-stalled.png")
        gate.release()
        await load.value
        try await macPartyWait("failed Home offers Downloads route") {
            host.exists(identifier: "home.downloads.route")
                && host.isEnabled(label: strings.common.tryAgain) == true
                && host.isEnabled(label: resumeLabel) == true
        }
        try #require(host.press(label: resumeLabel))
        try await macPartyWait("failed Home resumes the validated rendition") {
            playCapture.calls.count == 2
        }
        #expect(playCapture.calls.last?.itemID == "local-film")
        #expect(playCapture.calls.last?.downloadID == "d1")
        let homeJSON = try macPartyHomeJSON(
            continueWatching: [
                macPartyMovieObject(id: "m-recover", title: "Arrival", position: 60, duration: 600),
            ]
        )
        stub.setHandler { request in
            if request.url?.path == "/api/v1/home" {
                return .init(json: homeJSON)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        #expect(host.press(label: strings.common.tryAgain))
        try await macPartyWait("online retry loads Home and hides route") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Arrival")
                && host.isEnabled(label: resumeLabel) == true
                && !snapshot.contains(strings.home.couldNotLoad)
                && !host.exists(identifier: "home.downloads.route")
        }
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains("Arrival"))
        #expect(!snapshot.contains(strings.home.couldNotLoad))
        #expect(!host.exists(identifier: "home.downloads.route"))
    }

    @Test("corrupt copies and an expired viewer hide the route while keeping Retry")
    func invalidCopyAndViewerChange() async throws {
        let corruptStub = MacPartyStubSession { _ in throw URLError(.notConnectedToInternet) }
        defer { await corruptStub.invalidate() }
        let (corruptStore, corruptSession) = try macPartyMakeSession(stub: corruptStub)
        let corruptDownloads = try #require(corruptStore.downloads)
        try macPlayerSeedDownload(
            root: corruptDownloads.directory,
            downloadID: "d1",
            mediaItemID: "local-film",
            title: "Offline Film",
            container: "wav",
            data: Data(repeating: 0x43, count: 1024)
        )
        let corruptHome = HomeStore()
        await corruptHome.load(client: corruptSession.client)
        guard case .failed = corruptHome.state else {
            Issue.record("Expected offline Home load to fail")
            return
        }
        let corruptHost = MacPartyHost(
            root: macHomeDirectRoot(
                home: corruptHome,
                session: corruptSession,
                sessionStore: corruptStore,
                navigationSet: .kid,
                onOpenDownloads: {}
            ),
            size: hostSize
        )
        defer {
            corruptHost.tearDown()
            corruptStore.downloads?.stopMonitoring()
        }
        try await macPartyWait("corrupt Home failure retains Retry") {
            corruptHost.accessibilitySnapshot().contains(strings.home.couldNotLoad)
                && corruptHost.isEnabled(label: strings.common.tryAgain) == true
                && !corruptDownloads.localFiles.isEmpty
                && corruptDownloads.localCopiesSnapshot.generation > 0
        }
        try await Task.sleep(for: .milliseconds(300))
        try await corruptHost.settle()
        #expect(corruptHost.isEnabled(label: strings.common.tryAgain) == true)
        #expect(!corruptHost.exists(identifier: "home.downloads.route"))

        let allowedStub = MacPartyStubSession { _ in throw URLError(.notConnectedToInternet) }
        defer { await allowedStub.invalidate() }
        let (allowedStore, allowedSession) = try macPartyMakeSession(
            stub: allowedStub, user: macPartyUser(kind: "kid")
        )
        let allowedDownloads = try #require(allowedStore.downloads)
        try macPlayerSeedDownload(
            root: allowedDownloads.directory,
            downloadID: "d1",
            mediaItemID: "local-film",
            title: "Offline Film",
            container: "wav",
            data: try macHomeAudioData()
        )
        await allowedDownloads.restoreLocalCopies()
        let copy = try #require(allowedDownloads.localPlaybackCopy(for: "local-film", downloadID: "d1"))
        try #require(await allowedDownloads.saveLocalResume(for: copy, position: 40, duration: 100))
        let allowedHome = HomeStore()
        await allowedHome.load(client: allowedSession.client)
        guard case .failed = allowedHome.state else {
            Issue.record("Expected offline Home load to fail")
            return
        }
        let allowedHost = MacPartyHost(
            root: macHomeDirectRoot(
                home: allowedHome,
                session: allowedSession,
                sessionStore: allowedStore,
                navigationSet: .kid,
                onOpenDownloads: {}
            ).environment(\.macPlayOffline, { _, _ in Issue.record("Unexpected playback") }),
            size: hostSize
        )
        defer {
            allowedHost.tearDown()
            allowedStore.downloads?.stopMonitoring()
        }
        try await macPartyWait("kid Home exposes route for validated copy") {
            allowedHost.exists(identifier: "home.downloads.route")
                && allowedHost.accessibilitySnapshot().contains("Offline Film")
        }
        allowedStore.handleUnauthorized(for: allowedSession.client)
        try await macPartyWait("expired viewer hides Downloads route") {
            !allowedHost.exists(identifier: "home.downloads.route")
                && !allowedStore.isCurrent(allowedSession.client)
                && !allowedHost.accessibilitySnapshot().contains("Offline Film")
        }
        #expect(!allowedHost.exists(identifier: "home.downloads.route"))
    }
}
