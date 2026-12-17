import Foundation
import Observation

/// Owns interface language resolution: device locale at launch, then the
/// server boot payload (profile override, Accept-Language, server default).
@MainActor
@Observable
public final class LanguageStore {
    public private(set) var current: LocaleResolution
    public private(set) var profileLanguage = ""
    public private(set) var serverDefault = "en"
    public private(set) var acceptLanguage = ""

    public init(deviceLanguage: String? = nil) {
        let device = deviceLanguage ?? Locale.preferredLanguages.joined(separator: ",")
        acceptLanguage = device
        let initial = LocaleResolver.resolve(
            profileLanguage: nil,
            acceptLanguage: device,
            serverDefault: nil
        )
        current = initial
        AppLanguage.apply(initial.locale)
    }

    public func load(client: MarinerClient) async {
        let outcome = await StoreOperation.run { try await client.localeBoot() }
        switch outcome {
        case let .success(payload):
            serverDefault = payload.serverDefault
            acceptLanguage = payload.acceptLanguage
            profileLanguage = payload.profileLanguage
            apply(
                LocaleResolver.resolve(
                    profileLanguage: payload.profileLanguage,
                    acceptLanguage: payload.acceptLanguage,
                    serverDefault: payload.serverDefault
                )
            )
        case .unauthorized, .failure:
            // Keep the device locale when the boot script is unreachable.
            MarinerLog.store.info("Locale boot payload unavailable; keeping device locale")
        }
    }

    /// Saves or clears the profile `interface.language` preference and
    /// re-resolves from the server boot payload.
    public func setLanguage(_ language: AppLocale?, client: MarinerClient) async throws {
        if let language {
            _ = try await client.setPreference(
                key: "interface.language",
                value: .string(language.rawValue)
            )
        } else {
            try await client.deletePreference(key: "interface.language")
        }
        await load(client: client)
    }

    public func resetToDevice() {
        profileLanguage = ""
        serverDefault = "en"
        let device = Locale.preferredLanguages.joined(separator: ",")
        acceptLanguage = device
        apply(
            LocaleResolver.resolve(
                profileLanguage: nil,
                acceptLanguage: device,
                serverDefault: nil
            )
        )
    }

    private func apply(_ resolution: LocaleResolution) {
        current = resolution
        AppLanguage.apply(resolution.locale)
    }
}
