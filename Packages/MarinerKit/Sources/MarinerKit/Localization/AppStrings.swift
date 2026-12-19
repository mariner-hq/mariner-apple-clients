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
        public let downloads: String
        public let parties: String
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

    public struct Downloads: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let emptyTitle: String
        public let emptyMessage: String
        public let download: String
        public let options: String
        public let quality: String
        public let codec: String
        public let original: String
        public let start: String
        public let cancel: String
        public let retry: String
        public let delete: String
        public let playOffline: String
        public let saving: String
        public let statusQueued: String
        public let statusWaiting: String
        public let statusPreparing: String
        public let statusReady: String
        public let statusFailed: String
        public let statusCancelled: String
        public let noOptions: String
        public let dialogTitle: String
        public let dialogBody: String
        public let downloadCopy: String
        public let originalNote: String
        public let originalUnknown: String
        public let saveOriginal: String
        public let copyNote: String
        public let recommended: String
        public let preparingOriginal: String
        public let originalFailed: String
        public let viewDownloads: String
        public let moreOptions: String
        public let codecH264: String
        public let codecOtherFormat: String
        public let codecWarning: String
        public let hardwareNote: String
        public let tierOptionFormat: String
        public let subtitleTrack: String
        public let subtitlesNone: String
        public let subtitleBurnIn: String
        public let starting: String
        public let complete: String
        public let failed: String
        public let actionFailed: String
        public let waitingForPlayback: String
        public let progressLabel: String
        public let estimatedFormat: String
        public let expiresOnFormat: String
        public let noExpiry: String
        public let deleteTitleFormat: String
        public let deleteBody: String
        public let deleting: String
        public let optionsFailed: String
        public let tracksFailed: String
        public let downloadsFailed: String
        public let deleteFailed: String
    }

    public struct SmartPlaylists: Sendable {
        public let title: String
        public let emptyTitle: String
        public let emptyMessage: String
        public let couldNotLoad: String
        public let new: String
        public let edit: String
        public let namePlaceholder: String
        public let save: String
        public let cancel: String
        public let delete: String
        public let deleteConfirm: String
        public let defaultSort: String
        public let couldNotSave: String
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
        public let sourceDefault: String
        public let sourceProfile: String
        public let saveError: String
        public let hintLanguage: String
        public let hintAutoplayNext: String
        public let hintNextUpWait: String
        public let hintResumeBehaviour: String
        public let hintDefaultVolume: String
        public let hintOnFinish: String
        public let hintSubtitleDefaultMode: String
        public let hintPreferredSubtitleLanguage: String
        public let hintPreferForced: String
        public let hintHomeOrdering: String
        public let languageNone: String
        public let languageEn: String
        public let languageEs: String
        public let languageFr: String
        public let languageDe: String
        public let languageIt: String
        public let languagePt: String
        public let languageNl: String
        public let languagePl: String
        public let languageSv: String
        public let languageRu: String
        public let languageAr: String
        public let languageHi: String
        public let languageJa: String
        public let languageKo: String
        public let languageZh: String
        public let resetNamedFormat: String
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
        public let aboutBody: String
        public let licenseLabel: String
        public let licenseBody: String
        public let sourcesHeading: String
        public let tmdbHeading: String
        public let tmdbNotice: String
        public let tmdbLinkLabel: String
        public let tvdbHeading: String
        public let tvdbNotice: String
        public let tvdbLinkLabel: String
        public let tvmazeHeading: String
        public let tvmazeNotice: String
        public let tvmazeLinkLabel: String
        public let opensubtitlesHeading: String
        public let opensubtitlesCreditPrefix: String
        public let opensubtitlesLinkLabel: String
        public let subdlHeading: String
        public let subdlNotice: String
        public let subdlLinkLabel: String
        public let musicbrainzHeading: String
        public let musicbrainzNotice: String
        public let musicbrainzLogoNote: String
        public let musicbrainzLinkLabel: String
        public let wikipediaHeading: String
        public let wikipediaNotice: String
        public let wikipediaTrademark: String
        public let wikipediaLinkLabel: String
        public let itunesHeading: String
        public let itunesNotice: String
        public let itunesTrademark: String
        public let itunesLinkLabel: String
        public let supportTitle: String
        public let supportBody: String
        public let supportGitHub: String
        public let supportOpenCollective: String
        public let supportKofi: String
        public let supportCodeMonthly: String
        public let supportOpenCollectiveMonthly: String
        public let supportKofiOneOff: String
        public let easyReadingHint: String
        public let tmdbLogoAlt: String
        public let tvdbLogoAlt: String
        public let tvmazeLogoAlt: String
        public let subdlLogoAlt: String
        public let musicbrainzLogoAlt: String
        public let wikipediaLogoAlt: String
    }

    public struct Activity: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let emptyTitle: String
        public let emptyMessage: String
        public let markAllRead: String
        public let unread: String
        public let unreadCountOneFormat: String
        public let unreadCountFormat: String
    }

    public struct ActivityEvents: Sendable {
        public let libraryScanned: String
        public let settingsUpdated: String
        public let sessionRevoked: String
        public let backupCreated: String
        public let backupRestored: String
        public let scanScheduleUpdated: String
        public let scheduledTaskUpdated: String
        public let jobUpdated: String
        public let itemMetadataUpdated: String
        public let downloadUpdated: String
        public let enrichmentProgress: String
        public let probeBatchProgress: String
        public let streamStarted: String
        public let scanStarted: String
        public let scanWalkProgress: String
        public let scanCompleted: String
        public let trickplayGenerated: String
        public let trickplayFailed: String
        public let trickplayBatchProgress: String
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
        public let deleteConfirm: String
        public let delete: String
        public let rename: String
        public let save: String
        public let cancel: String
        public let countOne: String
        public let countMany: String
        public let newPlaylist: String
        public let smart: String
        public let addTo: String
        public let noItemsTitle: String
        public let noItemsBody: String
        public let noMatchesTitle: String
        public let removeItemFormat: String
        public let autoUpdating: String
        public let autoUpdatingTooltip: String
        public let matchesEverything: String
        public let newPlaylistTitle: String
        public let editPlaylistTitle: String
        public let builderHint: String
        public let emptyRuleOptions: String
        public let nameLabel: String
        public let matchAll: String
        public let matchAny: String
        public let addRule: String
        public let addGroup: String
        public let removeGroup: String
        public let savePlaylist: String
        public let editPlaylist: String
        public let saveFailed: String
        public let previewOne: String
        public let previewMany: String
        public let previewLoading: String
        public let previewFailed: String
        public let ruleFieldFormat: String
        public let ruleOperatorFormat: String
        public let ruleValueFormat: String
        public let removeRuleFormat: String
        public let valuePlaceholder: String
        public let ruleGroupToggleFormat: String
        public let ruleRootToggle: String
        public let watchedYes: String
        public let watchedNo: String
        public let personSearchPlaceholder: String
        public let removePerson: String
        public let removePersonFormat: String
        public let ruleFieldTitle: String
        public let ruleFieldKind: String
        public let ruleFieldGenre: String
        public let ruleFieldYear: String
        public let ruleFieldRating: String
        public let ruleFieldMarinerScore: String
        public let ruleFieldRuntime: String
        public let ruleFieldAdded: String
        public let ruleFieldReleaseDate: String
        public let ruleFieldAddedWithinDays: String
        public let ruleFieldContentRating: String
        public let ruleFieldLibrary: String
        public let ruleFieldPerson: String
        public let ruleFieldCompany: String
        public let ruleFieldNetwork: String
        public let ruleFieldOriginalLanguage: String
        public let ruleFieldCountry: String
        public let ruleFieldProviderScore: String
        public let ruleFieldWatched: String
        public let ruleFieldUnmatched: String
        public let operatorContains: String
        public let operatorIn: String
        public let operatorNotIn: String
        public let operatorEq: String
        public let operatorNotEq: String
        public let operatorGt: String
        public let operatorGte: String
        public let operatorLt: String
        public let operatorLte: String
        public let ruleWatched: String
        public let ruleNotWatched: String
        public let ruleAddedFormat: String
        public let ruleFieldSummaryFormat: String
        public let ruleFieldValueFormat: String
        public let ruleConjunctionAnd: String
        public let ruleConjunctionOr: String
        public let ruleUnsupported: String
        public let scoreProviderTmdb: String
        public let scoreProviderTvdb: String
        public let scoreMetricUser: String
        public let scoreMetricPopularity: String
        public let scoreMetricCritic: String
        public let sortTitle: String
        public let sortAdded: String
        public let sortUpdated: String
        public let sortYear: String
        public let sortReleaseDate: String
        public let sortRating: String
        public let sortPopularity: String
        public let sortMarinerScore: String
        public let sortRuntime: String
        public let sortSize: String
        public let sortEpisodes: String
        public let sortSeasons: String
        public let sortNextAir: String
        public let sortName: String
        public let sortItemCount: String
        public let sortAscending: String
        public let sortDescending: String
        public let sortPrimary: String
        public let sortThenBy: String
        public let addTiebreaker: String
        public let removeSort: String
        public let sortRatingHint: String
        public let sortPopularityHint: String
        public let sortMarinerScoreHint: String
    }

    public struct Search: Sendable {
        public let title: String
        public let placeholder: String
        public let all: String
        public let noResultsTitle: String
        public let noResultsMessage: String
        public let people: String
        public let suggestionFormat: String
        public let movies: String
        public let tvShows: String
        public let resultCountOne: String
        public let resultCountMany: String
        public let tabEmptyTitleFormat: String
        public let tabEmptyBody: String
        public let tabEmptyYetTitleFormat: String
        public let tabEmptyYetBody: String
        public let noMediaFoundTitle: String
        public let noMediaFoundBodyOne: String
        public let noMediaFoundBodyMany: String
        public let viewPeople: String
        public let showAllResults: String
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
        public let cleartextWarning: String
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
        public let watchTogether: String
        public let roomInvitation: String
        public let openRoom: String
        public let roomHostFormat: String
    }

    public struct Libraries: Sendable {
        public let title: String
        public let couldNotLoad: String
        public let noLibrariesTitle: String
        public let noLibrariesMessage: String
        public let itemCountOne: String
        public let itemCountMany: String
        public let browseAll: String
        public let switcherLabel: String
        public let showsCountOne: String
        public let showsCountMany: String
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
        public let filters: String
        public let kind: String
        public let all: String
        public let watched: String
        public let unwatched: String
        public let addedWithin: String
        public let daysFormat: String
        public let minRating: String
        public let ratingFormat: String
        public let decade: String
        public let decadeFormat: String
        public let clearAll: String
        public let apply: String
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
        public let episodeCodeFormat: String
        public let trailers: String
        public let playback: String
        public let related: String
        public let detailsNamedFormat: String
        public let needsReviewBadge: String
        public let seasonsCountOne: String
        public let seasonsCountMany: String
        public let episodesCountOne: String
        public let episodesCountMany: String
        public let sourceUnavailable: String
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
        public let restrictionLabel: String
        public let unlockPin: String
        public let pinLabel: String
        public let unlock: String
        public let pinError: String
        public let pinUnlocked: String
        public let avatarTitle: String
        public let avatarHint: String
        public let avatarInitials: String
        public let renameDevice: String
        public let deviceNamePlaceholder: String
        public let mergeDevice: String
        public let mergeInto: String
        public let persona: String
        public let kindNote: String
        public let contentLimit: String
        public let noLimit: String
        public let avatarPortraitNour: String
        public let avatarPortraitZaina: String
        public let avatarOptionFormat: String
        public let avatarUseInitials: String
        public let avatarChangeFormat: String
        public let statsLoading: String
        public let statsEmpty: String
        public let statsLoadError: String
        public let statsLastSixMonths: String
        public let activeNow: String
        public let lastActive: String
        public let devicesEmpty: String
        public let revokingDevice: String
        public let deviceActionsFormat: String
    }

    public struct Player: Sendable {
        public let preparing: String
        public let starting: String
        public let preparingAccessibility: String
        public let bufferingAccessibility: String
        public let couldNotPlay: String
        public let offlineCopyUnavailable: String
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
        public let resume: String
        public let startOver: String
        public let settings: String
        public let chapters: String
        public let chapterNumberFormat: String
        public let currentChapter: String
        public let playbackSpeed: String
        public let playbackSpeedFormat: String
        public let quality: String
        public let qualityDirectNote: String
        public let qualityFallbackNote: String
        public let qualityAdaptiveNote: String
        public let qualityOfflineNote: String
        public let qualityUnavailableNote: String
        public let qualityAutomatic: String
        public let qualityAutomaticDescription: String
        public let qualityUpToFormat: String
        public let qualityPreferredBitrateFormat: String
        public let audio: String
        public let audioDescription: String
        public let audioOriginal: String
        public let audioDefault: String
        public let audioOptionNumberFormat: String
        public let audioSelectionFailed: String
        public let noSubtitles: String
        public let subtitlesOfflineNote: String
        public let subtitleTextGroup: String
        public let subtitleImageGroup: String
        public let subtitleImageHint: String
        public let subtitleImageOnly: String
        public let subtitleImageBurnHint: String
        public let subtitleBurnRequesting: String
        public let subtitleBurnClearing: String
        public let subtitleBurnRequested: String
        public let subtitleBurnFailed: String
        public let subtitleBurnClearFailed: String
        public let subtitleBurnRevert: String
        public let subtitleNotSupported: String
        public let subtitleForced: String
        public let subtitleSdh: String
        public let subtitleForcedWhileOff: String
        public let subtitleSync: String
        public let subtitleSyncHintFormat: String
        public let subtitleSyncEarlier: String
        public let subtitleSyncLater: String
        public let subtitleSyncReset: String
        public let subtitleOffsetFormat: String
        public let subtitleStyle: String
        public let subtitleSize: String
        public let subtitleSizeSmall: String
        public let subtitleSizeMedium: String
        public let subtitleSizeLarge: String
        public let subtitleColor: String
        public let subtitleColorWhite: String
        public let subtitleColorYellow: String
        public let subtitleBackground: String
        public let subtitleBackgroundTranslucent: String
        public let subtitleBackgroundSolid: String
        public let subtitleBackgroundNone: String
        public let subtitlePosition: String
        public let subtitlePositionLow: String
        public let subtitlePositionHigh: String
        public let subtitleLoading: String
        public let subtitleDiscoveryFailed: String
        public let subtitleCueLoading: String
        public let subtitleCueFailed: String
        public let subtitleUnsupportedGroup: String
        public let subtitleUnsupportedHint: String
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
        public let sessionNotSaved: String
        public let keychainSaveFormat: String
    }

    public let common: Common
    public let tabs: Tabs
    public struct Subtitles: Sendable {
        public let heading: String
        public let available: String
        public let findOnline: String
        public let searching: String
        public let none: String
        public let noneFound: String
        public let noLanguageResults: String
        public let allLanguages: String
        public let disabled: String
        public let perfectMatch: String
        public let searchFailed: String
        public let download: String
        public let downloading: String
        public let preview: String
        public let previewing: String
        public let previewFailed: String
        public let downloadFailed: String
        public let remove: String
        public let removeTrackFormat: String
        public let removeFailed: String
        public let notSupported: String
        public let sdH: String
        public let forced: String
        public let downloads: String
        public let fps: String
        public let tracksFailed: String
        public let quotaExceeded: String
        public let removeConfirm: String
        public let creditPrefix: String
        public let creditLinkLabel: String
    }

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
    public let party: Party
    public let downloads: Downloads
    public let preferences: Preferences
    public let meta: Meta
    public let account: Account
    public let player: Player
    public let errors: Errors
    public let activityEvents: ActivityEvents
    public let subtitles: Subtitles

    public func welcome(_ name: String) -> String { String(format: home.welcomeBackFormat, name) }
    public func seasonNumber(_ number: Int) -> String { String(format: common.seasonNumberFormat, number) }
    public func itemCount(_ count: Int) -> String { String(format: count == 1 ? libraries.itemCountOne : libraries.itemCountMany, count) }
    public func titlesCount(_ count: Int) -> String { String(format: count == 1 ? browse.itemCountOne : browse.itemCountMany, count) }

    public func showCount(_ count: Int) -> String {
        String(format: count == 1 ? libraries.showsCountOne : libraries.showsCountMany, count)
    }

    public func collectionCount(_ count: Int) -> String {
        String(format: count == 1 ? collections.countOne : collections.countMany, count)
    }

    public func removeItemLabel(_ title: String) -> String {
        String(format: collections.removeItemFormat, title)
    }

    public func smartPlaylistPreviewCount(_ count: Int) -> String {
        String(format: count == 1 ? collections.previewOne : collections.previewMany, count)
    }

    public func ruleFieldLabel(_ number: Int) -> String {
        String(format: collections.ruleFieldFormat, number)
    }

    public func ruleOperatorLabel(_ number: Int) -> String {
        String(format: collections.ruleOperatorFormat, number)
    }

    public func ruleValueLabel(_ number: Int) -> String {
        String(format: collections.ruleValueFormat, number)
    }

    public func removeRuleLabel(_ number: Int) -> String {
        String(format: collections.removeRuleFormat, number)
    }

    public func groupToggleLabel(_ number: Int) -> String {
        String(format: collections.ruleGroupToggleFormat, number)
    }

    public func removePersonNamed(_ name: String) -> String {
        String(format: collections.removePersonFormat, name)
    }

    public func loadingLibrary(_ name: String) -> String {
        String(format: browse.loadingFormat, name)
    }

    public func playNamed(_ title: String) -> String {
        String(format: detail.playNamedFormat, title)
    }

    public func openDetails(_ title: String) -> String {
        String(format: detail.detailsNamedFormat, title)
    }

    public func seasonsCount(_ count: Int) -> String {
        String(format: count == 1 ? detail.seasonsCountOne : detail.seasonsCountMany, count)
    }

    public func episodesCount(_ count: Int) -> String {
        String(format: count == 1 ? detail.episodesCountOne : detail.episodesCountMany, count)
    }

    public func episodeNumber(_ number: Int) -> String {
        String(format: detail.episodeNumberFormat, number)
    }

    public func episodeNumber(_ number: Int, locale: Locale) -> String {
        let localized = localizedInteger(number, locale: locale)
        return detail.episodeNumberFormat.replacingOccurrences(of: "%d", with: localized)
    }

    public func episodeCode(season: Int, episode: Int, locale: Locale) -> String {
        String(
            format: detail.episodeCodeFormat,
            localizedInteger(season, locale: locale),
            localizedInteger(episode, locale: locale)
        )
    }

    private func localizedInteger(_ value: Int, locale: Locale) -> String {
        value.formatted(.number.grouping(.never).locale(locale))
    }

    public func playbackMode(_ label: String) -> String {
        String(format: player.playbackModeFormat, label)
    }

    public func chapterNumber(_ number: Int) -> String {
        String(format: player.chapterNumberFormat, number)
    }

    public func chapterNumber(_ number: Int, locale: Locale) -> String {
        let localized = localizedInteger(number, locale: locale)
        return player.chapterNumberFormat.replacingOccurrences(of: "%d", with: localized)
    }

    public func audioOptionNumber(_ number: Int, locale: Locale) -> String {
        let localized = localizedInteger(number, locale: locale)
        return player.audioOptionNumberFormat.replacingOccurrences(of: "%d", with: localized)
    }

    public func playbackSpeedValue(_ value: String) -> String {
        String(format: player.playbackSpeedFormat, value)
    }

    public func qualityUpTo(_ label: String) -> String {
        String(format: player.qualityUpToFormat, label)
    }

    public func qualityPreferredBitrate(_ value: String) -> String {
        String(format: player.qualityPreferredBitrateFormat, value)
    }

    public func subtitleSyncHint(_ offset: String) -> String {
        String(format: player.subtitleSyncHintFormat, offset)
    }

    public func subtitleOffset(_ value: String) -> String {
        String(format: player.subtitleOffsetFormat, value)
    }

    public func removeTrack(_ label: String) -> String {
        String(format: subtitles.removeTrackFormat, label)
    }

    public func selected(_ name: String) -> String {
        String(format: common.selectedFormat, name)
    }

    public func requestFailed(status: Int) -> String {
        String(format: errors.requestFailedFormat, status)
    }

    public func keychainSave(status: Int32) -> String {
        String(format: errors.keychainSaveFormat, Int(status))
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

    public func searchResultCount(_ count: Int) -> String {
        String(format: count == 1 ? search.resultCountOne : search.resultCountMany, count)
    }

    public func searchTabEmptyTitle(_ label: String) -> String {
        String(format: search.tabEmptyTitleFormat, label)
    }

    public func searchTabEmptyYetTitle(_ label: String) -> String {
        String(format: search.tabEmptyYetTitleFormat, label)
    }

    public func searchPeopleMatched(_ count: Int) -> String {
        String(format: count == 1 ? search.noMediaFoundBodyOne : search.noMediaFoundBodyMany, count)
    }

    public func homeRoomHost(_ host: String, _ count: Int) -> String {
        String(format: home.roomHostFormat, host, count)
    }

    public func downloadStatus(_ status: String) -> String {
        switch status {
        case "queued": downloads.statusQueued
        case "waiting": downloads.statusWaiting
        case "preparing": downloads.statusPreparing
        case "ready": downloads.statusReady
        case "failed": downloads.statusFailed
        case "cancelled": downloads.statusCancelled
        default: status.capitalized
        }
    }

    public func downloadTierOption(_ tier: DownloadTier) -> String {
        String(format: downloads.tierOptionFormat, tier.name, tier.resolutionLabel, tier.videoBitrateKbps)
    }

    public func downloadCodecLabel(_ codec: DownloadCodec) -> String {
        codec.isH264
            ? downloads.codecH264
            : String(format: downloads.codecOtherFormat, codec.label)
    }

    public func downloadEstimatedSize(_ size: String) -> String {
        String(format: downloads.estimatedFormat, size)
    }

    public func downloadExpiresOn(_ date: String) -> String {
        String(format: downloads.expiresOnFormat, date)
    }

    public func downloadDeleteTitle(_ title: String) -> String {
        String(format: downloads.deleteTitleFormat, title)
    }

    public func profileKind(_ rawKind: String) -> String {
        switch rawKind {
        case "standard": account.kindStandard
        case "kid": account.kindKid
        case "grandparent": account.kindGrandparent
        default: rawKind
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

}

/// Compatibility language for non-view callers, including API errors.
public enum AppLanguage {
    private static let storage = RuntimeSnapshot(AppLocale.en)

    public static var locale: AppLocale { storage.value }
    public static var strings: AppStrings { .forLocale(locale) }
    public static var direction: LocaleDirection { locale.direction }

    public static func apply(_ locale: AppLocale) {
        storage.value = locale
    }
}

/// Compatibility shorthand for code outside a view hierarchy.
public var strings: AppStrings { AppLanguage.strings }
