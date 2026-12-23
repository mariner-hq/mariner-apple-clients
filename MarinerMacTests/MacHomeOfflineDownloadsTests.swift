import AVFoundation
import Foundation
@testable import MarinerKit
import Observation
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
    play: MacPlayAction? = nil,
    playOnline: MacPlayAction? = nil,
    playOffline: MacPlayOfflineAction? = nil
) -> some View {
    let theme = ThemeStore()
    let language = LanguageStore(deviceLanguage: "en")
    return MacLibraryShell(session: session)
        .environment(sessionStore)
        .environment(theme)
        .environment(language)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.scenePhase, .active)
        .environment(\.macPlay, play)
        .environment(\.macPlayOnline, playOnline)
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

// MARK: - Sheet gating for Home and Downloads playback and offline validation

private let macHomePreferencesPath = "/api/v1/me/preferences"
private let macHomeOnboardingSavePath = "/api/v1/me/preferences/onboarding.tour_completed"

private func macHomeOnboardingPreferencesJSON(_ completed: Bool) -> String {
    macAccountPreferencesJSON([
        macAccountPreferenceJSON(
            key: "onboarding.tour_completed",
            value: completed ? "true" : "false",
            source: completed ? "profile" : "default",
            kind: "bool",
            section: "onboarding",
            hidden: true
        ),
    ])
}

@MainActor
private final class MacHomeRoutePlayRecorder {
    private(set) var generic: [String] = []
    private(set) var online: [String] = []
    private(set) var offline: [(itemID: String, downloadID: String)] = []

    func recordGeneric(_ item: MediaItem) {
        generic.append(item.id)
    }

    func recordOnline(_ item: MediaItem) {
        online.append(item.id)
    }

    func recordOffline(_ itemID: String, _ downloadID: String) {
        offline.append((itemID, downloadID))
    }
}

private final class MacHomeProbeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() {
        lock.withLock { storage += 1 }
    }

    var count: Int {
        lock.withLock { storage }
    }
}

private final class MacShellSheetGateProbe {
    var attached = false
}

@MainActor
@Observable
private final class MacHomeActivityTestModel {
    var scenePhase: ScenePhase
    var sheetPresented: Bool

    init(scenePhase: ScenePhase = .active, sheetPresented: Bool = false) {
        self.scenePhase = scenePhase
        self.sheetPresented = sheetPresented
    }
}

@MainActor
private func macHomeCompleteFirstRunTour<Content: View>(
    host: MacPartyHost<Content>,
    strings: AppStrings
) async throws {
    try await macPartyWait("onboarding sheet attaches") {
        MacWindowSheetProbe.hasAttachedSheet
            && host.accessibilitySnapshotIncludingSheets().contains(strings.tour.step1Title)
    }
    try await host.settle()
    for step in 2...5 {
        #expect(host.isEnabledInApplication(label: strings.tour.next) == true)
        #expect(host.pressInApplication(label: strings.tour.next))
        try await macPartyWait("tour advances to step \(step)") {
            host.accessibilitySnapshotIncludingSheets().contains(strings.tourStepOf(step, 5))
        }
        try await host.settle()
    }
    #expect(host.isEnabledInApplication(label: strings.tour.done) == true)
    #expect(host.pressInApplication(label: strings.tour.done))
}

private struct MacHomeActivityTestRoot: View {
    let model: MacHomeActivityTestModel
    let home: HomeStore
    let session: SessionStore.Session
    let sessionStore: SessionStore
    let downloads: DownloadsStore
    let discovery: PartyDiscoveryStore
    let navigationSet: MarinerNavSet
    let onOpenDownloads: () -> Void

    var body: some View {
        MacHomeView(
            store: home,
            session: session,
            isVisible: true,
            fullNavigation: navigationSet == .full,
            onOpen: { _ in },
            navigationSet: navigationSet,
            onOpenDownloads: onOpenDownloads
        )
        .environment(sessionStore)
        .environment(downloads)
        .environment(discovery)
        .environment(\.marinerLayout, MarinerThemeLayout())
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.colorScheme, .dark)
        .environment(\.scenePhase, model.scenePhase)
        .environment(\.macSheetPresented, model.sheetPresented)
        .marinerThemeContext(.marinerDark)
    }
}

@Suite("Mac Home sheet playback and offline validation", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacHomeSheetPlaybackAndValidationTests {
    private let strings = AppStrings.forLocale(.en)
    private let hostSize = CGSize(width: 1280, height: 1000)

    @Test("stale play closures observe pending and attached sheets until dismissal")
    func stalePlayClosuresObserveLiveSheetGate() {
        let probe = MacShellSheetGateProbe()
        let gate = MacShellSheetGate(attachedSheetProbe: { probe.attached })
        var generic: [String] = []
        var online: [String] = []
        var offline: [String] = []
        let play: MacPlayAction = { item in
            guard gate.allowsPlayback(
                isCurrentSession: true,
                partyBlocksSoloPlayback: false
            ) else { return }
            generic.append(item.id)
        }
        let playOnline: MacPlayAction = { item in
            guard gate.allowsPlayback(
                isCurrentSession: true,
                partyBlocksSoloPlayback: false
            ) else { return }
            online.append(item.id)
        }
        let playOffline: MacPlayOfflineAction = { itemID, downloadID in
            guard gate.allowsPlayback(
                isCurrentSession: true,
                partyBlocksSoloPlayback: false
            ) else { return }
            offline.append("\(itemID):\(downloadID)")
        }
        let item = MediaItem(id: "m1", libraryId: "movies", title: "Arrival")

        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        #expect(generic == ["m1"])
        #expect(online == ["m1"])
        #expect(offline == ["m1:d1"])

        gate.updatePending(search: true, downloadOptions: false, onboarding: false)
        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        gate.updatePending(search: false, downloadOptions: true, onboarding: false)
        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        gate.updatePending(search: false, downloadOptions: false, onboarding: true)
        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        #expect(generic.count == 1)
        #expect(online.count == 1)
        #expect(offline.count == 1)

        gate.updatePending(search: false, downloadOptions: false, onboarding: false)
        probe.attached = true
        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        #expect(generic.count == 1)
        #expect(online.count == 1)
        #expect(offline.count == 1)

        gate.setSearchPresented(true)
        probe.attached = false
        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        gate.setSearchPresented(false)
        gate.setDownloadOptionsPresented(true)
        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        gate.setDownloadOptionsPresented(false)
        gate.beginAttachedSheet()
        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        #expect(generic.count == 1)
        #expect(online.count == 1)
        #expect(offline.count == 1)

        gate.endAttachedSheet()
        play(item)
        playOnline(item)
        playOffline("m1", "d1")
        #expect(generic == ["m1", "m1"])
        #expect(online == ["m1", "m1"])
        #expect(offline == ["m1:d1", "m1:d1"])
        #expect(!gate.allowsPlayback(isCurrentSession: false, partyBlocksSoloPlayback: false))
        #expect(!gate.allowsPlayback(isCurrentSession: true, partyBlocksSoloPlayback: true))
        #expect(gate.allowsPlayback(isCurrentSession: true, partyBlocksSoloPlayback: false))
    }

    @Test("Home play routes wait behind a shell sheet and resume after its own action")
    func homePlayRoutesBehindOnboardingSheet() async throws {
        let log = MacPartyRequestLog()
        let homeJSON = try macPartyHomeJSON(
            continueWatching: [
                macPartyMovieObject(id: "voyage", title: "Voyage", position: 60, duration: 600),
            ],
            upNext: [
                macPartyMovieObject(id: "next-up", title: "Next Up"),
            ]
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path == "/api/v1/home" { return .init(json: homeJSON) }
            if path == "/api/v1/parties" { return .init(json: "[]") }
            if path == macHomePreferencesPath, method == "GET" {
                return .init(json: macHomeOnboardingPreferencesJSON(false))
            }
            if path == macHomeOnboardingSavePath, method == "PUT" {
                return .init(json: macAccountAppliedJSON(
                    key: "onboarding.tour_completed",
                    valueJSON: "true"
                ))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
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
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: "local-film", downloadID: "d1"))
        try #require(await downloads.saveLocalResume(for: copy, position: 40, duration: 100))
        let recorder = MacHomeRoutePlayRecorder()
        let host = MacPartyHost(
            root: macHomeShellRoot(
                session: session,
                sessionStore: sessionStore,
                play: { recorder.recordGeneric($0) },
                playOnline: { recorder.recordOnline($0) },
                playOffline: { recorder.recordOffline($0, $1) }
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }

        try await macPartyWait("onboarding sheet and Home play routes ready") {
            MacWindowSheetProbe.hasAttachedSheet
                && host.accessibilitySnapshotIncludingSheets().contains(strings.tour.step1Title)
                && host.exists(identifier: "home.upNext.play.next-up")
                && host.exists(identifier: "home.continueWatching.play.voyage")
        }
        try await host.settle()

        #expect(host.press(identifier: "home.upNext.play.next-up"))
        #expect(host.press(identifier: "home.continueWatching.play.voyage"))
        if host.exists(identifier: "home.continueWatching.play.local-film") {
            #expect(host.press(identifier: "home.continueWatching.play.local-film"))
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(recorder.generic.isEmpty)
        #expect(recorder.online.isEmpty)
        #expect(recorder.offline.isEmpty)

        try await macHomeCompleteFirstRunTour(host: host, strings: strings)
        try await macPartyWait("sheet action saves") {
            log.count(path: macHomeOnboardingSavePath, method: "PUT") == 1
        }
        try await macPartyWait("sheet content dismisses") {
            !host.accessibilitySnapshotIncludingSheets().contains(strings.tour.title)
        }
        try await macPartyWait("sheet probe clears") {
            !MacWindowSheetProbe.hasAttachedSheet
        }
        try await host.settle()
        try await macPartyWait("Home play routes return after dismissal") {
            host.exists(identifier: "home.upNext.play.next-up")
                && host.exists(identifier: "home.continueWatching.play.voyage")
                && host.exists(identifier: "home.continueWatching.play.local-film")
        }

        try #require(host.press(identifier: "home.upNext.play.next-up"))
        try await macPartyWait("generic route plays") { recorder.generic == ["next-up"] }
        try #require(host.press(identifier: "home.continueWatching.play.voyage"))
        try await macPartyWait("explicit server route plays") { recorder.online == ["voyage"] }
        try #require(host.press(identifier: "home.continueWatching.play.local-film"))
        try await macPartyWait("offline route plays") {
            recorder.offline.contains { $0.itemID == "local-film" && $0.downloadID == "d1" }
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.generic == ["next-up"])
        #expect(recorder.online == ["voyage"])
        #expect(recorder.offline.count == 1)
        #expect(recorder.offline.last?.itemID == "local-film")
        #expect(recorder.offline.last?.downloadID == "d1")
    }

    @Test("Downloads offline play waits behind a delete confirmation and resumes after cancel")
    func downloadsPlayBehindDeleteConfirmation() async throws {
        let stub = MacPartyStubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" || path == "/api/v1/downloads" {
                throw URLError(.notConnectedToInternet)
            }
            if path == "/api/v1/parties" { return .init(json: "[]") }
            if path == macHomePreferencesPath {
                return .init(json: macHomeOnboardingPreferencesJSON(true))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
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
        let recorder = MacHomeRoutePlayRecorder()
        let host = MacPartyHost(
            root: macHomeShellRoot(
                session: session,
                sessionStore: sessionStore,
                playOffline: { recorder.recordOffline($0, $1) }
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }

        try await macPartyWait("offline Home offers local Downloads") {
            host.exists(identifier: "home.downloads.route")
        }
        #expect(host.press(identifier: "home.downloads.route"))
        let playLabel = "\(strings.downloads.playOffline), Offline Film"
        let deleteLabel = "\(strings.downloads.delete), Offline Film"
        try await macPartyWait("local Downloads ready") {
            host.isEnabled(label: playLabel) == true
                && host.isEnabled(label: deleteLabel) == true
        }
        try #require(host.press(label: playLabel))
        try await macPartyWait("offline Downloads plays") {
            recorder.offline.contains { $0.itemID == "local-film" && $0.downloadID == "d1" }
        }
        #expect(recorder.offline.count == 1)

        try #require(host.press(label: deleteLabel))
        try await macPartyWait("delete confirmation attaches") {
            MacWindowSheetProbe.hasAttachedSheet
                && host.accessibilitySnapshotIncludingSheets().contains(strings.downloads.deleteBody)
        }
        try await host.settle()

        #expect(host.press(label: playLabel))
        try await Task.sleep(for: .milliseconds(150))
        #expect(recorder.offline.count == 1)

        #expect(host.pressInConfirmation(label: strings.downloads.cancel))
        try await macPartyWait("delete confirmation body clears") {
            !host.accessibilitySnapshotIncludingSheets().contains(strings.downloads.deleteBody)
        }
        try await macPartyWait("delete confirmation sheet detaches") {
            !MacWindowSheetProbe.hasAttachedSheet
        }
        try await host.settle()
        #expect(host.isEnabled(label: playLabel) == true)
        try #require(host.press(label: playLabel))
        try await macPartyWait("offline Downloads resumes after dismissal") {
            recorder.offline.count == 2
        }
        #expect(recorder.offline.last?.itemID == "local-film")
        #expect(recorder.offline.last?.downloadID == "d1")
    }

    @Test("Home local Continue Watching validation pauses behind sheets and resumes once")
    func localContinueWatchingValidationGating() async throws {
        let log = MacPartyRequestLog()
        let homeJSON = try macPartyHomeJSON()
        let stub = MacPartyStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/home" { return .init(json: homeJSON) }
            return .init(json: "[]")
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let home = HomeStore()
        await home.load(client: session.client)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-mac-home-validation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let counter = MacHomeProbeCounter()
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            playbackProbe: { _ in
                counter.increment()
                throw URLError(.notConnectedToInternet)
            }
        )
        defer { downloads.invalidate() }
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d1",
            mediaItemID: "local-film",
            title: "Offline Film",
            container: "wav",
            data: try macHomeAudioData()
        )
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: "local-film", downloadID: "d1"))
        try #require(await downloads.saveLocalResume(for: copy, position: 40, duration: 100))
        let model = MacHomeActivityTestModel()
        let discovery = PartyDiscoveryStore(sleep: { _ in
            try await Task.sleep(for: .seconds(60))
        })
        discovery.bind(to: session.client)
        let host = MacPartyHost(
            root: MacHomeActivityTestRoot(
                model: model,
                home: home,
                session: session,
                sessionStore: sessionStore,
                downloads: downloads,
                discovery: discovery,
                navigationSet: .simple,
                onOpenDownloads: {}
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        try await macPartyWait("initial local Continue Watching validation") {
            counter.count == 1
        }
        try await Task.sleep(for: .milliseconds(120))
        #expect(counter.count == 1)

        model.sheetPresented = true
        try await Task.sleep(for: .milliseconds(100))
        #expect(counter.count == 1)
        try #require(await downloads.saveLocalResume(for: copy, position: 50, duration: 100))
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 1)
        try #require(await downloads.saveLocalResume(for: copy, position: 55, duration: 100))
        try await Task.sleep(for: .milliseconds(150))
        #expect(counter.count == 1)

        model.sheetPresented = false
        try await macPartyWait("resumes once on sheet dismissal") {
            counter.count == 2
        }
        try await Task.sleep(for: .milliseconds(180))
        #expect(counter.count == 2)

        model.scenePhase = .inactive
        try await Task.sleep(for: .milliseconds(100))
        try #require(await downloads.saveLocalResume(for: copy, position: 60, duration: 100))
        try await Task.sleep(for: .milliseconds(150))
        #expect(counter.count == 2)
        model.scenePhase = .active
        try await macPartyWait("resumes once on activation") {
            counter.count == 3
        }
        try await Task.sleep(for: .milliseconds(180))
        #expect(counter.count == 3)

        model.scenePhase = .inactive
        try await Task.sleep(for: .milliseconds(80))
        model.sheetPresented = true
        try await Task.sleep(for: .milliseconds(60))
        try #require(await downloads.saveLocalResume(for: copy, position: 70, duration: 100))
        try await Task.sleep(for: .milliseconds(100))
        model.scenePhase = .active
        try await Task.sleep(for: .milliseconds(180))
        #expect(counter.count == 3)
        model.sheetPresented = false
        try await macPartyWait("resumes once after dismissal and activation both clear") {
            counter.count == 4
        }
        try await Task.sleep(for: .milliseconds(180))
        #expect(counter.count == 4)
    }

    @Test("failed Home offline validation pauses behind sheets and resumes once")
    func failedHomeOfflineValidationGating() async throws {
        let stub = MacPartyStubSession { request in
            if request.url?.path == "/api/v1/home" {
                throw URLError(.notConnectedToInternet)
            }
            return .init(json: "[]")
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let home = HomeStore()
        await home.load(client: session.client)
        guard case .failed = home.state else {
            Issue.record("Expected offline Home load to fail")
            return
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-mac-home-failed-validation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let counter = MacHomeProbeCounter()
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            playbackProbe: { _ in
                counter.increment()
                throw URLError(.notConnectedToInternet)
            }
        )
        defer { downloads.invalidate() }
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d1",
            mediaItemID: "local-film",
            title: "Offline Film",
            container: "wav",
            data: try macHomeAudioData()
        )
        let model = MacHomeActivityTestModel(scenePhase: .active, sheetPresented: true)
        let discovery = PartyDiscoveryStore(sleep: { _ in
            try await Task.sleep(for: .seconds(60))
        })
        discovery.bind(to: session.client)
        let host = MacPartyHost(
            root: MacHomeActivityTestRoot(
                model: model,
                home: home,
                session: session,
                sessionStore: sessionStore,
                downloads: downloads,
                discovery: discovery,
                navigationSet: .simple,
                onOpenDownloads: {}
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        try await Task.sleep(for: .milliseconds(300))
        #expect(counter.count == 0)

        model.sheetPresented = false
        try await macPartyWait("failed Home validates once on dismissal") {
            counter.count == 1
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 1)

        model.scenePhase = .inactive
        try await Task.sleep(for: .milliseconds(120))
        model.scenePhase = .active
        try await macPartyWait("failed Home validates once on activation") {
            counter.count == 2
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 2)

        model.scenePhase = .inactive
        try await Task.sleep(for: .milliseconds(80))
        model.sheetPresented = true
        try await Task.sleep(for: .milliseconds(80))
        model.scenePhase = .active
        try await Task.sleep(for: .milliseconds(180))
        #expect(counter.count == 2)
        model.sheetPresented = false
        try await macPartyWait("failed Home validates once after both gates clear") {
            counter.count == 3
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 3)
    }
}
