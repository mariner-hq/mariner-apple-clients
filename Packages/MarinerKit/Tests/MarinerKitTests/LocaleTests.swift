import Foundation
import Testing
@testable import MarinerKit

@Suite("Locale resolution")
struct LocaleTests {
    @Test("Home only promises Resume for resumable routes with progress")
    func homePlayAction() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            for local in [true, false] {
                for allows in [true, false] {
                    let action = HomePlayAction(hasProgress: true, local: local, serverAllowsResume: allows)
                    if local || allows {
                        #expect(action.title(in: strings) == strings.home.resume)
                        #expect(action.label(for: "Arrival", in: strings) == "\(strings.home.resume), Arrival")
                    } else {
                        #expect(action.title(in: strings) == strings.common.play)
                        #expect(action.label(for: "Arrival", in: strings) == strings.playNamed("Arrival"))
                    }
                    #expect(HomePlayAction(hasProgress: false, local: local, serverAllowsResume: allows) == .play)
                }
            }
        }
    }

    @Test("Offline actions name both the localized action and title")
    func offlinePlayName() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let name = strings.playOfflineNamed("Arrival")
            #expect(name.contains(strings.downloads.playOffline))
            #expect(name.contains("Arrival"))
        }
    }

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

    @Test("every locale catalog is complete and interpolation stays non-empty")
    func catalogsComplete() {
        func collectStrings(_ value: Any, path: String = "") -> [(String, String)] {
            var results: [(String, String)] = []
            for child in Mirror(reflecting: value).children {
                let name = path + "." + (child.label ?? "?")
                if let text = child.value as? String {
                    results.append((name, text))
                } else if type(of: child.value) != String.self {
                    results.append(contentsOf: collectStrings(child.value, path: name))
                }
            }
            return results
        }
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            let entries = collectStrings(catalog)
            #expect(!entries.isEmpty)
            for (key, value) in entries {
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale.rawValue)\(key)")
            }
            #expect(catalog.welcome("Ada").contains("Ada"))
            #expect(!catalog.itemCount(1).isEmpty)
            #expect(!catalog.titlesCount(2).isEmpty)
            #expect(!catalog.seasonNumber(3).isEmpty)
            #expect(!catalog.playNamed("Film").isEmpty)
            #expect(catalog.openDetails("Film").contains("Film"))
            #expect(!catalog.seasonsCount(2).isEmpty)
            #expect(!catalog.episodesCount(2).isEmpty)
            #expect(!catalog.detail.needsReviewBadge
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }


    @Test("format placeholders match English across every locale")
    func placeholderParity() {
        func collect(_ value: Any, path: String = "") -> [String: String] {
            var results: [String: String] = [:]
            for child in Mirror(reflecting: value).children {
                let name = path + "." + (child.label ?? "?")
                if let text = child.value as? String {
                    results[name] = text
                } else if type(of: child.value) != String.self {
                    results.merge(collect(child.value, path: name)) { _, new in new }
                }
            }
            return results
        }
        func placeholders(_ text: String) -> [String] {
            var result: [String] = []
            let chars = Array(text)
            var index = 0
            while index + 1 < chars.count {
                if chars[index] == "%" {
                    let next = chars[index + 1]
                    if next == "%" {
                        index += 2
                        continue
                    }
                    if next == "@" || next == "d" || next == "f" || next == "s" {
                        result.append("%\(next)")
                        index += 2
                        continue
                    }
                }
                index += 1
            }
            return result
        }
        let english = collect(AppStrings.english)
        for locale in AppLocale.allCases where locale != .en {
            let catalog = collect(AppStrings.forLocale(locale))
            for (path, englishValue) in english {
                guard let localized = catalog[path] else {
                    Issue.record("missing \(locale.rawValue)\(path)")
                    continue
                }
                #expect(
                    placeholders(localized) == placeholders(englishValue),
                    "\(locale.rawValue)\(path) placeholders differ"
                )
            }
        }
    }

    @Test("TLS guidance is neutral connection and trust guidance in every locale")
    func tlsGuidanceNeutralLocalized() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let guidance = strings.errors.tlsHint.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(!guidance.isEmpty, "\(locale.rawValue)")
            #expect(!guidance.lowercased().contains("http"), "\(locale.rawValue)")
            #expect(!guidance.lowercased().contains("://"), "\(locale.rawValue)")
            let warning = strings.login.cleartextWarning.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(!warning.isEmpty, "\(locale.rawValue)")
            #expect(warning.lowercased().contains("http"), "\(locale.rawValue)")
        }
    }

    @Test("pagination stalled copy is neutral for no-growth and cancelled batches in every locale")
    func paginationStalledNeutralLocalized() {
        let expected: [AppLocale: String] = [
            .en: "Loading more paused after repeated batches added nothing new or were interrupted.",
            .fr: "Le chargement s’est arrêté après plusieurs lots sans nouveaux résultats ou interrompus.",
            .de: "Das weitere Laden wurde nach mehreren Seiten ohne neue Ergebnisse oder mit Unterbrechungen pausiert.",
            .ar: "توقف تحميل المزيد بعد دفعات متكررة لم تُضِف نتائج جديدة أو انقطعت.",
            .es: "La carga se pausó tras varios lotes sin resultados nuevos o interrumpidos.",
            .pt: "O carregamento foi pausado após vários lotes sem novos resultados ou interrompidos.",
        ]
        let stalePhrases = [
            "last two",
            "les deux derniers",
            "letzten beiden",
            "dos últimas",
            "duas últimas",
            "الدفعتان الأخيرتان",
        ]
        for locale in AppLocale.allCases {
            let copy = AppStrings.forLocale(locale).common.paginationStalled
            #expect(copy == expected[locale], "\(locale.rawValue)")
            #expect(!copy.isEmpty, "\(locale.rawValue)")
            let lowercased = copy.lowercased()
            for phrase in stalePhrases {
                #expect(!lowercased.contains(phrase), "\(locale.rawValue): \(phrase)")
            }
        }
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
