import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

@MainActor
private func macPartySeededDiscovery(
    client: MarinerClient
) throws -> PartyDiscoveryStore {
    let discovery = PartyDiscoveryStore(client: client)
    let json = try macPartyDetailJSON(
        id: "p1",
        itemTitle: "Arrival",
        state: "live",
        seats: [
            macPartySeatObject(userId: "u1", displayName: "Ada"),
            macPartySeatObject(userId: "u-host", displayName: "Nora"),
        ]
    )
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let detail = try decoder.decode(PartyDetail.self, from: Data(json.utf8))
    discovery.apply(detail, client: client)
    return discovery
}

@Suite("Mac party rendering and localization", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacPartyRenderingTests {
    @Test("together card renders across six locales, RTL, Easy Reading and accessibility sizes")
    func togetherCardRendering() async throws {
        let stub = MacPartyStubSession { _ in
            .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let baseURL = try #require(URL(string: macPartyBaseURLString))
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        let discovery = try macPartySeededDiscovery(client: client)
        let selection = HomeSpotlight.resume(
            MediaItem(id: "m1", libraryId: "movies", title: "Arrival")
        )
        let card = MacPartyHomeTogetherView(
            selection: selection,
            client: client,
            fullNavigation: true
        )
        .environment(discovery)
        .environment(\.macOpenParty, { _ in })

        var standardHeight: CGFloat = 0
        for locale in AppLocale.allCases {
            let image = try macPartyRender(card, width: 560, locale: locale)
            #expect(image.width == 560, "\(locale.rawValue)")
            #expect(image.height > 120, "\(locale.rawValue)")
            if locale == .en { standardHeight = CGFloat(image.height) }
        }

        let easy = try macPartyRender(card, width: 560, locale: .en, easyReading: true)
        #expect(easy.width == 560)
        #expect(easy.height >= Int(standardHeight))
        let accessible = try macPartyRender(
            card,
            width: 560,
            locale: .en,
            typeSize: .accessibility3
        )
        #expect(accessible.width == 560)
        #expect(accessible.height > Int(standardHeight))
        let arabicAccessible = try macPartyRender(
            card,
            width: 560,
            locale: .ar,
            typeSize: .accessibility3
        )
        #expect(arabicAccessible.width == 560)
        #expect(arabicAccessible.height > 120)
    }

    @Test("chat and settings sheets render localized RTL accessibility layouts with existing labels")
    func sheetsRendering() async throws {
        let stub = MacPartyStubSession { _ in
            .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let baseURL = try #require(URL(string: macPartyBaseURLString))
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: MacPartyFakePlayer(),
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        let strings = AppStrings.forLocale(.ar)

        let chatHost = MacPartyHost(
            root: MacPartyChatView(model: model, myUserId: "u1")
                .environment(\.locale, AppLocale.ar.foundationLocale)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.dynamicTypeSize, .accessibility2)
                .modifier(MacEasyReadingModifier(enabled: true))
                .marinerThemeContext(.marinerDark)
                .frame(width: 560, height: 680),
            size: CGSize(width: 560, height: 680)
        )
        defer { chatHost.tearDown() }
        try await chatHost.settle()
        let chatSnapshot = chatHost.accessibilitySnapshot()
        #expect(chatSnapshot.contains(strings.party.chatTitle))
        #expect(chatSnapshot.contains(strings.party.chatEmptyRoom))
        #expect(chatSnapshot.contains(strings.party.chatPlaceholder))
        #expect(chatSnapshot.contains(strings.party.send))
        #expect(chatSnapshot.contains(strings.partyChatReactWith("🔥")))
        let chatBitmap = try chatHost.bitmap()
        #expect(chatBitmap.pixelWidth >= 560)
        #expect(chatBitmap.distinctColors >= 8)

        let settings = MacPartySettingsView(model: model)
        let standard = try macPartyRender(settings, width: 520, locale: .en)
        #expect(standard.width == 520)
        #expect(standard.height > 300)
        for locale in AppLocale.allCases {
            let image = try macPartyRender(
                settings,
                width: 520,
                locale: locale,
                easyReading: locale == .en,
                typeSize: locale == .ar ? .accessibility2 : .large
            )
            #expect(image.width == 520)
            #expect(image.height > 300)
        }
    }
}
