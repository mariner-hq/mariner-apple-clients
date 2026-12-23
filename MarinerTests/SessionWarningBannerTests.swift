import Foundation
@testable import MarinerKit
import SwiftUI
import Synchronization
import Testing
#if os(macOS)
@testable import MarinerMac
#else
@testable import Mariner
#endif

private final class BannerPersistence: SessionPersistence {
    let fails = Mutex(true)
    private let saved = Mutex<PersistedSession?>(nil)

    func load() -> PersistedSession? { saved.withLock { $0 } }
    func clear() { saved.withLock { $0 = nil } }
    func save(_ session: PersistedSession) throws {
        if fails.withLock({ $0 }) { throw CocoaError(.fileWriteUnknown) }
        saved.withLock { $0 = session }
    }
}

/// Only installed on the fixture's ephemeral session. No request leaves it.
private final class BannerLoginStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let json = """
        {"token":"fixture","user":{"id":"\(UUID())","username":"viewer","display_name":"Viewer",
        "is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"kid"}}}
        """
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
@Suite("Signed-in session warning")
struct SessionWarningBannerTests {
    @Test("Repeated failures give new feedback; retired actions cannot affect another login or warning")
    func retryAndDismiss() async throws {
        let persistence = BannerPersistence()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BannerLoginStub.self]
        let session = URLSession(configuration: configuration)
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let store = SessionStore(
            persistence: persistence, session: session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        func login() async throws {
            try await store.signIn(serverAddress: "https://viewer.invalid", username: "viewer", password: "fixture")
        }

        try await login()
        let initial = try #require(store.persistenceWarning)
        #expect(initial.kind == .unsavedSession)
        var feedback = SessionWarningFeedback()
        let first = feedback.retry(initial, in: store, strings: .english)
        let second = feedback.retry(initial, in: store, strings: .english)
        #expect(first != nil)
        #expect(second != nil)
        #expect(first != second)
        #expect(store.persistenceWarning == initial)
        try render(initial, store: store)

        try await login()
        let replacement = try #require(store.persistenceWarning)
        #expect(initial.sessionID != replacement.sessionID)
        store.dismissPersistenceWarning(initial)
        #expect(feedback.retry(initial, in: store, strings: .english) == nil)
        #expect(store.persistenceWarning == replacement)
        persistence.fails.withLock { $0 = false }
        #expect(feedback.retry(replacement, in: store, strings: .english) == nil)
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load()?.user == store.currentSession?.user)

        persistence.fails.withLock { $0 = true }
        let profile = UserProfile(id: "p1", displayName: "Updated", kind: "kid")
        store.updateProfile(profile)
        let stale = try #require(store.persistenceWarning)
        #expect(stale.kind == .staleProfile)
        try render(stale, store: store)
        store.dismissPersistenceWarning(stale)
        #expect(store.persistenceWarning == nil)
        #expect(store.currentSession?.user.profile == profile)
        store.updateProfile(profile)
        let newer = try #require(store.persistenceWarning)
        #expect(feedback.retry(stale, in: store, strings: .english) == nil)
        store.dismissPersistenceWarning(stale)
        #expect(store.persistenceWarning == newer)
        store.handleUnauthorized()
        #expect(feedback.retry(newer, in: store, strings: .english) == nil)
        #expect(store.persistenceWarning == nil)
        #expect(store.notice != nil)
    }

    private func render(_ warning: SessionStore.PersistenceWarning, store: SessionStore) throws {
        #if os(macOS)
        let widths: [CGFloat] = [760, 1280]
        #else
        let widths: [CGFloat] = [320, 375, 507]
        #endif
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let expected = warning.kind == .unsavedSession ? strings.errors.unsavedSession : strings.errors.staleProfile
            #expect(SessionWarningBanner.message(for: warning.kind, strings: strings) == expected)
            for width in widths {
                let banner = SessionWarningBanner(warning: warning)
                    .environment(store)
                    .environment(\.locale, Locale(identifier: locale.rawValue))
                    .environment(\.layoutDirection, locale == .ar ? .rightToLeft : .leftToRight)
                    #if os(macOS)
                    .modifier(MacEasyReadingModifier(enabled: true))
                    #else
                    .modifier(EasyReadingModifier(enabled: true))
                    #endif
                    .dynamicTypeSize(width == widths.first ? .accessibility5 : .large)
                    .frame(width: width)
                let renderer = ImageRenderer(content: banner)
                let image = try #require(renderer.cgImage)
                #expect(image.width == Int(width))
                #expect(image.height >= 44)
                #expect(image.height < 210)
            }
        }
    }
}
