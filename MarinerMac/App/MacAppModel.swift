import Foundation
import MarinerKit
import Observation

/// Owns the shared session, theme and language stores for the macOS app.
/// Session and appearance bindings mirror the iOS lifecycle: Keychain-backed
/// restore, store rebinding on every login change and no other state owner.
@MainActor
@Observable
final class MacAppModel {
    let session: SessionStore
    let theme: ThemeStore
    let language: LanguageStore

    convenience init() {
        #if DEBUG
        if MacHostedTestIsolation.isActive {
            self.init(session: MacHostedTestIsolation.makeIsolatedSessionStore().store)
            return
        }
        #endif
        self.init(session: SessionStore(userAgent: MacAppModel.defaultUserAgent()))
    }

    init(
        session: SessionStore,
        theme: ThemeStore = ThemeStore(),
        language: LanguageStore = LanguageStore()
    ) {
        self.session = session
        self.theme = theme
        self.language = language
        theme.bind(to: session.currentSession?.client)
        language.bind(to: session.currentSession?.client)
        MacArtworkLoader.shared.setSession(session.currentSession?.client.cacheNamespace)
        session.onSessionChange = { [weak self] _, next in
            MacArtworkLoader.shared.setSession(next?.client.cacheNamespace)
            self?.theme.bind(to: next?.client)
            self?.language.bind(to: next?.client)
        }
    }

    /// Marketing version injected into `Mariner-macOS/...` request headers.
    nonisolated static func defaultUserAgent(bundle: Bundle = .main) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return MarinerClient.userAgent(version: version)
    }
}

#if DEBUG
/// Debug-only boundary for the `xcodebuild test` host process.
///
/// Hosted `MarinerMacTests` run inside the real `MarinerMac.app`. Test-host
/// startup must never restore or clear the real Keychain session, rewrite the
/// saved server address, contact a server or open the real downloads store.
/// The isolated session uses in-memory persistence and the shared ephemeral
/// transport; Release builds compile this branch out and keep the normal
/// Keychain-backed startup.
@MainActor
enum MacHostedTestIsolation {
    struct Launch {
        let model: MacAppModel
        let persistence: any SessionPersistence
    }

    /// Names of the independent hosted-test signals observed in this process.
    static let detectionSignals: [String] = hostedTestRunnerSignals()
    static var isActive: Bool { !detectionSignals.isEmpty }

    private(set) static var hostLaunch: Launch?
    private(set) static var inertHostScenePrepared = false
    private(set) static var inertHostSceneMounted = false

    static func makeIsolatedSessionStore() -> (
        store: SessionStore,
        persistence: InMemorySessionPersistence
    ) {
        let persistence = InMemorySessionPersistence()
        let store = SessionStore(
            persistence: persistence,
            userAgent: MacAppModel.defaultUserAgent()
        )
        return (store, persistence)
    }

    static func makeHostAppLaunch() -> Launch {
        let isolated = makeIsolatedSessionStore()
        let launch = Launch(
            model: MacAppModel(session: isolated.store),
            persistence: isolated.persistence
        )
        hostLaunch = launch
        return launch
    }

    static func recordInertHostScenePrepared() {
        inertHostScenePrepared = true
    }

    static func recordInertHostSceneMounted() {
        inertHostSceneMounted = true
    }

    private static func hostedTestRunnerSignals() -> [String] {
        var signals: [String] = []
        let environment = ProcessInfo.processInfo.environment
        let keys = [
            "XCTestConfigurationFilePath",
            "XCTestBundlePath",
            "XCTestSessionIdentifier",
            "XCInjectBundleInto",
            "XCTestWorker",
        ]
        for key in keys where environment[key] != nil {
            signals.append("environment:\(key)")
        }
        if let inserted = environment["DYLD_INSERT_LIBRARIES"],
           inserted.contains("XCTest") || inserted.contains(".xctest") {
            signals.append("environment:DYLD_INSERT_LIBRARIES")
        }
        if NSClassFromString("XCTestCase") != nil {
            signals.append("class:XCTestCase")
        }
        if NSClassFromString("XCTestObservationCenter") != nil {
            signals.append("class:XCTestObservationCenter")
        }
        if Bundle.allBundles.contains(where: { $0.bundlePath.hasSuffix(".xctest") }) {
            signals.append("bundle:xctest")
        }
        if Bundle.allFrameworks.contains(where: { $0.bundlePath.contains("XCTest.framework") }) {
            signals.append("framework:XCTest")
        }
        return signals
    }
}
#endif
