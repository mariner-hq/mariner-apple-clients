import Foundation

/// Complete interface string catalogue. Every shipped locale is typed by this
/// shape so a missing string fails to compile instead of falling back silently.
public struct AppStrings: Sendable {
    public struct Common: Sendable {
        public let untitled: String
        public let seasonNumberFormat: String
        public let tv: String
        public let music: String
        public let loading: String
        public let loadMore: String
        public let loadingMore: String
        public let tryAgain: String
        public let ok: String
        public let close: String
        public let play: String
        public let pause: String
        public let favorite: String
        public let favorited: String
        public let addFavorite: String
        public let removeFavorite: String
        public let selectedFormat: String
    }

    public struct Tabs: Sendable {
        public let home: String
        public let libraries: String
        public let more: String
        public let account: String
    }

    public struct More: Sendable {
        public let search: String
        public let genres: String
        public let people: String
        public let favorites: String
        public let collections: String
        public let activity: String
        public let about: String
        public let roadmap: String
        public let donate: String
        public let smartPlaylists: String
    }

    public struct Tour: Sendable {
        public let title: String
        public let step1Title: String
        public let step1Body: String
        public let step2Title: String
        public let step2Body: String
        public let step3Title: String
        public let step3Body: String
        public let next: String
        public let skip: String
        public let done: String
    }

    public struct SmartPlaylists: Sendable {
        public let title: String
        public let emptyTitle: String
        public let emptyMessage: String
        public let couldNotLoad: String
    }

    public struct Preferences: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let reset: String
        public let sectionInterface: String
        public let sectionPlayback: String
        public let sectionSubtitles: String
        public let sectionAccessibility: String
        public let sectionDiscovery: String
        public let language: String
        public let autoplayNext: String
        public let nextUpWait: String
        public let onFinish: String
        public let resumeBehaviour: String
        public let defaultVolume: String
        public let subtitleDefaultMode: String
        public let preferredSubtitleLanguage: String
        public let preferForced: String
        public let homeOrdering: String
        public let onFinishStay: String
        public let onFinishHome: String
        public let onFinishDetails: String
        public let resumeAsk: String
        public let resumeResume: String
        public let resumeRestart: String
        public let subtitleOff: String
        public let subtitleAlways: String
        public let subtitleForeignAudio: String
        public let orderingSmart: String
        public let orderingRecent: String
        public let matchDevice: String
        public let secondsFormat: String
        public let percentFormat: String
    }

    public struct Meta: Sendable {
        public let aboutTitle: String
        public let roadmapTitle: String
        public let donateTitle: String
        public let creditsTitle: String
        public let creditsBody: String
        public let roadmapBody: String
        public let donateBody: String
        public let easyReading: String
    }

    public struct Activity: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let emptyTitle: String
        public let emptyMessage: String
    }

    public struct Collections: Sendable {
        public let title: String
        public let new: String
        public let namePlaceholder: String
        public let create: String
        public let emptyTitle: String
        public let emptyMessage: String
        public let couldNotLoad: String
        public let addToCollection: String
        public let remove: String
        public let delete: String
        public let rename: String
        public let save: String
        public let cancel: String
    }

    public struct Search: Sendable {
        public let title: String
        public let placeholder: String
        public let all: String
        public let noResultsTitle: String
        public let noResultsMessage: String
        public let people: String
        public let suggestionFormat: String
    }

    public struct Genres: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let emptyTitle: String
        public let emptyMessage: String
    }

    public struct People: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let emptyTitle: String
        public let emptyMessage: String
        public let sortCredits: String
        public let sortName: String
        public let sortRecent: String
        public let allRoles: String
        public let actors: String
        public let directors: String
        public let writers: String
        public let creditsTitle: String
        public let creditCountOne: String
        public let creditCountMany: String
    }

    public struct Favorites: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let emptyTitle: String
        public let emptyMessage: String
    }

    public struct LibraryTypes: Sendable {
        public let movie: String
        public let tv: String
        public let music: String
        public let other: String
    }

    public struct Login: Sendable {
        public let tagline: String
        public let server: String
        public let username: String
        public let usernamePlaceholder: String
        public let password: String
        public let passwordPlaceholder: String
        public let connect: String
        public let connecting: String
        public let selfHostedNote: String
        public let signInHint: String
        public let enterCredentials: String
    }

    public struct Home: Sendable {
        public let welcomeBackFormat: String
        public let couldNotLoad: String
        public let noLibrariesTitle: String
        public let noLibrariesMessage: String
        public let gettingReadyTitle: String
        public let gettingReadyMessage: String
        public let nothingTitle: String
        public let nothingMessage: String
        public let continueWatching: String
        public let featured: String
        public let upNext: String
        public let myFavorites: String
        public let loadingAccessibility: String
        public let spotlight: String
    }

    public struct Libraries: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let noLibrariesTitle: String
        public let noLibrariesMessage: String
        public let itemCountOne: String
        public let itemCountMany: String
    }

    public struct Browse: Sendable {
        public let sort: String
        public let sortTitles: String
        public let loadingFormat: String
        public let couldNotLoad: String
        public let nothingTitle: String
        public let nothingMessage: String
        public let itemCountOne: String
        public let itemCountMany: String
        public let titleAsc: String
        public let titleDesc: String
        public let recentlyAdded: String
        public let oldestAdded: String
        public let highestRated: String
        public let newestYear: String
        public let marinerScore: String
        public let newestRelease: String
        public let gridView: String
        public let listView: String
    }

    public struct Detail: Sendable {
        public let loadingDetails: String
        public let couldNotLoadTitle: String
        public let playNamedFormat: String
        public let details: String
        public let tagline: String
        public let released: String
        public let status: String
        public let episode: String
        public let studio: String
        public let loadingShow: String
        public let couldNotLoadShow: String
        public let tvShow: String
        public let seasons: String
        public let noSeasons: String
        public let production: String
        public let loadingSeason: String
        public let couldNotLoadSeason: String
        public let episodes: String
        public let noEpisodes: String
        public let genres: String
        public let cast: String
        public let crew: String
        public let episodeNumberFormat: String
        public let trailers: String
        public let playback: String
    }

    public struct Account: Sendable {
        public let title: String
        public let server: String
        public let profile: String
        public let role: String
        public let administrator: String
        public let viewer: String
        public let signOut: String
        public let versionFormat: String
        public let appearance: String
        public let serverDefaultTheme: String
        public let serverDefaultThemeDescription: String
        public let language: String
        public let matchDevice: String
        public let matchDeviceDescription: String
        public let kindStandard: String
        public let kindKid: String
        public let kindGrandparent: String
        public let adminBadge: String
        public let editProfile: String
        public let displayName: String
        public let save: String
        public let changePassword: String
        public let currentPassword: String
        public let newPassword: String
        public let passwordChanged: String
        public let statsTitle: String
        public let statsCompleted: String
        public let statsPlays: String
        public let statsWatchTime: String
        public let devicesTitle: String
        public let devicesCouldNotLoad: String
        public let revokeDevice: String
        public let sessionCountFormat: String
    }

    public struct Player: Sendable {
        public let preparing: String
        public let starting: String
        public let preparingAccessibility: String
        public let bufferingAccessibility: String
        public let couldNotPlay: String
        public let directPlay: String
        public let adaptiveStream: String
        public let playbackModeFormat: String
        public let seek: String
        public let closePlayer: String
        public let goBack10: String
        public let goForward10: String
        public let playbackFailed: String
        public let streamTimeout: String
        public let subtitles: String
        public let subtitlesOff: String
        public let skipIntro: String
        public let skipCredits: String
        public let nextUp: String
        public let playNext: String
        public let stay: String
        public let airPlay: String
        public let pictureInPicture: String
    }

    public struct Errors: Sendable {
        public let invalidServerAddress: String
        public let invalidResponse: String
        public let unauthorized: String
        public let rateLimited: String
        public let invalidCredentialsFallback: String
        public let encoding: String
        public let decoding: String
        public let transportOffline: String
        public let transportTimeout: String
        public let transportConnect: String
        public let tlsHint: String
        public let cancelled: String
        public let requestFailedFormat: String
    }

    public let common: Common
    public let tabs: Tabs
    public let libraryTypes: LibraryTypes
    public let login: Login
    public let home: Home
    public let libraries: Libraries
    public let browse: Browse
    public let detail: Detail
    public let more: More
    public let search: Search
    public let genres: Genres
    public let people: People
    public let favorites: Favorites
    public let collections: Collections
    public let activity: Activity
    public let tour: Tour
    public let smartPlaylists: SmartPlaylists
    public let preferences: Preferences
    public let meta: Meta
    public let account: Account
    public let player: Player
    public let errors: Errors

    public func welcome(_ name: String) -> String {
        String(format: home.welcomeBackFormat, name)
    }

    public func seasonNumber(_ number: Int) -> String {
        String(format: common.seasonNumberFormat, number)
    }

    public func itemCount(_ count: Int) -> String {
        String(format: count == 1 ? libraries.itemCountOne : libraries.itemCountMany, count)
    }

    public func titlesCount(_ count: Int) -> String {
        String(format: count == 1 ? browse.itemCountOne : browse.itemCountMany, count)
    }

    public func loadingLibrary(_ name: String) -> String {
        String(format: browse.loadingFormat, name)
    }

    public func playNamed(_ title: String) -> String {
        String(format: detail.playNamedFormat, title)
    }

    public func episodeNumber(_ number: Int) -> String {
        String(format: detail.episodeNumberFormat, number)
    }

    public func playbackMode(_ label: String) -> String {
        String(format: player.playbackModeFormat, label)
    }

    public func selected(_ name: String) -> String {
        String(format: common.selectedFormat, name)
    }

    public func requestFailed(status: Int) -> String {
        String(format: errors.requestFailedFormat, status)
    }

    public func version(_ version: String) -> String {
        String(format: account.versionFormat, version)
    }

    public func creditCount(_ count: Int) -> String {
        String(format: count == 1 ? people.creditCountOne : people.creditCountMany, count)
    }

    public func suggestion(_ text: String) -> String {
        String(format: search.suggestionFormat, text)
    }

    public func profileKind(_ rawKind: String) -> String {
        switch rawKind {
        case "standard": account.kindStandard
        case "kid": account.kindKid
        case "grandparent": account.kindGrandparent
        default: rawKind.capitalized
        }
    }

    public static func forLocale(_ locale: AppLocale) -> AppStrings {
        switch locale {
        case .en: .english
        case .fr: .french
        case .de: .german
        case .ar: .arabic
        case .es: .spanish
        case .pt: .portuguese
        }
    }

    public static let english = AppStrings(
        common: Common(
            untitled: "Untitled",
            seasonNumberFormat: "Season %d",
            tv: "TV",
            music: "Music",
            loading: "Loading...",
            loadMore: "Load more",
            loadingMore: "Loading more",
            tryAgain: "Try again",
            ok: "OK",
            close: "Close",
            play: "Play",
            pause: "Pause",
            favorite: "Favorite",
            favorited: "Favorited",
            addFavorite: "Add to favorites",
            removeFavorite: "Remove from favorites",
            selectedFormat: "%@, selected"
        ),
        tabs: Tabs(home: "Home", libraries: "Libraries", more: "More", account: "Account"),
        libraryTypes: LibraryTypes(movie: "Movies", tv: "TV", music: "Music", other: "Other"),
        login: Login(
            tagline: "Your media. Your server. Your rules.",
            server: "Server",
            username: "Username",
            usernamePlaceholder: "Your username",
            password: "Password",
            passwordPlaceholder: "Your password",
            connect: "Connect",
            connecting: "Connecting...",
            selfHostedNote: "Mariner is self-hosted. Sign in with the account on your server; your password never leaves this device except to authenticate.",
            signInHint: "Signs in to your Mariner server",
            enterCredentials: "Enter your username and password."
        ),
        home: Home(
            welcomeBackFormat: "Welcome back, %@",
            couldNotLoad: "Could not load your home",
            noLibrariesTitle: "No libraries yet",
            noLibrariesMessage: "Add a library in the Mariner web app. Your movies, shows and music will appear here.",
            gettingReadyTitle: "Your library is getting ready",
            gettingReadyMessage: "Mariner has libraries but nothing to show yet. Once a scan finds media, it will appear here.",
            nothingTitle: "Nothing to watch yet",
            nothingMessage: "Files exist in your libraries, but none are ready to present yet.",
            continueWatching: "Continue watching",
            featured: "Featured",
            upNext: "Up next",
            myFavorites: "My favorites",
            loadingAccessibility: "Loading your home",
            spotlight: "Home spotlight"
        ),
        libraries: Libraries(
            title: "Libraries",
            couldNotLoad: "Could not load libraries",
            noLibrariesTitle: "No libraries yet",
            noLibrariesMessage: "Add a library in the Mariner web app to get started.",
            itemCountOne: "1 item",
            itemCountMany: "%d items"
        ),
        browse: Browse(
            sort: "Sort",
            sortTitles: "Sort titles",
            loadingFormat: "Loading %@...",
            couldNotLoad: "Could not load this library",
            nothingTitle: "Nothing here yet",
            nothingMessage: "This library has no titles to show.",
            itemCountOne: "1 title",
            itemCountMany: "%d titles",
            titleAsc: "Title A-Z",
            titleDesc: "Title Z-A",
            recentlyAdded: "Recently added",
            oldestAdded: "Oldest added",
            highestRated: "Highest rated",
            newestYear: "Newest year",
            marinerScore: "Mariner score",
            newestRelease: "Newest release",
            gridView: "Grid",
            listView: "List"
        ),
        detail: Detail(
            loadingDetails: "Loading details...",
            couldNotLoadTitle: "Could not load this title",
            playNamedFormat: "Play %@",
            details: "Details",
            tagline: "Tagline",
            released: "Released",
            status: "Status",
            episode: "Episode",
            studio: "Studio",
            loadingShow: "Loading show...",
            couldNotLoadShow: "Could not load this show",
            tvShow: "TV Show",
            seasons: "Seasons",
            noSeasons: "No seasons are available for this show yet.",
            production: "Production",
            loadingSeason: "Loading season...",
            couldNotLoadSeason: "Could not load this season",
            episodes: "Episodes",
            noEpisodes: "No episodes are available for this season yet.",
            genres: "Genres",
            cast: "Cast",
            crew: "Crew",
            episodeNumberFormat: "E%d",
            trailers: "Trailers",
            playback: "Playback"
        ),
        more: More(search: "Search", genres: "Genres", people: "People", favorites: "Favorites", collections: "Collections", activity: "Activity", about: "About & Credits", roadmap: "Roadmap", donate: "Donate", smartPlaylists: "Smart playlists"),
        search: Search(
            title: "Search",
            placeholder: "Search titles and people",
            all: "All",
            noResultsTitle: "No results",
            noResultsMessage: "Try a different title, overview or name.",
            people: "People",
            suggestionFormat: "Did you mean \"%@\"?"
        ),
        genres: Genres(
            title: "Genres",
            couldNotLoad: "Could not load genres",
            emptyTitle: "No genres yet",
            emptyMessage: "Genres appear once your library is enriched."
        ),
        people: People(
            title: "People",
            couldNotLoad: "Could not load people",
            emptyTitle: "No people yet",
            emptyMessage: "People appear once titles are enriched with credits.",
            sortCredits: "Most credits",
            sortName: "Name A-Z",
            sortRecent: "Recently credited",
            allRoles: "All roles",
            actors: "Actors",
            directors: "Directors",
            writers: "Writers",
            creditsTitle: "Credits",
            creditCountOne: "1 credit",
            creditCountMany: "%d credits"
        ),
        favorites: Favorites(
            title: "Favorites",
            couldNotLoad: "Could not load favorites",
            emptyTitle: "No favorites yet",
            emptyMessage: "Tap the heart on a title to add it here."
        ),
        collections: Collections(
            title: "Collections",
            new: "New collection",
            namePlaceholder: "Collection name",
            create: "Create",
            emptyTitle: "No collections yet",
            emptyMessage: "Group titles into collections to find them quickly.",
            couldNotLoad: "Could not load collections",
            addToCollection: "Add to collection",
            remove: "Remove",
            delete: "Delete",
            rename: "Rename",
            save: "Save",
            cancel: "Cancel"
        ),
        activity: Activity(
            title: "Activity",
            couldNotLoad: "Could not load activity",
            emptyTitle: "No activity yet",
            emptyMessage: "Library, playback and account events will appear here."
        ),
        tour: Tour(
            title: "Welcome to Mariner",
            step1Title: "Your server, your library",
            step1Body: "Mariner reads the folders on your own hardware and keeps your movies, shows and music in one place.",
            step2Title: "Pick up where you left off",
            step2Body: "Home remembers what you were watching and suggests what comes next.",
            step3Title: "Make it yours",
            step3Body: "Choose a server palette theme and interface language in Account whenever you like.",
            next: "Next",
            skip: "Skip",
            done: "Done"
        ),
        smartPlaylists: SmartPlaylists(
            title: "Smart playlists",
            emptyTitle: "No smart playlists yet",
            emptyMessage: "Create a smart playlist in the Mariner web app and it will appear here.",
            couldNotLoad: "Could not load smart playlists"
        ),
        preferences: Preferences(
            title: "Preferences",
            couldNotLoad: "Could not load preferences",
            reset: "Reset",
            sectionInterface: "Interface",
            sectionPlayback: "Playback",
            sectionSubtitles: "Subtitles",
            sectionAccessibility: "Accessibility",
            sectionDiscovery: "Discovery",
            language: "Interface language",
            autoplayNext: "Autoplay next episode",
            nextUpWait: "Next-up prompt delay",
            onFinish: "When a title finishes",
            resumeBehaviour: "Resume behaviour",
            defaultVolume: "Default volume",
            subtitleDefaultMode: "Default subtitles",
            preferredSubtitleLanguage: "Preferred subtitle language",
            preferForced: "Prefer forced subtitles",
            homeOrdering: "Home ordering",
            onFinishStay: "Stay on player",
            onFinishHome: "Go home",
            onFinishDetails: "Open details",
            resumeAsk: "Ask",
            resumeResume: "Resume",
            resumeRestart: "Start over",
            subtitleOff: "Off",
            subtitleAlways: "Always",
            subtitleForeignAudio: "Foreign audio only",
            orderingSmart: "Smart",
            orderingRecent: "Recently added",
            matchDevice: "Match my device",
            secondsFormat: "%d sec",
            percentFormat: "%d%%"
        ),
        meta: Meta(
            aboutTitle: "About & Credits",
            roadmapTitle: "Roadmap",
            donateTitle: "Donate",
            creditsTitle: "Credits",
            creditsBody: "Metadata, artwork and subtitles come from TMDb, TheTVDB, TVmaze, MusicBrainz, iTunes, Wikipedia, OpenSubtitles and SubDL. Mariner is not endorsed by or affiliated with these providers.",
            roadmapBody: "Mariner is built in the open. Follow upcoming features and releases in the project roadmap.",
            donateBody: "Mariner is free and community funded. Donations keep the lights on; no feature is ever behind a paywall.",
            easyReading: "Easy Reading"
        ),
        account: Account(
            title: "Account",
            server: "Server",
            profile: "Profile",
            role: "Role",
            administrator: "Administrator",
            viewer: "Viewer",
            signOut: "Sign out",
            versionFormat: "Mariner for iOS %@",
            appearance: "Appearance",
            serverDefaultTheme: "Server default",
            serverDefaultThemeDescription: "Follow your profile persona and the server default.",
            language: "Language",
            matchDevice: "Match my device",
            matchDeviceDescription: "Follow your device language and the server default.",
            kindStandard: "Standard",
            kindKid: "Kid",
            kindGrandparent: "Grandparent",
            adminBadge: "ADMIN",
            editProfile: "Edit profile",
            displayName: "Display name",
            save: "Save",
            changePassword: "Change password",
            currentPassword: "Current password",
            newPassword: "New password",
            passwordChanged: "Password changed.",
            statsTitle: "Watch stats",
            statsCompleted: "Completed titles",
            statsPlays: "Total plays",
            statsWatchTime: "Watch time",
            devicesTitle: "Devices",
            devicesCouldNotLoad: "Could not load devices",
            revokeDevice: "Revoke",
            sessionCountFormat: "%d active"
        ),
        player: Player(
            preparing: "Preparing playback...",
            starting: "Starting stream...",
            preparingAccessibility: "Preparing playback",
            bufferingAccessibility: "Buffering",
            couldNotPlay: "Could not play this title",
            directPlay: "Direct play",
            adaptiveStream: "Adaptive stream",
            playbackModeFormat: "Playback mode: %@",
            seek: "Seek",
            closePlayer: "Close player",
            goBack10: "Go back 10 seconds",
            goForward10: "Go forward 10 seconds",
            playbackFailed: "Playback failed.",
            streamTimeout: "The server took too long to start the stream.",
            subtitles: "Subtitles",
            subtitlesOff: "Off",
            skipIntro: "Skip intro",
            skipCredits: "Skip credits",
            nextUp: "Next up",
            playNext: "Play next",
            stay: "Stay",
            airPlay: "AirPlay",
            pictureInPicture: "Picture in Picture"
        ),
        errors: Errors(
            invalidServerAddress: "Enter a valid server address, for example http://localhost:7797.",
            invalidResponse: "The server returned an unexpected response.",
            unauthorized: "Your session is no longer valid. Sign in again.",
            rateLimited: "Too many attempts. Wait a moment and try again.",
            invalidCredentialsFallback: "Invalid username or password.",
            encoding: "Could not prepare the request.",
            decoding: "The server returned data this version of Mariner does not understand.",
            transportOffline: "Could not reach the server. Check your connection and try again.",
            transportTimeout: "The server took too long to respond.",
            transportConnect: "Could not connect to the server. Check the address and that Mariner is running.",
            tlsHint: "The server answered without TLS. If it runs on local HTTP, use http:// instead of https://.",
            cancelled: "The request was cancelled.",
            requestFailedFormat: "Request failed with status %d."
        )
    )
}

/// Process-wide active language snapshot; the root view refreshes its tree
/// when the resolved locale changes.
public enum AppLanguage {
    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var locale: AppLocale = .en
        private var catalog: AppStrings = .english

        func read() -> (AppLocale, AppStrings) {
            lock.withLock { (locale, catalog) }
        }

        func write(_ locale: AppLocale) {
            lock.withLock {
                self.locale = locale
                self.catalog = AppStrings.forLocale(locale)
            }
        }
    }

    private static let storage = Storage()

    public static var locale: AppLocale { storage.read().0 }
    public static var strings: AppStrings { storage.read().1 }
    public static var direction: LocaleDirection { locale.direction }

    public static func apply(_ locale: AppLocale) {
        storage.write(locale)
    }
}

/// Shorthand used by app views; always reads the active locale at render time.
public var strings: AppStrings { AppLanguage.strings }
