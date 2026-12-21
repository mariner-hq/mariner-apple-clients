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
