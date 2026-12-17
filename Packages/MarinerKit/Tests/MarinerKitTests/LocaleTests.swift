import Foundation
import Testing
@testable import MarinerKit

@Suite("Locale resolution")
struct LocaleTests {
    @Test("matches regional tags to their base locale")
    func matchTags() {
        #expect(LocaleResolver.matchLocale("fr-CA") == .fr)
        #expect(LocaleResolver.matchLocale("pt_BR") == .pt)
        #expect(LocaleResolver.matchLocale("ar") == .ar)
        #expect(LocaleResolver.matchLocale("ja") == nil)
        #expect(AppLocale.ar.direction == .rtl)
        #expect(AppLocale.fr.direction == .ltr)
    }

    @Test("weights Accept-Language entries and ignores zero or malformed entries")
    func acceptLanguage() {
        #expect(LocaleResolver.matchAcceptLanguage("fr-CA,fr;q=0.9,en;q=0.8") == .fr)
        #expect(LocaleResolver.matchAcceptLanguage("de;q=0.4, es;q=0.9") == .es)
        #expect(LocaleResolver.matchAcceptLanguage("ja, ar;q=0.7, en;q=0.5") == .ar)
        #expect(LocaleResolver.matchAcceptLanguage("fr;q=0, de;q=0.5") == .de)
        #expect(LocaleResolver.matchAcceptLanguage("de;q=bogus, es") == .es)
        #expect(LocaleResolver.matchAcceptLanguage("*") == nil)
        #expect(LocaleResolver.matchAcceptLanguage("") == nil)
    }

    @Test("resolves profile, device, server, then English")
    func precedence() {
        let profile = LocaleResolver.resolve(
            profileLanguage: "ar",
            acceptLanguage: "fr-FR",
            serverDefault: "de"
        )
        #expect(profile.locale == .ar)
        #expect(profile.direction == .rtl)
        #expect(profile.source == .profile)

        let device = LocaleResolver.resolve(
            profileLanguage: "",
            acceptLanguage: "pt-BR, en;q=0.8",
            serverDefault: "de"
        )
        #expect(device.locale == .pt)
        #expect(device.source == .device)

        let server = LocaleResolver.resolve(
            profileLanguage: "ja",
            acceptLanguage: "ja",
            serverDefault: "de"
        )
        #expect(server.locale == .de)
        #expect(server.source == .server)

        let fallback = LocaleResolver.resolve(profileLanguage: nil, acceptLanguage: nil, serverDefault: "unknown")
        #expect(fallback.locale == .en)
        #expect(fallback.source == .fallback)
    }

    @Test("parses the locale boot script and rejects malformed scripts")
    func bootScript() throws {
        let script = #"window.__MARINER_LOCALE__={"serverDefault":"de","acceptLanguage":"fr-CA,fr;q=0.9","profileLanguage":"es"};"#
        let payload = try LocaleBootPayload.parseBootScript(script)
        #expect(payload.serverDefault == "de")
        #expect(payload.acceptLanguage == "fr-CA,fr;q=0.9")
        #expect(payload.profileLanguage == "es")
        #expect(throws: MarinerError.self) {
            _ = try LocaleBootPayload.parseBootScript("var x = 1;")
        }
    }
}
