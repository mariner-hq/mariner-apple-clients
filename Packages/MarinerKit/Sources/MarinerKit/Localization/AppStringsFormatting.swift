import Foundation

public extension AppStrings {
    func welcome(_ name: String) -> String {
        String(format: home.welcomeBackFormat, name)
    }

    func seasonNumber(_ number: Int) -> String {
        String(format: common.seasonNumberFormat, number)
    }

    func itemCount(_ count: Int) -> String {
        String(format: count == 1 ? libraries.itemCountOne : libraries.itemCountMany, count)
    }

    func titlesCount(_ count: Int) -> String {
        String(format: count == 1 ? browse.itemCountOne : browse.itemCountMany, count)
    }

    func showCount(_ count: Int) -> String {
        String(format: count == 1 ? libraries.showsCountOne : libraries.showsCountMany, count)
    }

    func loadingLibrary(_ name: String) -> String {
        String(format: browse.loadingFormat, name)
    }

    func playNamed(_ title: String) -> String {
        String(format: detail.playNamedFormat, title)
    }

    func openDetails(_ title: String) -> String {
        String(format: detail.detailsNamedFormat, title)
    }

    func seasonsCount(_ count: Int) -> String {
        String(format: count == 1 ? detail.seasonsCountOne : detail.seasonsCountMany, count)
    }

    func episodesCount(_ count: Int) -> String {
        String(format: count == 1 ? detail.episodesCountOne : detail.episodesCountMany, count)
    }

    func episodeNumber(_ number: Int) -> String {
        String(format: detail.episodeNumberFormat, number)
    }

    func episodeNumber(_ number: Int, locale: Locale) -> String {
        let localized = localizedInteger(number, locale: locale)
        return detail.episodeNumberFormat.replacingOccurrences(of: "%d", with: localized)
    }

    func episodeCode(season: Int, episode: Int, locale: Locale) -> String {
        String(
            format: detail.episodeCodeFormat,
            localizedInteger(season, locale: locale),
            localizedInteger(episode, locale: locale)
        )
    }

    private func localizedInteger(_ value: Int, locale: Locale) -> String {
        value.formatted(.number.grouping(.never).locale(locale))
    }

    func playbackMode(_ label: String) -> String {
        String(format: player.playbackModeFormat, label)
    }

    func chapterNumber(_ number: Int) -> String {
        String(format: player.chapterNumberFormat, number)
    }

    func chapterNumber(_ number: Int, locale: Locale) -> String {
        let localized = localizedInteger(number, locale: locale)
        return player.chapterNumberFormat.replacingOccurrences(of: "%d", with: localized)
    }

    func audioOptionNumber(_ number: Int, locale: Locale) -> String {
        let localized = localizedInteger(number, locale: locale)
        return player.audioOptionNumberFormat.replacingOccurrences(of: "%d", with: localized)
    }

    func playbackSpeedValue(_ value: String) -> String {
        String(format: player.playbackSpeedFormat, value)
    }

    func qualityUpTo(_ label: String) -> String {
        String(format: player.qualityUpToFormat, label)
    }

    func qualityPreferredBitrate(_ value: String) -> String {
        String(format: player.qualityPreferredBitrateFormat, value)
    }

    func subtitleSyncHint(_ offset: String) -> String {
        String(format: player.subtitleSyncHintFormat, offset)
    }

    func subtitleOffset(_ value: String) -> String {
        String(format: player.subtitleOffsetFormat, value)
    }

    func removeTrack(_ label: String) -> String {
        String(format: subtitles.removeTrackFormat, label)
    }

    func selected(_ name: String) -> String {
        String(format: common.selectedFormat, name)
    }

    func requestFailed(status: Int) -> String {
        String(format: errors.requestFailedFormat, status)
    }

    func keychainSave(status: Int32) -> String {
        String(format: errors.keychainSaveFormat, Int(status))
    }

    func version(_ version: String) -> String {
        String(format: account.versionFormat, version)
    }

    func creditCount(_ count: Int) -> String {
        String(format: count == 1 ? people.creditCountOne : people.creditCountMany, count)
    }

    func suggestion(_ text: String) -> String {
        String(format: search.suggestionFormat, text)
    }

    func searchResultCount(_ count: Int) -> String {
        String(format: count == 1 ? search.resultCountOne : search.resultCountMany, count)
    }

    func searchTabEmptyTitle(_ label: String) -> String {
        String(format: search.tabEmptyTitleFormat, label)
    }

    func searchTabEmptyYetTitle(_ label: String) -> String {
        String(format: search.tabEmptyYetTitleFormat, label)
    }

    func searchPeopleMatched(_ count: Int) -> String {
        String(format: count == 1 ? search.noMediaFoundBodyOne : search.noMediaFoundBodyMany, count)
    }

    func partySeatsReady(_ ready: Int, _ present: Int) -> String {
        String(format: party.seatsReadyFormat, ready, present)
    }

    func partyWatching(_ count: Int) -> String {
        String(format: party.watchingFormat, count)
    }

    func partyStartedBy(_ name: String) -> String {
        String(format: party.startedByFormat, name)
    }

    func partyJoinWatching(_ count: Int) -> String {
        String(format: party.joinWatchingFormat, count)
    }

    func homeRoomHost(_ host: String, _ count: Int) -> String {
        String(format: home.roomHostFormat, host, count)
    }

    func downloadStatus(_ status: String) -> String {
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

    func downloadTierOption(_ tier: DownloadTier) -> String {
        String(format: downloads.tierOptionFormat, tier.name, tier.resolutionLabel, tier.videoBitrateKbps)
    }

    func downloadCodecLabel(_ codec: DownloadCodec) -> String {
        codec.isH264
            ? downloads.codecH264
            : String(format: downloads.codecOtherFormat, codec.label)
    }

    func downloadEstimatedSize(_ size: String) -> String {
        String(format: downloads.estimatedFormat, size)
    }

    func downloadExpiresOn(_ date: String) -> String {
        String(format: downloads.expiresOnFormat, date)
    }

    func downloadDeleteTitle(_ title: String) -> String {
        String(format: downloads.deleteTitleFormat, title)
    }

    func profileKind(_ rawKind: String) -> String {
        switch rawKind {
        case "standard": account.kindStandard
        case "kid": account.kindKid
        case "grandparent": account.kindGrandparent
        default: rawKind.capitalized
        }
    }


    func moreActions(_ title: String) -> String {
        String(format: itemActions.moreActionsFormat, title)
    }

    func downloadNamed(_ title: String) -> String {
        String(format: itemActions.downloadNamedFormat, title)
    }

    func addToCollectionNamed(_ title: String) -> String {
        String(format: itemActions.addToCollectionNamedFormat, title)
    }

    func appliedFilterCount(_ count: Int) -> String {
        String(format: browse.appliedCountFormat, count)
    }

}
