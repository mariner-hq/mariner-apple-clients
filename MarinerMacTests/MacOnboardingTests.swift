import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private func macOnboardingPreferencesJSON(_ completed: Bool) -> String {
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

private let macOnboardingNotFoundJSON = #"{"code":"not_found","message":"missing"}"#

@Suite("Mac onboarding first-run and replay", .timeLimit(.minutes(1)))
@MainActor
struct MacOnboardingModelTests {
    private let preferencesPath = "/api/v1/me/preferences"
    private let savePath = "/api/v1/me/preferences/onboarding.tour_completed"

    @Test("first run loads once per account, writes only on explicit completion and replays locally")
    func firstRunCompletionAndReplay() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path == "/api/v1/me/preferences", method == "GET" {
                return .init(json: macOnboardingPreferencesJSON(false))
            }
            if path == "/api/v1/me/preferences/onboarding.tour_completed", method == "PUT" {
                return .init(json: macAccountAppliedJSON(
                    key: "onboarding.tour_completed",
                    valueJSON: "true"
                ))
            }
            return .init(status: 404, json: macOnboardingNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let model = MacOnboardingModel()

        #expect(model.presentation == nil)
        await model.loadIfNeeded(session: active, sessionStore: rig.store)
        await model.loadIfNeeded(session: active, sessionStore: rig.store)

        #expect(log.count(path: preferencesPath, method: "GET") == 1)
        #expect(model.loadState == .loaded)
        #expect(model.presentation == .firstRun)
        #expect(!model.tourCompleted)
        #expect(!model.saveFailed)
        #expect(log.count(path: savePath, method: "PUT") == 0)

        model.presentReplay()
        #expect(model.presentation == .firstRun)

        await model.completeFirstRun(session: active, sessionStore: rig.store)
        #expect(model.tourCompleted)
        #expect(model.presentation == nil)
        #expect(!model.saveFailed)
        let writes = log.requests(path: savePath, method: "PUT")
        #expect(writes.count == 1)
        let write = try #require(writes.first)
        #expect(macAccountJSONBody(write)?["value"] as? Bool == true)

        model.presentReplay()
        #expect(model.presentation == .replay)
        model.finishReplay()
        #expect(model.presentation == nil)
        #expect(log.count(path: savePath, method: "PUT") == 1)
        #expect(log.count(path: preferencesPath, method: "GET") == 1)
    }

    @Test("completed accounts skip first run and manual replay never writes")
    func completedAccountAndReplay() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/preferences" {
                return .init(json: macOnboardingPreferencesJSON(true))
            }
            return .init(status: 404, json: macOnboardingNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let model = MacOnboardingModel()

        await model.loadIfNeeded(session: active, sessionStore: rig.store)
        #expect(model.loadState == .loaded)
        #expect(model.tourCompleted)
        #expect(model.presentation == nil)

        model.presentReplay()
        #expect(model.presentation == .replay)
        model.finishReplay()
        #expect(model.presentation == nil)
        #expect(log.count(path: savePath) == 0)
        #expect(log.requests.count == 1)
    }

    @Test("failed save stays open without false completion and succeeds on retry")
    func failedSaveRetries() async throws {
        let log = MacAccountRequestLog()
        let allowSave = MacAccountBox(false)
        let attempts = MacAccountBox(0)
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path == "/api/v1/me/preferences", method == "GET" {
                return .init(json: macOnboardingPreferencesJSON(false))
            }
            if path == "/api/v1/me/preferences/onboarding.tour_completed", method == "PUT" {
                attempts.set(attempts.get() + 1)
                guard allowSave.get() else {
                    return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
                }
                return .init(json: macAccountAppliedJSON(
                    key: "onboarding.tour_completed",
                    valueJSON: "true"
                ))
            }
            return .init(status: 404, json: macOnboardingNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let model = MacOnboardingModel()
        await model.loadIfNeeded(session: active, sessionStore: rig.store)

        await model.completeFirstRun(session: active, sessionStore: rig.store)
        #expect(!model.tourCompleted)
        #expect(model.saveFailed)
        #expect(model.presentation == .firstRun)
        #expect(!model.authExpired)
        #expect(attempts.get() == 1)

        allowSave.set(true)
        await model.completeFirstRun(session: active, sessionStore: rig.store)
        #expect(model.tourCompleted)
        #expect(!model.saveFailed)
        #expect(model.presentation == nil)
        #expect(attempts.get() == 2)
        let writes = log.requests(path: savePath, method: "PUT")
        #expect(writes.count == 2)
        for request in writes {
            #expect(macAccountJSONBody(request)?["value"] as? Bool == true)
        }
    }

    @Test("offline preference read skips first run, stays usable and allows local replay")
    func offlineLoadDoesNotBlockShell() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences" {
                throw URLError(.notConnectedToInternet)
            }
            return .init(status: 404, json: macOnboardingNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let model = MacOnboardingModel()

        await model.loadIfNeeded(session: active, sessionStore: rig.store)
        #expect(model.loadState == .unavailable)
        #expect(model.presentation == nil)
        #expect(!model.tourCompleted)
        #expect(!model.saveFailed)
        #expect(!model.authExpired)
        await model.loadIfNeeded(session: active, sessionStore: rig.store)
        #expect(log.count(path: preferencesPath) == 1)

        model.presentReplay()
        #expect(model.presentation == .replay)
        model.finishReplay()
        #expect(model.presentation == nil)
        #expect(log.count(path: savePath) == 0)
    }

    @Test("failed offline save can close locally without marking completion")
    func offlineSaveCanDismissLocally() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/preferences" {
                return .init(json: macOnboardingPreferencesJSON(false))
            }
            if path == "/api/v1/me/preferences/onboarding.tour_completed" {
                return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
            }
            return .init(status: 404, json: macOnboardingNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let model = MacOnboardingModel()
        await model.loadIfNeeded(session: active, sessionStore: rig.store)
        await model.completeFirstRun(session: active, sessionStore: rig.store)
        #expect(model.saveFailed)
        #expect(model.presentation == .firstRun)

        model.deferFirstRun()
        #expect(model.presentation == nil)
        #expect(!model.tourCompleted)
        #expect(log.count(path: savePath) == 1)

        let nextLaunch = MacOnboardingModel()
        await nextLaunch.loadIfNeeded(session: active, sessionStore: rig.store)
        #expect(nextLaunch.presentation == .firstRun)
        #expect(!nextLaunch.tourCompleted)
    }

    @Test("unauthorized load or save surfaces expiry without completion")
    func unauthorizedLoadAndSave() async throws {
        let loadLog = MacAccountRequestLog()
        let loadStub = MacAccountStubSession { request in
            loadLog.append(request)
            if request.url?.path == "/api/v1/me/preferences" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(status: 404, json: macOnboardingNotFoundJSON)
        }
        defer { await loadStub.invalidate() }
        let loadRig = try MacAccountRig(stub: loadStub)
        let loadActive = try #require(loadRig.active)
        let loadModel = MacOnboardingModel()
        await loadModel.loadIfNeeded(session: loadActive, sessionStore: loadRig.store)
        #expect(loadModel.authExpired)
        #expect(loadModel.loadState == .unavailable)
        #expect(loadModel.presentation == nil)
        #expect(loadLog.count(path: savePath) == 0)

        let saveLog = MacAccountRequestLog()
        let saveStub = MacAccountStubSession { request in
            saveLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/preferences" {
                return .init(json: macOnboardingPreferencesJSON(false))
            }
            if path == "/api/v1/me/preferences/onboarding.tour_completed" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(status: 404, json: macOnboardingNotFoundJSON)
        }
        defer { await saveStub.invalidate() }
        let saveRig = try MacAccountRig(stub: saveStub)
        let saveActive = try #require(saveRig.active)
        let saveModel = MacOnboardingModel()
        await saveModel.loadIfNeeded(session: saveActive, sessionStore: saveRig.store)
        await saveModel.completeFirstRun(session: saveActive, sessionStore: saveRig.store)
        #expect(saveModel.authExpired)
        #expect(!saveModel.tourCompleted)
        #expect(!saveModel.saveFailed)
        #expect(saveModel.presentation == .firstRun)
    }
}

@Suite("Mac native command availability")
@MainActor
struct MacCommandAvailabilityTests {
    @Test("library commands require signed in, no player and no active sheet")
    func availabilityMatrix() {
        let available = MacCommandAvailability(
            isSignedIn: true,
            isPlayerPresented: false,
            hasActiveSheet: false
        )
        #expect(available.allowsLibraryCommands)

        let blocked = [
            MacCommandAvailability(isSignedIn: false, isPlayerPresented: false, hasActiveSheet: false),
            MacCommandAvailability(isSignedIn: true, isPlayerPresented: true, hasActiveSheet: false),
            MacCommandAvailability(isSignedIn: true, isPlayerPresented: false, hasActiveSheet: true),
            MacCommandAvailability(isSignedIn: true, isPlayerPresented: true, hasActiveSheet: true),
        ]
        for state in blocked {
            #expect(!state.allowsLibraryCommands)
        }
    }

    @Test("library command actions gate destinations and reuse shell callbacks")
    @MainActor
    func commandActions() {
        var selected: MacLibraryDestination?
        var searchCount = 0
        var refreshCount = 0
        var tourCount = 0
        var sidebarToggleCount = 0
        let actions = MacLibraryCommandActions(
            availableDestinations: [.home, .libraries, .favorites],
            isSidebarVisible: true,
            selectDestination: { selected = $0 },
            openSearch: { searchCount += 1 },
            refresh: { refreshCount += 1 },
            openTour: { tourCount += 1 },
            toggleSidebar: { sidebarToggleCount += 1 }
        )
        #expect(actions.canNavigate(to: .home))
        #expect(actions.canNavigate(to: .libraries))
        #expect(actions.canNavigate(to: .favorites))
        #expect(!actions.canNavigate(to: .account))
        #expect(actions.isSidebarVisible)
        actions.selectDestination(.favorites)
        actions.openSearch()
        actions.refresh()
        actions.openTour()
        actions.toggleSidebar()
        #expect(selected == .favorites)
        #expect(searchCount == 1)
        #expect(refreshCount == 1)
        #expect(tourCount == 1)
        #expect(sidebarToggleCount == 1)
    }

    @Test("keyboard parity mirrors arrows in RTL and escape finishes the shared tour")
    func keyboardParity() {
        #expect(MacWelcomeTourArrow.symbol(isForward: true, isRightToLeft: false) == "chevron.right")
        #expect(MacWelcomeTourArrow.symbol(isForward: false, isRightToLeft: false) == "chevron.left")
        #expect(MacWelcomeTourArrow.symbol(isForward: true, isRightToLeft: true) == "chevron.left")
        #expect(MacWelcomeTourArrow.symbol(isForward: false, isRightToLeft: true) == "chevron.right")

        var progress = WelcomeTourProgress()
        #expect(progress.stepCount == 5)
        #expect(progress.command(for: .rightArrow, isRightToLeft: false) == .next)
        #expect(progress.command(for: .leftArrow, isRightToLeft: false) == .back)
        #expect(progress.command(for: .rightArrow, isRightToLeft: true) == .back)
        #expect(progress.command(for: .leftArrow, isRightToLeft: true) == .next)
        #expect(progress.command(for: .escape, isRightToLeft: false) == .finish)
        for _ in 0..<4 { progress.next() }
        #expect(progress.isLastStep)
        #expect(progress.command(for: .rightArrow, isRightToLeft: false) == .finish)
        #expect(progress.command(for: .leftArrow, isRightToLeft: true) == .finish)
    }
}

@MainActor
@Suite("Mac welcome tour rendering", .serialized)
struct MacWelcomeTourRenderingTests {
    private func configure<Content: View>(
        _ content: Content,
        locale: AppLocale,
        easyReading: Bool,
        typeSize: DynamicTypeSize,
        size: CGSize
    ) -> some View {
        content
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, typeSize)
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: easyReading))
            .marinerThemeContext(.marinerDark)
            .frame(width: size.width, height: size.height)
            .background(MarinerPalette.background)
    }

    private func render(
        isSaving: Bool = false,
        saveFailed: Bool = false,
        allowLocalDismiss: Bool = true,
        locale: AppLocale = .en,
        easyReading: Bool = false,
        typeSize: DynamicTypeSize = .large,
        size: CGSize
    ) throws -> CGImage {
        let layout = MarinerResponsiveLayout(
            size: size,
            density: .comfortable,
            usesLargeText: typeSize.isAccessibilitySize
        )
        let view = configure(
            MacWelcomeTourContent(
                layout: layout,
                isSaving: isSaving,
                saveFailed: saveFailed,
                onFinish: {},
                onDismissWithoutSaving: allowLocalDismiss ? {} : nil
            ),
            locale: locale,
            easyReading: easyReading,
            typeSize: typeSize,
            size: size
        )
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    private func renderSheet(
        mode: MacOnboardingPresentation = .firstRun,
        isSaving: Bool = false,
        saveFailed: Bool = false,
        locale: AppLocale = .en,
        easyReading: Bool = false,
        typeSize: DynamicTypeSize = .large,
        size: CGSize
    ) throws -> CGImage {
        let view = configure(
            MacWelcomeTourView(
                mode: mode,
                isSaving: isSaving,
                saveFailed: saveFailed,
                onFinish: {}
            ),
            locale: locale,
            easyReading: easyReading,
            typeSize: typeSize,
            size: size
        )
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    private func signature(_ image: CGImage) throws -> Data {
        let data = try #require(image.dataProvider?.data as Data?)
        return data
    }

    @Test("tour composes across standard, minimum, wide and accessible sizes")
    func resizingMatrix() throws {
        let sizes = [
            CGSize(width: 720, height: 560),
            CGSize(width: 560, height: 440),
            CGSize(width: 900, height: 440),
            CGSize(width: 720, height: 680),
        ]
        for size in sizes {
            let standard = try render(size: size)
            #expect(standard.width == Int(size.width), "\(size)")
            #expect(standard.height == Int(size.height), "\(size)")
            let accessible = try render(
                easyReading: true,
                typeSize: .accessibility3,
                size: size
            )
            #expect(accessible.width == Int(size.width), "\(size) accessible")
            #expect(accessible.height == Int(size.height), "\(size) accessible")
            #expect(try signature(accessible) != signature(standard), "\(size) accessible")
            let sheet = try renderSheet(size: size)
            #expect(sheet.width == Int(size.width), "\(size) sheet")
            #expect(sheet.height == Int(size.height), "\(size) sheet")
        }
    }

    @Test("tour mirrors Arabic RTL, enlarges text and renders every locale")
    func localeAndAccessibilityRendering() throws {
        let size = CGSize(width: 720, height: 560)
        let english = try render(locale: .en, size: size)
        let arabic = try render(locale: .ar, size: size)
        let easy = try render(locale: .en, easyReading: true, size: size)
        let accessible = try render(locale: .ar, typeSize: .accessibility2, size: size)

        #expect(arabic.width == english.width && arabic.height == english.height)
        #expect(try signature(arabic) != signature(english))
        #expect(try signature(easy) != signature(english))
        #expect(accessible.width == english.width && accessible.height == english.height)

        for locale in AppLocale.allCases {
            let rendered = try render(locale: locale, size: CGSize(width: 640, height: 520))
            #expect(rendered.width == 640 && rendered.height == 520, "\(locale.rawValue)")
        }
    }

    @Test("saving, retryable failure and local dismissal states render distinctly")
    func saveStatesRendering() throws {
        let size = CGSize(width: 720, height: 600)
        let ordinary = try render(size: size)
        let saving = try render(isSaving: true, size: size)
        let failed = try render(saveFailed: true, size: size)
        let failedWithoutClose = try render(
            saveFailed: true,
            allowLocalDismiss: false,
            size: size
        )
        let replay = try renderSheet(
            mode: .replay,
            saveFailed: true,
            size: size
        )

        #expect(saving.width == ordinary.width && saving.height == ordinary.height)
        #expect(failed.width == ordinary.width && failed.height == ordinary.height)
        #expect(replay.width == ordinary.width && replay.height == ordinary.height)
        #expect(try signature(saving) != signature(ordinary))
        #expect(try signature(failed) != signature(ordinary))
        #expect(try signature(failed) != signature(failedWithoutClose))

        for locale in AppLocale.allCases {
            let localized = try render(
                saveFailed: true,
                locale: locale,
                easyReading: true,
                size: size
            )
            #expect(localized.width == Int(size.width), "\(locale.rawValue)")
        }
    }
}
