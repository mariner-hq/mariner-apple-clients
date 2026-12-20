import Foundation
import Observation

/// Owns interface language resolution: device locale at launch, then the
/// server boot payload (profile override, Accept-Language, server default).
@MainActor
@Observable
public final class LanguageStore {
    public private(set) var current: LocaleResolution
    public private(set) var profileLanguage = ""
    /// A confirmed write changes server-localized data even if locale boot fails.
    public private(set) var metadataRevision: UInt64 = 0
    public private(set) var serverDefault = "en"
    public private(set) var acceptLanguage = ""
    private let deviceLanguage: String?
    @ObservationIgnored private var session = AppearanceSession.standalone()
    @ObservationIgnored private var boot = AppearanceRequests()

    private let fetchLocale: @Sendable (MarinerClient) async throws -> LocaleBootPayload
    private let publish: @Sendable (AppLocale) -> Void

    public convenience init(deviceLanguage: String? = nil) {
        self.init(deviceLanguage: deviceLanguage, publish: AppLanguage.apply)
    }

    init(
        deviceLanguage: String?,
        fetchLocale: @escaping @Sendable (MarinerClient) async throws -> LocaleBootPayload = { try await $0.localeBoot() },
        publish: @escaping @Sendable (AppLocale) -> Void
    ) {
        self.fetchLocale = fetchLocale
        self.publish = publish
        self.deviceLanguage = deviceLanguage
        let device = deviceLanguage ?? Locale.preferredLanguages.joined(separator: ",")
        acceptLanguage = device
        let initial = LocaleResolver.resolve(
            profileLanguage: nil,
            acceptLanguage: device,
            serverDefault: nil
        )
        current = initial
        publish(initial.locale)
    }

    public func bind(to client: MarinerClient?) {
        let next = AppearanceSession.bound(client?.cacheNamespace)
        guard next != session else { return }
        session = next
        resetToDevice()
    }

    public func load(client: MarinerClient) async {
        guard session.accept(client, onChange: resetToDevice), let id = boot.begin() else { return }
        defer { boot.finish(id) }
        await refresh(client: client, request: id)
    }

    private func refresh(client: MarinerClient, request: UUID) async {
        let outcome = await StoreOperation.run { try await fetchLocale(client) }
        guard boot.accepts(request) else { return }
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
        guard session.accept(client, onChange: resetToDevice), let request = boot.begin(selection: true)
        else { throw CancellationError() }
        defer { boot.finish(request) }
        do {
            if let language {
                _ = try await client.setPreference(
                    key: "interface.language",
                    value: .string(language.rawValue)
                )
            } else {
                try await client.deletePreference(key: "interface.language")
            }
        } catch {
            guard boot.accepts(request) else { throw CancellationError() }
            throw error
        }
        guard boot.accepts(request) else { throw CancellationError() }
        metadataRevision &+= 1
        await refresh(client: client, request: request)
        guard boot.accepts(request) else { throw CancellationError() }
    }

    func preferenceDidChange(client: MarinerClient) async {
        guard session.accept(client, onChange: resetToDevice) else { return }
        metadataRevision &+= 1
        await load(client: client)
    }

    public func resetToDevice() {
        boot = AppearanceRequests()
        metadataRevision = 0
        profileLanguage = ""
        serverDefault = "en"
        let device = deviceLanguage ?? Locale.preferredLanguages.joined(separator: ",")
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
        publish(resolution.locale)
    }
}
