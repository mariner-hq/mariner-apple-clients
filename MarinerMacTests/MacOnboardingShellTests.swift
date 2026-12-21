import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private let macOnboardingShellPreferencesPath = "/api/v1/me/preferences"
private let macOnboardingShellSavePath = "/api/v1/me/preferences/onboarding.tour_completed"
private let macOnboardingShellNotFoundJSON = #"{"code":"not_found","message":"missing"}"#

private let macOnboardingShellHomeJSON = """
{
  "libraries": [
    {"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":2}
  ],
  "featured": [
    {"kind":"movie","item":{"id":"featured","library_id":"movies","title":"Beacon","year":2019,"favorited":true}}
  ],
  "continue_watching": [
    {"id":"voyage","library_id":"movies","title":"The Long Voyage","year":2021,"overview":"A quiet crossing.","position_seconds":1500,"duration_seconds":3600,"favorited":false}
  ],
  "up_next": [],
  "favorites": [],
  "recently_added": []
}
"""

private func macOnboardingShellPreferencesJSON(_ completed: Bool) -> String {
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

private func macOnboardingAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macOnboardingAXCollect(
    _ element: AXUIElement,
    depth: Int = 0,
    into strings: inout [String]
) {
    guard depth < 20 else { return }
    let attributes = [
        kAXIdentifierAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
        kAXHelpAttribute,
    ]
    for attribute in attributes {
        if let text = macOnboardingAXAttribute(element, attribute) as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                strings.append(trimmed)
            }
        }
    }
    if let children = macOnboardingAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macOnboardingAXCollect(child, depth: depth + 1, into: &strings)
        }
    }
}

private func macOnboardingAXPress(
    _ element: AXUIElement,
    label: String,
    depth: Int = 0
) -> Bool {
    guard depth < 20 else { return false }
    let labels = [
        macOnboardingAXAttribute(element, kAXTitleAttribute) as? String,
        macOnboardingAXAttribute(element, kAXDescriptionAttribute) as? String,
        macOnboardingAXAttribute(element, kAXValueAttribute) as? String,
    ].compactMap { $0 }
    var actions: CFArray?
    let hasPress = AXUIElementCopyActionNames(element, &actions) == .success
        && ((actions as? [String]) ?? []).contains(kAXPressAction as String)
    let enabled = (macOnboardingAXAttribute(element, kAXEnabledAttribute) as? Bool) ?? true
    if hasPress, enabled, labels.contains(label),
       AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
        return true
    }
    if let children = macOnboardingAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children where macOnboardingAXPress(child, label: label, depth: depth + 1) {
            return true
        }
    }
    return false
}

private enum MacOnboardingShellTimeout: Error {
    case unmet(String)
}

@MainActor
private final class MacOnboardingShellHost {
    private let window: NSWindow
    private let hosting: NSView

    init<Content: View>(root: Content, size: CGSize) {
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        self.hosting = hosting
        self.window = window
        window.orderFrontRegardless()
        layout()
    }

    func layout() {
        hosting.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func snapshot() -> [String] {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macOnboardingAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
        else { return [] }
        var strings: [String] = []
        for windowElement in windows {
            macOnboardingAXCollect(windowElement, into: &strings)
        }
        return strings
    }

    func press(label: String, inRootContaining marker: String) -> Bool {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macOnboardingAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
        else { return false }
        for windowElement in windows {
            var strings: [String] = []
            macOnboardingAXCollect(windowElement, into: &strings)
            guard strings.contains(where: { $0.contains(marker) }) else { continue }
            if macOnboardingAXPress(windowElement, label: label) {
                return true
            }
        }
        return false
    }

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

@MainActor
private func macOnboardingShellWait(
    _ description: String,
    timeout: Duration = .seconds(4),
    _ condition: @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if condition() { return }
    throw MacOnboardingShellTimeout.unmet(description)
}

@MainActor
private func macOnboardingShellSession(
    stub: MacAccountStubSession
) throws -> (SessionStore, SessionStore.Session) {
    let baseURL = try #require(URL(string: macAccountBaseURLString))
    let persistence = InMemorySessionPersistence(
        initial: PersistedSession(
            serverURL: baseURL,
            token: "token-1",
            deviceToken: "dev-1",
            user: macAccountUser()
        )
    )
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session,
        userAgent: "MarinerMacOnboardingTests/1.0"
    )
    let active = try #require(store.currentSession)
    return (store, active)
}

private struct MacOnboardingShellRoot: View {
    let sessionStore: SessionStore
    let session: SessionStore.Session
    let theme: ThemeStore
    let language: LanguageStore

    var body: some View {
        MacLibraryShell(session: session)
            .environment(sessionStore)
            .environment(theme)
            .environment(language)
            .tint(MarinerPalette.accent)
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.layoutDirection, .leftToRight)
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: false))
            .marinerThemeContext(.marinerDark)
            .preferredColorScheme(.dark)
            .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
    }
}

@MainActor
private func macOnboardingShellHost(
    sessionStore: SessionStore,
    session: SessionStore.Session
) -> MacOnboardingShellHost {
    MacOnboardingShellHost(
        root: MacOnboardingShellRoot(
            sessionStore: sessionStore,
            session: session,
            theme: ThemeStore(),
            language: LanguageStore(deviceLanguage: "en")
        ),
        size: CGSize(width: MacWindowMetrics.defaultWidth, height: MacWindowMetrics.defaultHeight)
    )
}

@Suite("Mac onboarding shell integration", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacOnboardingShellTests {
    private let strings = AppStrings.forLocale(.en)

    private func advanceTourToDone(
        host: MacOnboardingShellHost,
        strings: AppStrings
    ) async throws {
        for step in 2...5 {
            #expect(host.press(label: strings.tour.next, inRootContaining: strings.tour.title))
            try await macOnboardingShellWait("tour step \(step)") {
                host.snapshot().contains { $0.contains(strings.tourStepOf(step, 5)) }
            }
        }
        try await macOnboardingShellWait("tour done control") {
            host.snapshot().contains { $0.contains(strings.tour.done) }
        }
    }

    @Test("first-run sheet appears once and Done writes after explicit action")
    func firstRunSheetAndDone() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path == "/api/v1/home", method == "GET" {
                return .init(json: macOnboardingShellHomeJSON)
            }
            if path == macOnboardingShellPreferencesPath, method == "GET" {
                return .init(json: macOnboardingShellPreferencesJSON(false))
            }
            if path == macOnboardingShellSavePath, method == "PUT" {
                return .init(json: macAccountAppliedJSON(
                    key: "onboarding.tour_completed",
                    valueJSON: "true"
                ))
            }
            return .init(status: 404, json: macOnboardingShellNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macOnboardingShellSession(stub: stub)
        let host = macOnboardingShellHost(sessionStore: sessionStore, session: session)
        defer { host.tearDown() }
        host.layout()

        try await macOnboardingShellWait("first-run tour sheet visible") {
            let snapshot = host.snapshot()
            return snapshot.contains { $0.contains(self.strings.tour.title) }
                && snapshot.contains { $0.contains(self.strings.tour.step1Title) }
                && log.count(path: macOnboardingShellPreferencesPath, method: "GET") == 1
        }
        #expect(log.count(path: macOnboardingShellSavePath, method: "PUT") == 0)
        try await advanceTourToDone(host: host, strings: strings)
        #expect(log.count(path: macOnboardingShellSavePath, method: "PUT") == 0)

        #expect(host.press(label: strings.tour.done, inRootContaining: strings.tour.title))
        try await macOnboardingShellWait("first-run completion saved and sheet dismissed") {
            !host.snapshot().contains { $0.contains(self.strings.tour.title) }
                && log.count(path: macOnboardingShellSavePath, method: "PUT") == 1
        }
        let writes = log.requests(path: macOnboardingShellSavePath, method: "PUT")
        #expect(writes.count == 1)
        let write = try #require(writes.first)
        #expect(macAccountJSONBody(write)?["value"] as? Bool == true)
        #expect(log.count(path: macOnboardingShellPreferencesPath, method: "GET") == 1)
    }

    @Test("failed first-run save keeps the sheet open and retries before completing")
    func failedSaveRetry() async throws {
        let log = MacAccountRequestLog()
        let allowSave = MacAccountBox(false)
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path == "/api/v1/home", method == "GET" {
                return .init(json: macOnboardingShellHomeJSON)
            }
            if path == macOnboardingShellPreferencesPath, method == "GET" {
                return .init(json: macOnboardingShellPreferencesJSON(false))
            }
            if path == macOnboardingShellSavePath, method == "PUT" {
                guard allowSave.get() else {
                    return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
                }
                return .init(json: macAccountAppliedJSON(
                    key: "onboarding.tour_completed",
                    valueJSON: "true"
                ))
            }
            return .init(status: 404, json: macOnboardingShellNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macOnboardingShellSession(stub: stub)
        let host = macOnboardingShellHost(sessionStore: sessionStore, session: session)
        defer { host.tearDown() }
        host.layout()

        try await macOnboardingShellWait("first-run tour sheet visible") {
            host.snapshot().contains { $0.contains(self.strings.tour.step1Title) }
        }
        try await advanceTourToDone(host: host, strings: strings)
        #expect(host.press(label: strings.tour.done, inRootContaining: strings.tour.title))
        try await macOnboardingShellWait("failed save stays open with retry") {
            let snapshot = host.snapshot()
            return snapshot.contains { $0.contains(self.strings.tour.saveError) }
                && snapshot.contains { $0.contains(self.strings.tour.title) }
                && log.count(path: macOnboardingShellSavePath, method: "PUT") == 1
        }
        #expect(host.snapshot().contains { $0.contains(self.strings.common.tryAgain) })

        allowSave.set(true)
        #expect(host.press(label: strings.common.tryAgain, inRootContaining: strings.tour.title))
        try await macOnboardingShellWait("retry completes and dismisses") {
            !host.snapshot().contains { $0.contains(self.strings.tour.title) }
                && log.count(path: macOnboardingShellSavePath, method: "PUT") == 2
        }
        #expect(log.count(path: macOnboardingShellPreferencesPath, method: "GET") == 1)
    }

    @Test("failed save can close locally without recording completion")
    func failedSaveLocalClose() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path == "/api/v1/home", method == "GET" {
                return .init(json: macOnboardingShellHomeJSON)
            }
            if path == macOnboardingShellPreferencesPath, method == "GET" {
                return .init(json: macOnboardingShellPreferencesJSON(false))
            }
            if path == macOnboardingShellSavePath, method == "PUT" {
                return .init(status: 500, json: #"{"code":"internal","message":"offline"}"#)
            }
            return .init(status: 404, json: macOnboardingShellNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macOnboardingShellSession(stub: stub)
        let host = macOnboardingShellHost(sessionStore: sessionStore, session: session)
        defer { host.tearDown() }
        host.layout()

        try await macOnboardingShellWait("first-run tour sheet visible") {
            host.snapshot().contains { $0.contains(self.strings.tour.step1Title) }
        }
        try await advanceTourToDone(host: host, strings: strings)
        #expect(host.press(label: strings.tour.done, inRootContaining: strings.tour.title))
        try await macOnboardingShellWait("failed save offers local close") {
            let snapshot = host.snapshot()
            return snapshot.contains { $0.contains(self.strings.tour.saveError) }
                && snapshot.contains { $0.contains(self.strings.common.close) }
        }
        #expect(host.press(label: strings.common.close, inRootContaining: strings.tour.title))
        try await macOnboardingShellWait("local close dismisses without completion write") {
            !host.snapshot().contains { $0.contains(self.strings.tour.title) }
        }
        #expect(log.count(path: macOnboardingShellSavePath, method: "PUT") == 1)
    }

    @Test("offline preference failure leaves Home usable without a blocking tour")
    func offlinePreferencesDoNotBlockHome() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path == "/api/v1/home", method == "GET" {
                return .init(json: macOnboardingShellHomeJSON)
            }
            if path == macOnboardingShellPreferencesPath, method == "GET" {
                throw URLError(.notConnectedToInternet)
            }
            return .init(status: 404, json: macOnboardingShellNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macOnboardingShellSession(stub: stub)
        let host = macOnboardingShellHost(sessionStore: sessionStore, session: session)
        defer { host.tearDown() }
        host.layout()

        try await macOnboardingShellWait("Home remains rendered while preferences fail") {
            let snapshot = host.snapshot()
            return snapshot.contains { $0.contains("The Long Voyage") }
                && log.count(path: macOnboardingShellPreferencesPath, method: "GET") == 1
        }
        let snapshot = host.snapshot()
        #expect(!snapshot.contains { $0.contains(self.strings.tour.step1Title) })
        #expect(!snapshot.contains { $0.contains(self.strings.tour.saveError) })
        #expect(log.count(path: macOnboardingShellSavePath, method: "PUT") == 0)
    }
}
