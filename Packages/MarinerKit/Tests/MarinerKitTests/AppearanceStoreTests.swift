import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing
@testable import MarinerKit

/// Hold just the first response until all subsequent operations have
/// completed. Like a late network callback, it ignores task cancellation.
private actor Responses<Value: Sendable> {
    let started = AsyncStream<Void>.makeStream()
    private let first: Value
    private let next: Value
    private var held: CheckedContinuation<Void, Never>?
    private var requested = false

    init(_ first: Value, then next: Value) {
        self.first = first
        self.next = next
    }

    func fetch() async -> Value {
        guard !requested else { return next }
        requested = true
        await withCheckedContinuation { continuation in
            held = continuation
            started.continuation.finish()
        }
        return first
    }

    func release() {
        held?.resume()
        held = nil
    }
}

@MainActor
@Suite("Appearance rendering and session lifetime")
struct AppearanceStoreTests {
    private let old = ResolvedTheme(id: "paper", name: "Paper", tokens: ["background": "#123456"])
    private let new = ResolvedTheme(
        id: "paper", name: "Paper", tokens: ["background": "#abcdef"],
        layout: ThemeLayout(nav: "rail", navSet: "simple")
    )

    @Test("An observed render changes colours and strings in place, including a same-id theme")
    func renderObservation() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "https://server.test")))
        let versions = Responses(old, then: new)
        let theme = ThemeStore(fetchTheme: { _ in await versions.fetch() }, publish: { _ in })
        let language = LanguageStore(
            deviceLanguage: "fr", fetchLocale: { _ in LocaleBootPayload(profileLanguage: "ar") },
            publish: { _ in }
        )
        let initial = Task { await theme.load(client: client) }
        for await _ in versions.started.stream {}
        await versions.release()
        await initial.value

        let token = MarinerPalette.background
        let colorChange = Mutex(false)
        let textChange = Mutex(false)
        func renderColor() -> Color.Resolved {
            var environment = EnvironmentValues()
            environment.marinerTheme = theme.current
            return token.resolve(in: environment)
        }
        func renderTitle() -> String {
            var environment = EnvironmentValues()
            environment.locale = Locale(identifier: language.current.locale.rawValue)
            return environment.marinerStrings.tabs.home
        }
        let color = withObservationTracking { renderColor() } onChange: {
            colorChange.withLock { $0 = true }
        }
        let title = withObservationTracking { renderTitle() } onChange: {
            textChange.withLock { $0 = true }
        }
        #expect(title == AppStrings.french.tabs.home)
        #expect(theme.navigationSet(profileKind: "grandparent") == .simple)
        #expect(theme.navigationSet(profileKind: "kid") == .kid)
        #expect(theme.navigationSet(profileKind: "standard") == .full)
        await theme.load(client: client)
        await language.load(client: client)
        #expect(colorChange.withLock { $0 })
        #expect(textChange.withLock { $0 })
        #expect(renderColor() != color)
        #expect(renderTitle() == AppStrings.arabic.tabs.home)
        #expect(language.current.direction == .rtl)
        #expect(theme.navigationSet(profileKind: "standard") == .simple)
        #expect(theme.navigationSet(profileKind: "kid") == .kid)
    }

    @Test("Out-of-order boot and catalog responses cannot overwrite newer values")
    func delayedReads() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "https://server.test")))
        let versions = Responses(old, then: new)
        let row = ThemeSummary(id: "paper", name: "Paper", source: "upload", active: true)
        let catalog = Responses([ThemeSummary](), then: [row])
        let locales = Responses(LocaleBootPayload(profileLanguage: "ar"), then: LocaleBootPayload(profileLanguage: "de"))
        let theme = ThemeStore(
            fetchTheme: { _ in await versions.fetch() },
            fetchCatalog: { _ in await catalog.fetch() },
            publish: { _ in }
        )
        let language = LanguageStore(deviceLanguage: "fr", fetchLocale: { _ in await locales.fetch() }, publish: { _ in })
        let first = Task { await theme.load(client: client) }
        let listing = Task { await theme.loadCatalog(client: client) }
        let locale = Task { await language.load(client: client) }
        for await _ in versions.started.stream {}
        for await _ in catalog.started.stream {}
        for await _ in locales.started.stream {}
        #expect(theme.isLoading && theme.catalogLoading)
        await theme.load(client: client)
        await theme.loadCatalog(client: client)
        await language.load(client: client)
        await versions.release()
        await catalog.release()
        await locales.release()
        await first.value
        await listing.value
        await locale.value
        #expect(theme.resolvedTheme == new)
        #expect(theme.catalog == [row])
        #expect(!theme.isLoading && !theme.catalogLoading)
        #expect(language.current.locale == .de)
        theme.reset()
        language.resetToDevice()
        #expect(theme.catalog.isEmpty)
        #expect(theme.current == .marinerDark)
        #expect(language.current.locale == .fr)
        #expect(language.profileLanguage.isEmpty)
    }

    @Test("Picker selection follows the profile override, not the inherited theme")
    func pickerSelection() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "https://server.test")))
        let inherited = ResolvedTheme(id: "mariner-light", name: "Mariner Light", tokens: ["color-scheme": "light"])
        let paper = ThemeSummary(id: "paper", name: "Paper", source: "builtin", active: true)
        let light = ThemeSummary(id: "mariner-light", name: "Mariner Light", source: "builtin", active: false)
        let store = ThemeStore(fetchTheme: { _ in inherited }, publish: { _ in })
        await store.load(client: client)
        #expect(store.current.id == "mariner-light")
        #expect(store.selection(profileThemeID: nil, catalog: [paper, light]) == .serverDefault)
        #expect(store.selection(profileThemeID: "paper", catalog: [paper, light]) == .profileOverride(id: "paper"))
        #expect(store.selection(profileThemeID: "deleted", catalog: [paper, light]) == .serverDefault)
        #expect(store.selection(profileThemeID: nil, catalog: []) == .serverDefault)
    }

    @Test("A disabled theme engine hides catalog actions and resets with the session")
    func disabledEngine() async throws {
        let requests = RequestLog()
        let stub = StubSession { request in
            requests.append(request)
            return .init(json: #"{}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://server.test")),
            token: "a",
            session: stub.session
        )
        let replacement = client.authenticated(token: "b", deviceToken: nil)
        let disabled = ThemeBootPayload(
            theme: ResolvedTheme(
                id: "mariner-dark",
                name: "Mariner Dark",
                tokens: ["color-scheme": "dark"]
            ),
            engineEnabled: false
        )
        let store = ThemeStore(fetchBoot: { _ in disabled }, publish: { _ in })
        store.bind(to: client)
        await store.load(client: client)
        #expect(!store.isEngineEnabled)
        let catalog = [ThemeSummary(id: "paper", name: "Paper", source: "builtin", active: false)]
        await store.loadCatalog(client: client)
        await #expect(throws: ThemeSelectionError.engineDisabled) {
            _ = try await store.selectTheme(id: "paper", client: client)
        }
        #expect(requests.requests.isEmpty)
        #expect(store.catalog.isEmpty)
        #expect(store.selection(profileThemeID: "paper", catalog: catalog) == .profileOverride(id: "paper"))
        store.bind(to: replacement)
        #expect(store.isEngineEnabled)
        #expect(store.current == .marinerDark)
        #expect(store.resolvedTheme == nil)
    }

    @Test("Reset retires selection reloads and a bound store refuses callbacks from a previous login")
    func retiredSelections() async throws {
        let requests = RequestLog()
        let stub = StubSession { request in
            requests.append(request)
            if request.url?.path == "/api/v1/me/theme" {
                return .init(json: #"{"id":"p1","display_name":"Nour","kind":"standard","theme_id":"paper"}"#)
            }
            return .init(json: #"{"key":"interface.language","value":"de","source":"profile","applied":true}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try #require(URL(string: "https://server.test")), token: "same", session: stub.session)
        let replacement = client.authenticated(token: "same", deviceToken: nil)
        let versions = Responses(old, then: new)
        let locales = Responses(LocaleBootPayload(profileLanguage: "de"), then: LocaleBootPayload(profileLanguage: "es"))
        let theme = ThemeStore(fetchTheme: { _ in await versions.fetch() }, publish: { _ in })
        let language = LanguageStore(deviceLanguage: "fr", fetchLocale: { _ in await locales.fetch() }, publish: { _ in })
        theme.bind(to: client)
        language.bind(to: client)
        let selection = Task { try await theme.selectTheme(id: "paper", client: client) }
        let languageSelection = Task { try await language.setLanguage(.de, client: client) }
        for await _ in versions.started.stream {}
        for await _ in locales.started.stream {}
        theme.bind(to: replacement)
        language.bind(to: replacement)
        #expect(!theme.isLoading)
        await theme.load(client: replacement)
        await language.load(client: replacement)
        await versions.release()
        await locales.release()
        await #expect(throws: CancellationError.self) { try await selection.value }
        await #expect(throws: CancellationError.self) { try await languageSelection.value }
        #expect(theme.resolvedTheme == new)
        #expect(language.current.locale == .es)
        theme.bind(to: nil)
        language.bind(to: nil)
        await theme.load(client: client)
        await theme.loadCatalog(client: client)
        await language.load(client: client)
        await #expect(throws: CancellationError.self) { try await theme.selectTheme(id: nil, client: client) }
        await #expect(throws: CancellationError.self) { try await language.setLanguage(nil, client: client) }
        #expect(theme.current == .marinerDark)
        #expect(theme.catalogError == nil)
        #expect(language.current.locale == .fr)
        #expect(requests.requests.count == 2)
    }
}
