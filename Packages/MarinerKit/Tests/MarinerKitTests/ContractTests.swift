import Foundation
import Testing
@testable import MarinerKit

private enum ContractFixtureError: Error {
    case invalidShape(String)
    case missingDecoder(String)
}

@Suite("OpenAPI contract")
struct ContractTests {
    private func loadFixture(_ name: String) throws -> Any {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        return try JSONSerialization.jsonObject(with: data)
    }

    private func normalizedTemplate(_ path: String) -> String {
        path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { segment in
                segment.hasPrefix("{") && segment.hasSuffix("}") ? "{}" : String(segment)
            }
            .joined(separator: "/")
    }

    private func templateMatches(_ template: String, concretePath: String) -> Bool {
        let templateSegments = template
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        let concreteSegments = concretePath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard templateSegments.count == concreteSegments.count else { return false }
        for (templateSegment, concreteSegment) in zip(templateSegments, concreteSegments) {
            if templateSegment.hasPrefix("{") && templateSegment.hasSuffix("}") {
                if concreteSegment.isEmpty { return false }
            } else if templateSegment != concreteSegment {
                return false
            }
        }
        return true
    }

    @Test("client request paths and methods match the contract manifest")
    func clientEndpointsMatchManifest() throws {
        let manifest = try #require(try loadFixture("openapi-used.json") as? [String: Any])
        let entries = try #require(manifest["endpoints"] as? [[String: Any]])
        var manifestPairs: [(method: String, path: String)] = []
        for entry in entries {
            let method = try #require(entry["method"] as? String)
            let path = try #require(entry["path"] as? String)
            #expect(!(entry["operation_id"] as? String ?? "").isEmpty)
            #expect(!(entry["used_by"] as? [String] ?? []).isEmpty)
            #expect(!(entry["success_statuses"] as? [String] ?? []).isEmpty)
            manifestPairs.append((method, path))
        }

        let client = MarinerClient(baseURL: URL(string: "http://mariner.test:7797")!)
        let samples = MarinerEndpoint.contractSamples
        for endpoint in samples {
            let request = try client.makeRequest(endpoint: endpoint)
            #expect(request.httpMethod == endpoint.method, "\(endpoint.method) \(endpoint.path)")
            let urlPath = try #require(request.url?.path)
            #expect("/" + endpoint.path == urlPath, "unexpected concrete path for \(endpoint)")
            let matchesConcrete = manifestPairs.contains {
                $0.method == endpoint.method && templateMatches($0.path, concretePath: urlPath)
            }
            #expect(
                matchesConcrete,
                "no manifest endpoint matches \(endpoint.method) \(endpoint.path)"
            )
            let matchesTemplate = manifestPairs.contains {
                $0.method == endpoint.method
                    && normalizedTemplate($0.path) == normalizedTemplate(endpoint.pathTemplate)
            }
            #expect(
                matchesTemplate,
                "manifest missing template \(endpoint.method) \(endpoint.pathTemplate)"
            )
        }

        let sampleKeys = Set(samples.map {
            "\($0.method) \(normalizedTemplate($0.pathTemplate))"
        })
        let manifestKeys = Set(manifestPairs.map {
            "\($0.method) \(normalizedTemplate($0.path))"
        })
        #expect(sampleKeys == manifestKeys, "manifest and client endpoint catalogs differ")
    }

    @Test("DTO fixtures cover every manifest field and decode into Swift models")
    func dtoFixturesMatchManifest() throws {
        let manifest = try #require(try loadFixture("openapi-used.json") as? [String: Any])
        let dtos = try #require(manifest["dtos"] as? [String: [String: Any]])
        let fixtures = try #require(try loadFixture("openapi-dto-fixtures.json") as? [String: Any])
        let fixtureNames = Set(fixtures.keys)
        #expect(Set(dtos.keys) == fixtureNames, "manifest DTOs and fixtures must match")

        let snakeDecoder = JSONDecoder()
        snakeDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let plainDecoder = JSONDecoder()

        for (name, entry) in dtos {
            let fields = try #require(entry["fields"] as? [String], "fields for \(name)")
            let encoding = try #require(entry["encoding"] as? String, "encoding for \(name)")
            let required = entry["server_required"] as? [String] ?? []
            #expect(encoding == "snake_case" || encoding == "camelCase")
            #expect(Set(required).isSubset(of: Set(fields)))
            let fixture = try #require(fixtures[name] as? [String: Any], "fixture for \(name)")
            var covered = Set(fixture.keys)
            if name == "LibraryEntry" {
                let tv: [String: Any] = [
                    "kind": "tv", "show": try #require(fixtures["Show"]),
                    "episode_count": 12
                ]
                let data = try JSONSerialization.data(withJSONObject: tv)
                guard case let .tv(show, seasons) = try snakeDecoder.decode(LibraryEntry.self, from: data) else {
                    Issue.record("Expected a TV summary")
                    continue
                }
                #expect(show.listingEpisodeCount == 12)
                #expect(seasons.isEmpty)
                covered.formUnion(tv.keys)
            }
            let missing = Set(fields).subtracting(covered)
            #expect(missing.isEmpty, "\(name) fixture missing fields: \(missing.sorted())")
            let data = try JSONSerialization.data(withJSONObject: fixture)
            try decodeDTO(
                named: name,
                encoding: encoding,
                data: data,
                snake: snakeDecoder,
                plain: plainDecoder
            )
        }
    }

    @Test("LibraryResponse language stays optional and unread by the client")
    func libraryLanguageRemainsAdditive() throws {
        let manifest = try #require(try loadFixture("openapi-used.json") as? [String: Any])
        let schemas = try #require(manifest["schemas"] as? [String: Any])
        let library = try #require(schemas["LibraryResponse"] as? [String: Any])
        let properties = try #require(library["properties"] as? [String: Any])
        let language = try #require(properties["language"] as? [String: Any])
        let types = try #require(language["type"] as? [String])
        #expect(types.count == 2)
        #expect(types.contains("string"))
        #expect(types.contains("null"))
        let required = try #require(library["required"] as? [String])
        #expect(!required.contains("language"))

        let dtos = try #require(manifest["dtos"] as? [String: [String: Any]])
        let mediaLibrary = try #require(dtos["MediaLibrary"])
        let fields = try #require(mediaLibrary["fields"] as? [String])
        #expect(!fields.contains("language"))
        let serverRequired = try #require(mediaLibrary["server_required"] as? [String])
        #expect(!serverRequired.contains("language"))
    }

    @Test("Home spotlight availability fields stay pinned in the contract manifest")
    func homeSpotlightAvailabilityFields() throws {
        let manifest = try #require(try loadFixture("openapi-used.json") as? [String: Any])
        let schemas = try #require(manifest["schemas"] as? [String: Any])

        let item = try #require(schemas["ItemResponse"] as? [String: Any])
        let itemProperties = try #require(item["properties"] as? [String: Any])
        let missing = try #require(itemProperties["missing_since"] as? [String: Any])
        let missingTypes = try #require(missing["type"] as? [String])
        #expect(Set(missingTypes) == ["integer", "null"])
        let libraryID = try #require(itemProperties["library_id"] as? [String: Any])
        #expect(libraryID["type"] as? String == "string")

        let library = try #require(schemas["LibraryResponse"] as? [String: Any])
        let libraryProperties = try #require(library["properties"] as? [String: Any])
        let libraryType = try #require(libraryProperties["type"] as? [String: Any])
        #expect(libraryType["type"] as? String == "string")
        let libraryRequired = try #require(library["required"] as? [String])
        #expect(libraryRequired.contains("type"))

        let home = try #require(schemas["HomeResponse"] as? [String: Any])
        let homeRequired = try #require(home["required"] as? [String])
        #expect(Set(homeRequired).isSuperset(of: [
            "libraries", "featured", "continue_watching", "up_next", "favorites", "recently_added",
        ]))

        let dtos = try #require(manifest["dtos"] as? [String: [String: Any]])
        let mediaItem = try #require(dtos["MediaItem"])
        let mediaItemFields = try #require(mediaItem["fields"] as? [String])
        #expect(Set(mediaItemFields).isSuperset(of: [
            "album_id", "duration_seconds", "library_id", "missing_since", "position_seconds",
        ]))
        let mediaLibrary = try #require(dtos["MediaLibrary"])
        let mediaLibraryFields = try #require(mediaLibrary["fields"] as? [String])
        #expect(mediaLibraryFields.contains("type"))
    }

    @Test("representative fixtures decode expected values")
    func representativeFixtureValues() throws {
        let fixtures = try #require(try loadFixture("openapi-dto-fixtures.json") as? [String: Any])
        let snakeDecoder = JSONDecoder()
        snakeDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let plainDecoder = JSONDecoder()

        let mediaData = try fixtureData("MediaItem", from: fixtures)
        let item = try snakeDecoder.decode(MediaItem.self, from: mediaData)
        #expect(item.id == "sample")
        #expect(item.favorited)
        #expect(item.needsReview)
        #expect(item.hasOverrides)
        #expect(item.path == "/library/sample.mkv")
        #expect(item.provider == "tmdb")

        let playlistData = try fixtureData("SmartPlaylist", from: fixtures)
        let playlist = try snakeDecoder.decode(SmartPlaylist.self, from: playlistData)
        #expect(playlist.sorts == ["rating_desc", "title_asc"])
        #expect(SmartPlaylistDraft(playlist).filter.watched == false)

        let authData = try fixtureData("AuthResponse", from: fixtures)
        let auth = try snakeDecoder.decode(AuthResponse.self, from: authData)
        #expect(auth.token == "sample")
        #expect(auth.user.profile.displayName == "sample")

        let techData = try fixtureData("TechnicalInfo", from: fixtures)
        let technical = try snakeDecoder.decode(TechnicalInfo.self, from: techData)
        #expect(technical.probeState == "pending")
        #expect(technical.primaryAudioLanguage == "eng")
        #expect(technical.sourceHdr)
        #expect(technical.highBitDepth)
        #expect(technical.hdrOutputAvailable)
        #expect(technical.hdrOutputCodec == "hevc")

        let themeData = try fixtureData("ResolvedTheme", from: fixtures)
        let theme = try plainDecoder.decode(ResolvedTheme.self, from: themeData)
        #expect(theme.id == "mariner-dark")
        #expect(theme.layout.nav == "top")

        let localeData = try fixtureData("LocaleBootPayload", from: fixtures)
        let locale = try plainDecoder.decode(LocaleBootPayload.self, from: localeData)
        #expect(locale.serverDefault == "en")
        #expect(locale.profileLanguage == "fr")
    }

    private func fixtureData(_ name: String, from fixtures: [String: Any]) throws -> Data {
        guard let fixture = fixtures[name] as? [String: Any] else {
            throw ContractFixtureError.invalidShape(name)
        }
        return try JSONSerialization.data(withJSONObject: fixture)
    }

    private func decodeDTO(
        named name: String,
        encoding: String,
        data: Data,
        snake: JSONDecoder,
        plain: JSONDecoder
    ) throws {
        switch name {
        case "APIErrorBody": _ = try snake.decode(APIErrorBody.self, from: data)
        case "ActivityEntry": _ = try snake.decode(ActivityEntry.self, from: data)
        case "AudioTrack": _ = try snake.decode(AudioTrack.self, from: data)
        case "ActivityFeedResponse": _ = try snake.decode(ActivityFeedResponse.self, from: data)
        case "AuthResponse": _ = try snake.decode(AuthResponse.self, from: data)
        case "CastSummary": _ = try snake.decode(CastSummary.self, from: data)
        case "CollectionSummary": _ = try snake.decode(CollectionSummary.self, from: data)
        case "CompanySummary": _ = try snake.decode(CompanySummary.self, from: data)
        case "CrewSummary": _ = try snake.decode(CrewSummary.self, from: data)
        case "DownloadCodec": _ = try snake.decode(DownloadCodec.self, from: data)
        case "DownloadItem": _ = try snake.decode(DownloadItem.self, from: data)
        case "DownloadOptions": _ = try snake.decode(DownloadOptions.self, from: data)
        case "DownloadOriginal": _ = try snake.decode(DownloadOriginal.self, from: data)
        case "DownloadProgress": _ = try snake.decode(DownloadProgress.self, from: data)
        case "DownloadTier": _ = try snake.decode(DownloadTier.self, from: data)
        case "Genre": _ = try snake.decode(Genre.self, from: data)
        case "GenreSummary": _ = try snake.decode(GenreSummary.self, from: data)
        case "HlsSession": _ = try snake.decode(HlsSession.self, from: data)
        case "HomeLibraryRow": _ = try snake.decode(HomeLibraryRow.self, from: data)
        case "HomeResponse": _ = try snake.decode(HomeResponse.self, from: data)
        case "LibraryEntry": _ = try snake.decode(LibraryEntry.self, from: data)
        case "MarkersResponse": _ = try snake.decode(MarkersResponse.self, from: data)
        case "MediaItem": _ = try snake.decode(MediaItem.self, from: data)
        case "MediaLibrary": _ = try snake.decode(MediaLibrary.self, from: data)
        case "MediaMarker": _ = try snake.decode(MediaMarker.self, from: data)
        case "MonthlyStat": _ = try snake.decode(MonthlyStat.self, from: data)
        case "PaginatedLibraryEntries": _ = try snake.decode(PaginatedLibraryEntries.self, from: data)
        case "PaginatedMediaItems": _ = try snake.decode(PaginatedMediaItems.self, from: data)
        case "PaginatedPeopleResponse": _ = try snake.decode(PaginatedPeopleResponse.self, from: data)
        case "PartyChatMessage": _ = try snake.decode(PartyChatMessage.self, from: data)
        case "PartyDetail": _ = try snake.decode(PartyDetail.self, from: data)
        case "PartyMember": _ = try snake.decode(PartyMember.self, from: data)
        case "PartySeat": _ = try snake.decode(PartySeat.self, from: data)
        case "PartySessionInfo": _ = try snake.decode(PartySessionInfo.self, from: data)
        case "PartySummary": _ = try snake.decode(PartySummary.self, from: data)
        case "PartyTransport": _ = try snake.decode(PartyTransport.self, from: data)
        case "Person": _ = try snake.decode(Person.self, from: data)
        case "PlaybackState": _ = try snake.decode(PlaybackState.self, from: data)
        case "PreferenceAppliedResponse": _ = try snake.decode(PreferenceAppliedResponse.self, from: data)
        case "PreferenceValue": _ = try snake.decode(PreferenceValue.self, from: data)
        case "PreferencesResponse": _ = try snake.decode(PreferencesResponse.self, from: data)
        case "SearchResponse": _ = try snake.decode(SearchResponse.self, from: data)
        case "Season": _ = try snake.decode(Season.self, from: data)
        case "SeasonDetail": _ = try snake.decode(SeasonDetail.self, from: data)
        case "SeasonEntry": _ = try snake.decode(SeasonEntry.self, from: data)
        case "Show": _ = try snake.decode(Show.self, from: data)
        case "ShowDetail": _ = try snake.decode(ShowDetail.self, from: data)
        case "ShowSummary": _ = try snake.decode(ShowSummary.self, from: data)
        case "SmartPlaylist": _ = try snake.decode(SmartPlaylist.self, from: data)
        case "SubtitleCandidate": _ = try snake.decode(SubtitleCandidate.self, from: data)
        case "SubtitleTrack": _ = try snake.decode(SubtitleTrack.self, from: data)
        case "TechnicalInfo": _ = try snake.decode(TechnicalInfo.self, from: data)
        case "TechnicalSummary": _ = try snake.decode(TechnicalSummary.self, from: data)
        case "ThemeSummary": _ = try snake.decode(ThemeSummary.self, from: data)
        case "TrailerSummary": _ = try snake.decode(TrailerSummary.self, from: data)
        case "TrickplayManifest": _ = try snake.decode(TrickplayManifest.self, from: data)
        case "User": _ = try snake.decode(User.self, from: data)
        case "UserDevice": _ = try snake.decode(UserDevice.self, from: data)
        case "UserProfile": _ = try snake.decode(UserProfile.self, from: data)
        case "UserStats": _ = try snake.decode(UserStats.self, from: data)
        case "LocaleBootPayload": _ = try plain.decode(LocaleBootPayload.self, from: data)
        case "ResolvedTheme": _ = try plain.decode(ResolvedTheme.self, from: data)
        case "ThemeCapabilities": _ = try plain.decode(ThemeCapabilities.self, from: data)
        case "ThemeLayout": _ = try plain.decode(ThemeLayout.self, from: data)
        case "TrickplayFrame": _ = try plain.decode(TrickplayFrame.self, from: data)
        default:
            _ = encoding
            throw ContractFixtureError.missingDecoder(name)
        }
    }
}
