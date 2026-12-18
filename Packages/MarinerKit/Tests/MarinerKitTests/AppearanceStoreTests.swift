import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing
@testable import MarinerKit

/// A boot fetch that suspends until released and propagates task cancellation.
private actor CancellableGate<Value: Sendable> {
    let started = AsyncStream<Void>.makeStream()
    private var continuation: CheckedContinuation<Value, Error>?
    private var cancelled = false

    func fetch() async throws -> Value {
        if cancelled { throw CancellationError() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    self.continuation = continuation
                    started.continuation.yield(())
                }
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    func cancel() {
        cancelled = true
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }
}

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
        for await _ in locales.started.stream {}
        #expect(theme.isLoading && !theme.catalogLoading)
        await versions.release()
        await first.value
        for await _ in catalog.started.stream {}
        #expect(theme.catalogLoading)
        await theme.load(client: client)
        await theme.loadCatalog(client: client)
        await language.load(client: client)
        await catalog.release()
        await locales.release()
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
        let store = ThemeStore(
            fetchTheme: { _ in inherited },
            fetchCatalog: { _ in [paper, light] },
            publish: { _ in }
        )
        await store.load(client: client)
        #expect(store.current.id == "mariner-light")
        #expect(store.selection(profileThemeID: "paper") == .serverDefault)
        await store.loadCatalog(client: client)
        #expect(store.catalog == [paper, light])
        #expect(store.selection(profileThemeID: nil) == .serverDefault)
        #expect(store.selection(profileThemeID: "paper") == .profileOverride(id: "paper"))
        #expect(store.selection(profileThemeID: "deleted") == .serverDefault)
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
        let bootCount = Mutex(0)
        let catalogCount = Mutex(0)
        let directCatalogStore = ThemeStore(
            fetchBoot: { _ in
                bootCount.withLock { $0 += 1 }
                return disabled
            },
            fetchCatalog: { _ in
                catalogCount.withLock { $0 += 1 }
                return [ThemeSummary(id: "paper", name: "Paper", source: "builtin", active: false)]
            },
            publish: { _ in }
        )
        directCatalogStore.bind(to: client)
        await directCatalogStore.loadCatalog(client: client)
        #expect(bootCount.withLock { $0 } == 1)
        #expect(catalogCount.withLock { $0 } == 0)
        #expect(!directCatalogStore.isEngineEnabled)
        #expect(directCatalogStore.isBootSettled)
        #expect(directCatalogStore.catalog.isEmpty)
        await #expect(throws: ThemeSelectionError.engineDisabled) {
            _ = try await directCatalogStore.selectTheme(id: "paper", client: client)
        }
        #expect(requests.requests.isEmpty)

        let selectionBootCount = Mutex(0)
        let directSelectionStore = ThemeStore(
            fetchBoot: { _ in
                selectionBootCount.withLock { $0 += 1 }
                return disabled
            },
            publish: { _ in }
        )
        directSelectionStore.bind(to: client)
        await #expect(throws: ThemeSelectionError.engineDisabled) {
            _ = try await directSelectionStore.selectTheme(id: "paper", client: client)
        }
        #expect(selectionBootCount.withLock { $0 } == 1)
        #expect(directSelectionStore.isBootSettled)
        #expect(!directSelectionStore.isEngineEnabled)
        #expect(requests.requests.isEmpty)

        directCatalogStore.bind(to: replacement)
        #expect(directCatalogStore.isEngineEnabled)
        #expect(directCatalogStore.current == .marinerDark)
        #expect(directCatalogStore.resolvedTheme == nil)
        #expect(!directCatalogStore.isBootSettled)
    }

    @Test("Fresh direct catalog and selection calls start the missing boot")
    func freshDirectPublicCalls() async throws {
        let requests = RequestLog()
        let stub = StubSession { request in
            requests.append(request)
            if request.url?.path == "/api/v1/me/theme" {
                return .init(json: #"{"id":"p1","display_name":"Nour","kind":"standard","theme_id":"paper"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://server.test")),
            token: "t",
            session: stub.session
        )
        let row = ThemeSummary(id: "paper", name: "Paper", source: "upload", active: true)
        let catalogBoots = Mutex(0)
        let catalogStore = ThemeStore(
            fetchTheme: { _ in
                catalogBoots.withLock { $0 += 1 }
                return old
            },
            fetchCatalog: { _ in [row] },
            publish: { _ in }
        )
        catalogStore.bind(to: client)
        await catalogStore.loadCatalog(client: client)
        #expect(catalogBoots.withLock { $0 } == 1)
        #expect(catalogStore.isBootSettled)
        #expect(catalogStore.resolvedTheme == old)
        #expect(catalogStore.catalog == [row])

        let selectionBoots = Mutex(0)
        let selectionStore = ThemeStore(
            fetchTheme: { _ in
                selectionBoots.withLock { $0 += 1 }
                return old
            },
            publish: { _ in }
        )
        selectionStore.bind(to: client)
        let profile = try await selectionStore.selectTheme(id: "paper", client: client)
        #expect(profile.themeId == "paper")
        #expect(selectionBoots.withLock { $0 } == 2)
        #expect(selectionStore.isBootSettled)
        #expect(selectionStore.resolvedTheme == old)
        #expect(requests.requests.count == 1)
        #expect(requests.requests.first?.url?.path == "/api/v1/me/theme")
    }

    @Test("Concurrent fresh callers coalesce their first boot")
    func concurrentFreshCallersCoalesceBoot() async throws {
        let requests = RequestLog()
        let stub = StubSession { request in
            requests.append(request)
            if request.url?.path == "/api/v1/me/theme" {
                return .init(json: #"{"id":"p1","display_name":"Nour","kind":"standard","theme_id":"paper"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://server.test")),
            token: "t",
            session: stub.session
        )
        let versions = Responses(old, then: new)
        let bootCalls = Mutex(0)
        let row = ThemeSummary(id: "paper", name: "Paper", source: "upload", active: true)
        let registered = AsyncStream<Void>.makeStream()
        let theme = ThemeStore(
            fetchTheme: { _ in
                bootCalls.withLock { $0 += 1 }
                return await versions.fetch()
            },
            fetchCatalog: { _ in [row] },
            publish: { _ in }
        )
        theme.onBootWaiterRegistered = { registered.continuation.yield(()) }
        theme.bind(to: client)
        let catalogTask = Task { await theme.loadCatalog(client: client) }
        for await _ in versions.started.stream {}
        let selectionTask = Task { try await theme.selectTheme(id: "paper", client: client) }
        #expect(await waitForSignals(1, on: registered.stream) == 1)
        #expect(bootCalls.withLock { $0 } == 1)
        #expect(requests.requests.isEmpty)
        await versions.release()
        await catalogTask.value
        let profile = try await selectionTask.value
        #expect(profile.themeId == "paper")
        #expect(bootCalls.withLock { $0 } == 2)
        #expect(theme.isBootSettled)
        #expect(theme.catalog == [row])
        #expect(theme.resolvedTheme == new)
        #expect(requests.requests.count == 1)
    }

    @Test("A cancelled boot stays unsettled until a retry resolves the flag")
    func cancelledBootThenRetry() async throws {
        let requests = RequestLog()
        let stub = StubSession { request in
            requests.append(request)
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://server.test")),
            token: "t",
            session: stub.session
        )
        let gate = CancellableGate<ResolvedTheme>()
        let bootCalls = Mutex(0)
        let catalogCount = Mutex(0)
        let row = ThemeSummary(id: "paper", name: "Paper", source: "upload", active: true)
        let registered = AsyncStream<Void>.makeStream()
        let theme = ThemeStore(
            fetchTheme: { _ in
                let call = bootCalls.withLock { value in
                    defer { value += 1 }
                    return value
                }
                if call == 0 {
                    return try await gate.fetch()
                }
                return old
            },
            fetchCatalog: { _ in
                catalogCount.withLock { $0 += 1 }
                return [row]
            },
            publish: { _ in }
        )
        theme.onBootWaiterRegistered = { registered.continuation.yield(()) }
        theme.bind(to: client)
        let boot = Task { await theme.load(client: client) }
        for await _ in gate.started.stream { break }
        let waitingCatalog = Task { await theme.loadCatalog(client: client) }
        let waitingSelection = Task { try await theme.selectTheme(id: "paper", client: client) }
        #expect(await waitForSignals(2, on: registered.stream) == 2)
        boot.cancel()
        await boot.value
        await waitingCatalog.value
        await #expect(throws: CancellationError.self) { try await waitingSelection.value }
        #expect(!theme.isBootSettled)
        #expect(!theme.isLoading)
        #expect(bootCalls.withLock { $0 } == 1)
        #expect(catalogCount.withLock { $0 } == 0)
        #expect(requests.requests.isEmpty)

        await theme.loadCatalog(client: client)
        #expect(theme.isBootSettled)
        #expect(theme.resolvedTheme == old)
        #expect(theme.catalog == [row])
        #expect(bootCalls.withLock { $0 } == 2)
        #expect(catalogCount.withLock { $0 } == 1)
        #expect(requests.requests.isEmpty)
    }

    @Test("Catalog and selection wait for suspended boot and honor cancellation")
    func suspendedBootWaiters() async throws {
        let requests = RequestLog()
        let stub = StubSession { request in
            requests.append(request)
            if request.url?.path == "/api/v1/me/theme" {
                return .init(json: #"{"id":"p1","display_name":"Nour","kind":"standard","theme_id":"paper"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://server.test")),
            token: "t",
            session: stub.session
        )
        let versions = Responses(old, then: new)
        let catalogCount = Mutex(0)
        let row = ThemeSummary(id: "paper", name: "Paper", source: "upload", active: true)
        let registered = AsyncStream<Void>.makeStream()
        let theme = ThemeStore(
            fetchTheme: { _ in await versions.fetch() },
            fetchCatalog: { _ in
                catalogCount.withLock { $0 += 1 }
                return [row]
            },
            publish: { _ in }
        )
        theme.onBootWaiterRegistered = { registered.continuation.yield(()) }
        theme.bind(to: client)
        let boot = Task { await theme.load(client: client) }
        for await _ in versions.started.stream {}
        #expect(theme.isLoading)
        #expect(!theme.isBootSettled)

        let cancelledCatalog = Task { await theme.loadCatalog(client: client) }
        let cancelledSelection = Task { try await theme.selectTheme(id: "paper", client: client) }
        #expect(await waitForSignals(2, on: registered.stream) == 2)
        #expect(catalogCount.withLock { $0 } == 0)
        #expect(requests.requests.isEmpty)
        cancelledCatalog.cancel()
        await cancelledCatalog.value
        cancelledSelection.cancel()
        await #expect(throws: CancellationError.self) { try await cancelledSelection.value }
        #expect(catalogCount.withLock { $0 } == 0)
        #expect(requests.requests.isEmpty)

        let nextRegistered = AsyncStream<Void>.makeStream()
        theme.onBootWaiterRegistered = { nextRegistered.continuation.yield(()) }
        let catalogTask = Task { await theme.loadCatalog(client: client) }
        let selectionTask = Task { try await theme.selectTheme(id: "paper", client: client) }
        #expect(await waitForSignals(2, on: nextRegistered.stream) == 2)
        #expect(catalogCount.withLock { $0 } == 0)
        #expect(requests.requests.isEmpty)

        await versions.release()
        await boot.value
        let profile = try await selectionTask.value
        await catalogTask.value
        #expect(profile.themeId == "paper")
        #expect(theme.resolvedTheme == new)
        #expect(theme.catalog == [row])
        #expect(theme.isBootSettled)
        #expect(!theme.isLoading && !theme.catalogLoading)
        #expect(catalogCount.withLock { $0 } == 1)
        #expect(requests.requests.count == 1)
        #expect(requests.requests.first?.url?.path == "/api/v1/me/theme")
    }

    @Test("An old first-access catalog request cannot reclaim a standalone store after boot")
    func staleStandaloneCatalog() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "https://server.test")))
        let replacement = client.authenticated(token: "b", deviceToken: nil)
        let versions = Responses(old, then: new)
        let theme = ThemeStore(
            fetchTheme: { _ in await versions.fetch() },
            fetchCatalog: { _ in
                Issue.record("Old catalog must not run after the session changes")
                return []
            },
            publish: { _ in }
        )
        let first = Task { await theme.loadCatalog(client: client) }
        for await _ in versions.started.stream {}
        await theme.load(client: replacement)
        await versions.release()
        await first.value
        #expect(theme.resolvedTheme == new)
        #expect(theme.isBootSettled)
    }

    @Test("Rebinding during suspended boot cancels waiters and starts a clean session")
    func rebindDuringSuspendedBoot() async throws {
        let requests = RequestLog()
        let stub = StubSession { request in
            requests.append(request)
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://server.test")),
            token: "a",
            session: stub.session
        )
        let replacement = client.authenticated(token: "b", deviceToken: nil)
        let originalNamespace = client.cacheNamespace
        let versions = Responses(old, then: new)
        let catalogCount = Mutex(0)
        let row = ThemeSummary(id: "paper", name: "Paper", source: "builtin", active: true)
        let registered = AsyncStream<Void>.makeStream()
        let theme = ThemeStore(
            fetchTheme: { target in
                if target.cacheNamespace == originalNamespace {
                    return await versions.fetch()
                }
                return new
            },
            fetchCatalog: { _ in
                catalogCount.withLock { $0 += 1 }
                return [row]
            },
            publish: { _ in }
        )
        theme.onBootWaiterRegistered = { registered.continuation.yield(()) }
        theme.bind(to: client)
        let firstBoot = Task { await theme.load(client: client) }
        for await _ in versions.started.stream {}
        let catalog = Task { await theme.loadCatalog(client: client) }
        let selection = Task { try await theme.selectTheme(id: "paper", client: client) }
        #expect(await waitForSignals(2, on: registered.stream) == 2)
        theme.bind(to: replacement)
        #expect(!theme.isBootSettled)
        #expect(theme.isEngineEnabled)
        #expect(theme.current == .marinerDark)
        await catalog.value
        await #expect(throws: CancellationError.self) { try await selection.value }
        #expect(catalogCount.withLock { $0 } == 0)
        #expect(requests.requests.isEmpty)
        await theme.load(client: replacement)
        #expect(theme.isBootSettled)
        #expect(theme.resolvedTheme == new)
        await versions.release()
        await firstBoot.value
        #expect(theme.resolvedTheme == new)
    }

    @Test("A failed boot settles open for catalog and selection compatibility")
    func bootUnavailableCompatibility() async throws {
        let requests = RequestLog()
        let stub = StubSession { request in
            requests.append(request)
            if request.url?.path == "/api/v1/me/theme" {
                return .init(json: #"{"id":"p1","display_name":"Nour","kind":"standard","theme_id":"paper"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://server.test")),
            token: "t",
            session: stub.session
        )
        let row = ThemeSummary(id: "paper", name: "Paper", source: "builtin", active: true)
        let theme = ThemeStore(
            fetchBoot: { _ in throw MarinerError.decoding("unavailable") },
            fetchCatalog: { _ in [row] },
            publish: { _ in }
        )
        theme.bind(to: client)
        await theme.load(client: client)
        #expect(theme.isBootSettled)
        #expect(theme.isEngineEnabled)
        #expect(theme.errorMessage != nil)
        #expect(theme.current == .marinerDark)
        await theme.loadCatalog(client: client)
        #expect(theme.catalog == [row])
        let profile = try await theme.selectTheme(id: "paper", client: client)
        #expect(profile.themeId == "paper")
        #expect(requests.requests.count == 1)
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
        let calls = Mutex(0)
        let locales = Responses(LocaleBootPayload(profileLanguage: "de"), then: LocaleBootPayload(profileLanguage: "es"))
        let theme = ThemeStore(
            fetchTheme: { _ in
                let call = calls.withLock { value in
                    defer { value += 1 }
                    return value
                }
                if call == 0 { return old }
                return await versions.fetch()
            },
            publish: { _ in }
        )
        let language = LanguageStore(deviceLanguage: "fr", fetchLocale: { _ in await locales.fetch() }, publish: { _ in })
        theme.bind(to: client)
        language.bind(to: client)
        await theme.load(client: client)
        #expect(theme.isBootSettled)
        let selection = Task { try await theme.selectTheme(id: "paper", client: client) }
        let languageSelection = Task { try await language.setLanguage(.de, client: client) }
        for await _ in versions.started.stream {}
        for await _ in locales.started.stream {}
        theme.bind(to: replacement)
        language.bind(to: replacement)
        #expect(!theme.isLoading)
        #expect(!theme.isBootSettled)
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

    private func waitForSignals(_ count: Int, on stream: AsyncStream<Void>) async -> Int {
        var seen = 0
        for await _ in stream {
            seen += 1
            if seen == count { break }
        }
        return seen
    }
}
