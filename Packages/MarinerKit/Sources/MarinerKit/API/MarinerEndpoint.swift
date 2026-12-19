import Foundation

/// Every server endpoint the Apple client calls. `pathTemplate` mirrors the
/// server OpenAPI path templates for contract checks; `path` builds the
/// concrete request path with escaped path components.
enum MarinerEndpoint: Sendable, Equatable {
    case login
    case me
    case home
    case logout
    case browse
    case item(id: String)
    case shows
    case show(id: String)
    case season(id: String)
    case seasonItems(id: String)
    case setFavorite(itemId: String, isFavorite: Bool)
    case technicalInfo(itemId: String)
    case playbackState(itemId: String)
    case updatePlaybackState(itemId: String)
    case startHlsSession(itemId: String)
    case endHlsSession(sessionId: String)
    case stream(itemId: String)
    case themeBoot
    case themes
    case setTheme
    case downloadFile(downloadId: String)
    case originalDownload(itemId: String)
    case subtitles(itemId: String)
    case subtitle(itemId: String, trackId: String)
    case subtitleSearch(itemId: String)
    case subtitlePreview(itemId: String)
    case subtitleDownload(itemId: String)
    case deleteSubtitle(itemId: String, trackId: String)
    case markers(itemId: String)
    case trickplayManifest(itemId: String)
    case trickplaySprite(itemId: String)
    case nextUp(itemId: String)
    case localeBoot
    case preferences
    case setPreference(key: String)
    case deletePreference(key: String)
    case search
    case genres
    case people
    case person(id: String)
    case browseFavorites
    case userStats
    case activityFeed
    case collections
    case createCollection
    case renameCollection(id: String)
    case deleteCollection(id: String)
    case addCollectionItem(collectionId: String)
    case removeCollectionItem(collectionId: String, itemId: String)
    case pinOverride
    case updateProfile
    case changePassword
    case devices
    case renameDevice(id: String)
    case mergeDevice(id: String)
    case revokeDevice(id: String)
    case smartPlaylists
    case createSmartPlaylist
    case updateSmartPlaylist(id: String)
    case deleteSmartPlaylist(id: String)
    case smartPlaylistItems(id: String)
    case downloads
    case downloadOptions(itemId: String)
    case requestDownload(itemId: String)
    case cancelDownload(id: String)
    case retryDownload(id: String)
    case deleteDownload(id: String)
    case parties
    case createParty
    case party(id: String)
    case joinParty(id: String)
    case leaveParty(id: String)
    case setPartyReady(id: String)
    case startParty(id: String)
    case sendPartyChat(id: String)
    case controlParty(id: String)
    case partyEvents(id: String)
    case viewerEvents

    var method: String {
        switch self {
        case .login, .logout, .browse, .browseFavorites, .createCollection,
             .addCollectionItem, .pinOverride, .createSmartPlaylist,
             .requestDownload, .cancelDownload, .retryDownload, .createParty,
             .subtitlePreview, .subtitleDownload,
             .joinParty, .leaveParty, .setPartyReady, .startParty,
             .sendPartyChat, .controlParty, .mergeDevice, .revokeDevice:
            return "POST"
        case .setFavorite(_, let isFavorite):
            return isFavorite ? "PUT" : "DELETE"
        case .setTheme, .updatePlaybackState, .setPreference, .renameCollection,
             .updateProfile, .changePassword, .updateSmartPlaylist:
            return "PUT"
        case .deletePreference, .deleteCollection, .removeCollectionItem,
             .deleteSmartPlaylist, .deleteDownload, .endHlsSession,
             .deleteSubtitle:
            return "DELETE"
        case .renameDevice:
            return "PATCH"
        default:
            return "GET"
        }
    }

    /// Canonical server OpenAPI path template (leading slash, spec parameter
    /// names preserved) used by contract verification.
    var pathTemplate: String {
        switch self {
        case .login: return "/api/v1/auth/login"
        case .me: return "/api/v1/auth/me"
        case .home: return "/api/v1/home"
        case .logout: return "/api/v1/auth/logout"
        case .browse: return "/api/v1/browse"
        case .item: return "/api/v1/items/{id}"
        case .shows: return "/api/v1/shows"
        case .show: return "/api/v1/shows/{id}"
        case .season: return "/api/v1/seasons/{id}"
        case .seasonItems: return "/api/v1/seasons/{id}/items"
        case .setFavorite: return "/api/v1/favorites/{itemId}"
        case .technicalInfo: return "/api/v1/items/{id}/technical-info"
        case .playbackState: return "/api/v1/items/{id}/playback-state"
        case .updatePlaybackState: return "/api/v1/items/{id}/playback-state"
        case .startHlsSession: return "/api/v1/items/{id}/hls"
        case .endHlsSession: return "/api/v1/hls/{session_id}"
        case .stream: return "/api/v1/items/{id}/stream"
        case .themeBoot: return "/api/v1/theme/boot.js"
        case .themes: return "/api/v1/themes"
        case .setTheme: return "/api/v1/me/theme"
        case .downloadFile: return "/api/v1/downloads/{id}/file"
        case .originalDownload: return "/api/v1/items/{id}/download/original"
        case .subtitles: return "/api/v1/items/{id}/subtitles"
        case .subtitleSearch: return "/api/v1/items/{id}/subtitles/search"
        case .subtitlePreview: return "/api/v1/items/{id}/subtitles/preview"
        case .subtitleDownload: return "/api/v1/items/{id}/subtitles/download"
        case .subtitle, .deleteSubtitle: return "/api/v1/items/{id}/subtitles/{track_id}"
        case .markers: return "/api/v1/items/{item_id}/markers"
        case .trickplayManifest: return "/api/v1/items/{item_id}/trickplay"
        case .trickplaySprite: return "/api/v1/items/{item_id}/trickplay/sprite.jpg"
        case .nextUp: return "/api/v1/items/{id}/next-up"
        case .localeBoot: return "/api/v1/locale/boot.js"
        case .preferences: return "/api/v1/me/preferences"
        case .setPreference, .deletePreference: return "/api/v1/me/preferences/{key}"
        case .search: return "/api/v1/search"
        case .genres: return "/api/v1/genres"
        case .people: return "/api/v1/people"
        case .person: return "/api/v1/people/{id}"
        case .browseFavorites: return "/api/v1/browse/favorites"
        case .userStats: return "/api/v1/me/stats"
        case .activityFeed: return "/api/v1/activity-feed"
        case .collections, .createCollection: return "/api/v1/collections"
        case .renameCollection, .deleteCollection: return "/api/v1/collections/{id}"
        case .addCollectionItem: return "/api/v1/collections/{id}/items"
        case .removeCollectionItem: return "/api/v1/collections/{id}/items/{itemId}"
        case .pinOverride: return "/api/v1/auth/pin-override"
        case .updateProfile: return "/api/v1/me/profile"
        case .changePassword: return "/api/v1/me/password"
        case .devices: return "/api/v1/me/devices"
        case .renameDevice: return "/api/v1/me/devices/{id}"
        case .mergeDevice: return "/api/v1/me/devices/{id}/merge"
        case .revokeDevice: return "/api/v1/me/devices/{id}/revoke"
        case .smartPlaylists, .createSmartPlaylist: return "/api/v1/smart-playlists"
        case .updateSmartPlaylist, .deleteSmartPlaylist: return "/api/v1/smart-playlists/{id}"
        case .smartPlaylistItems: return "/api/v1/smart-playlists/{id}/items"
        case .downloads: return "/api/v1/downloads"
        case .downloadOptions: return "/api/v1/items/{id}/download/options"
        case .requestDownload: return "/api/v1/items/{id}/download"
        case .cancelDownload: return "/api/v1/downloads/{id}/cancel"
        case .retryDownload: return "/api/v1/downloads/{id}/retry"
        case .deleteDownload: return "/api/v1/downloads/{id}"
        case .parties, .createParty: return "/api/v1/parties"
        case .party: return "/api/v1/parties/{id}"
        case .joinParty: return "/api/v1/parties/{id}/join"
        case .leaveParty: return "/api/v1/parties/{id}/leave"
        case .setPartyReady: return "/api/v1/parties/{id}/ready"
        case .startParty: return "/api/v1/parties/{id}/start"
        case .sendPartyChat: return "/api/v1/parties/{id}/chat"
        case .controlParty: return "/api/v1/parties/{id}/control"
        case .partyEvents: return "/api/v1/parties/{id}/events"
        case .viewerEvents: return "/api/v1/events"
        }
    }

    /// Concrete request path (no leading slash) with each id escaped as one
    /// path segment.
    var path: String {
        switch self {
        case .login: return "api/v1/auth/login"
        case .me: return "api/v1/auth/me"
        case .home: return "api/v1/home"
        case .logout: return "api/v1/auth/logout"
        case .browse: return "api/v1/browse"
        case let .item(id): return "api/v1/items/\(Self.component(id))"
        case .shows: return "api/v1/shows"
        case let .show(id): return "api/v1/shows/\(Self.component(id))"
        case let .season(id): return "api/v1/seasons/\(Self.component(id))"
        case let .seasonItems(id): return "api/v1/seasons/\(Self.component(id))/items"
        case let .setFavorite(itemId, _): return "api/v1/favorites/\(Self.component(itemId))"
        case let .technicalInfo(itemId): return "api/v1/items/\(Self.component(itemId))/technical-info"
        case let .playbackState(itemId): return "api/v1/items/\(Self.component(itemId))/playback-state"
        case let .updatePlaybackState(itemId): return "api/v1/items/\(Self.component(itemId))/playback-state"
        case let .startHlsSession(itemId): return "api/v1/items/\(Self.component(itemId))/hls"
        case let .endHlsSession(sessionId): return "api/v1/hls/\(Self.component(sessionId))"
        case let .stream(itemId): return "api/v1/items/\(Self.component(itemId))/stream"
        case .themeBoot: return "api/v1/theme/boot.js"
        case .themes: return "api/v1/themes"
        case .setTheme: return "api/v1/me/theme"
        case let .downloadFile(downloadId): return "api/v1/downloads/\(Self.component(downloadId))/file"
        case let .originalDownload(itemId):
            return "api/v1/items/\(Self.component(itemId))/download/original"
        case let .subtitles(itemId): return "api/v1/items/\(Self.component(itemId))/subtitles"
        case let .subtitle(itemId, trackId), let .deleteSubtitle(itemId, trackId):
            return "api/v1/items/\(Self.component(itemId))/subtitles/\(Self.component(trackId))"
        case let .subtitleSearch(itemId):
            return "api/v1/items/\(Self.component(itemId))/subtitles/search"
        case let .subtitlePreview(itemId):
            return "api/v1/items/\(Self.component(itemId))/subtitles/preview"
        case let .subtitleDownload(itemId):
            return "api/v1/items/\(Self.component(itemId))/subtitles/download"
        case let .markers(itemId): return "api/v1/items/\(Self.component(itemId))/markers"
        case let .trickplayManifest(itemId): return "api/v1/items/\(Self.component(itemId))/trickplay"
        case let .trickplaySprite(itemId):
            return "api/v1/items/\(Self.component(itemId))/trickplay/sprite.jpg"
        case let .nextUp(itemId): return "api/v1/items/\(Self.component(itemId))/next-up"
        case .localeBoot: return "api/v1/locale/boot.js"
        case .preferences: return "api/v1/me/preferences"
        case let .setPreference(key), let .deletePreference(key):
            return "api/v1/me/preferences/\(Self.component(key))"
        case .search: return "api/v1/search"
        case .genres: return "api/v1/genres"
        case .people: return "api/v1/people"
        case let .person(id): return "api/v1/people/\(Self.component(id))"
        case .browseFavorites: return "api/v1/browse/favorites"
        case .userStats: return "api/v1/me/stats"
        case .activityFeed: return "api/v1/activity-feed"
        case .collections, .createCollection: return "api/v1/collections"
        case let .renameCollection(id), let .deleteCollection(id):
            return "api/v1/collections/\(Self.component(id))"
        case let .addCollectionItem(collectionId):
            return "api/v1/collections/\(Self.component(collectionId))/items"
        case let .removeCollectionItem(collectionId, itemId):
            return "api/v1/collections/\(Self.component(collectionId))/items/\(Self.component(itemId))"
        case .pinOverride: return "api/v1/auth/pin-override"
        case .updateProfile: return "api/v1/me/profile"
        case .changePassword: return "api/v1/me/password"
        case .devices: return "api/v1/me/devices"
        case let .renameDevice(id): return "api/v1/me/devices/\(Self.component(id))"
        case let .mergeDevice(id): return "api/v1/me/devices/\(Self.component(id))/merge"
        case let .revokeDevice(id): return "api/v1/me/devices/\(Self.component(id))/revoke"
        case .smartPlaylists, .createSmartPlaylist: return "api/v1/smart-playlists"
        case let .updateSmartPlaylist(id), let .deleteSmartPlaylist(id):
            return "api/v1/smart-playlists/\(Self.component(id))"
        case let .smartPlaylistItems(id):
            return "api/v1/smart-playlists/\(Self.component(id))/items"
        case .downloads: return "api/v1/downloads"
        case let .downloadOptions(itemId): return "api/v1/items/\(Self.component(itemId))/download/options"
        case let .requestDownload(itemId): return "api/v1/items/\(Self.component(itemId))/download"
        case let .cancelDownload(id): return "api/v1/downloads/\(Self.component(id))/cancel"
        case let .retryDownload(id): return "api/v1/downloads/\(Self.component(id))/retry"
        case let .deleteDownload(id): return "api/v1/downloads/\(Self.component(id))"
        case .parties, .createParty: return "api/v1/parties"
        case let .party(id): return "api/v1/parties/\(Self.component(id))"
        case let .joinParty(id): return "api/v1/parties/\(Self.component(id))/join"
        case let .leaveParty(id): return "api/v1/parties/\(Self.component(id))/leave"
        case let .setPartyReady(id): return "api/v1/parties/\(Self.component(id))/ready"
        case let .startParty(id): return "api/v1/parties/\(Self.component(id))/start"
        case let .sendPartyChat(id): return "api/v1/parties/\(Self.component(id))/chat"
        case let .controlParty(id): return "api/v1/parties/\(Self.component(id))/control"
        case let .partyEvents(id): return "api/v1/parties/\(Self.component(id))/events"
        case .viewerEvents: return "api/v1/events"
        }
    }

    /// Percent-encodes one path segment without letting a slash alter the path.
    static func component(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// One representative case per client endpoint, used by contract tests to
    /// prove every request path and method exists in the checked-in manifest.
    static let contractSamples: [MarinerEndpoint] = [
        .login, .me, .home, .logout, .browse, .item(id: "sample"), .shows,
        .show(id: "sample"), .season(id: "sample"), .seasonItems(id: "sample"),
        .setFavorite(itemId: "sample", isFavorite: true),
        .setFavorite(itemId: "sample", isFavorite: false),
        .technicalInfo(itemId: "sample"), .playbackState(itemId: "sample"),
        .updatePlaybackState(itemId: "sample"), .startHlsSession(itemId: "sample"),
        .endHlsSession(sessionId: "sample"), .stream(itemId: "sample"), .themeBoot,
        .themes, .setTheme, .downloadFile(downloadId: "sample"),
        .originalDownload(itemId: "sample"),
        .subtitles(itemId: "sample"), .subtitle(itemId: "sample", trackId: "sample"),
        .subtitleSearch(itemId: "sample"), .subtitlePreview(itemId: "sample"),
        .subtitleDownload(itemId: "sample"),
        .deleteSubtitle(itemId: "sample", trackId: "sample"),
        .markers(itemId: "sample"), .trickplayManifest(itemId: "sample"),
        .trickplaySprite(itemId: "sample"), .nextUp(itemId: "sample"), .localeBoot,
        .preferences, .setPreference(key: "sample"), .deletePreference(key: "sample"),
        .search, .genres, .people, .person(id: "sample"), .browseFavorites,
        .userStats, .activityFeed, .collections, .createCollection,
        .renameCollection(id: "sample"), .deleteCollection(id: "sample"),
        .addCollectionItem(collectionId: "sample"),
        .removeCollectionItem(collectionId: "sample", itemId: "sample"),
        .pinOverride, .updateProfile, .changePassword, .devices,
        .renameDevice(id: "sample"), .mergeDevice(id: "sample"),
        .revokeDevice(id: "sample"), .smartPlaylists, .createSmartPlaylist,
        .updateSmartPlaylist(id: "sample"), .deleteSmartPlaylist(id: "sample"),
        .smartPlaylistItems(id: "sample"), .downloads,
        .downloadOptions(itemId: "sample"), .requestDownload(itemId: "sample"),
        .cancelDownload(id: "sample"), .retryDownload(id: "sample"),
        .deleteDownload(id: "sample"), .parties, .createParty, .party(id: "sample"),
        .joinParty(id: "sample"), .leaveParty(id: "sample"),
        .setPartyReady(id: "sample"), .startParty(id: "sample"),
        .sendPartyChat(id: "sample"), .controlParty(id: "sample"),
        .partyEvents(id: "sample"), .viewerEvents,
    ]
}
