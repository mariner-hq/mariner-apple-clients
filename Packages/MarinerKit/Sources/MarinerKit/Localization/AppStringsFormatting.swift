import Foundation

/// Locale-aware formatting helpers built on the typed string catalogue.
extension AppStrings {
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

    public func expectedPlayback(_ info: TechnicalInfo) -> String {
        guard let mode = PlaybackPlanner.expectedMode(for: info) else { return player.modeAtStart }
        return String(format: player.expectedModeFormat, mode == .direct ? player.directPlay : player.adaptiveStream)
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

    /// Localized watch-time hint such as "45m left" or "noch 45 Min.".
    /// Minutes are already rounded up like the WebUI `Math.ceil(remaining / 60)`.
    public func homeMinutesLeft(minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        let days = minutes / 1_440
        let hours = (minutes % 1_440) / 60
        let remaining = minutes % 60
        let duration: String
        if days > 0 {
            duration = hours > 0
                ? "\(days)\(home.durationDayUnit) \(hours)\(home.durationHourUnit)"
                : "\(days)\(home.durationDayUnit)"
        } else if hours > 0 {
            duration = remaining > 0
                ? "\(hours)\(home.durationHourUnit) \(remaining)\(home.durationMinuteUnit)"
                : "\(hours)\(home.durationHourUnit)"
        } else {
            duration = "\(remaining)\(home.durationMinuteUnit)"
        }
        return String(format: home.minutesLeftFormat, duration)
    }

    /// Watch-together room host line with localized singular, dual, few,
    /// many and hundred forms matching the WebUI `roomHost` copy.
    public func homeRoomHost(_ host: String, _ count: Int) -> String {
        if count == 1 { return String(format: home.roomHostOneFormat, host) }
        if count == 2 { return String(format: home.roomHostTwoFormat, host) }
        let remainder = abs(count % 100)
        if (3...10).contains(remainder) {
            return String(format: home.roomHostFewFormat, host, count)
        }
        if (11...99).contains(remainder) {
            return String(format: home.roomHostFormat, host, count)
        }
        return String(format: home.roomHostHundredFormat, host, count)
    }

    public func tourStepOf(_ current: Int, _ total: Int) -> String {
        String(format: tour.stepOfFormat, current, total)
    }

    public func partyActiveLiveCount(_ count: Int) -> String {
        String(format: party.activeLiveCountFormat, count)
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

    /// Localized rating such as "8.1 / 10" or "8,1 / 10".
    public func ratingValue(_ rating: Double, locale: Locale) -> String {
        let value = rating.formatted(.number.precision(.fractionLength(1)).locale(locale))
        return String(format: detail.ratingValueFormat, value)
    }

    /// Localized vote count such as "1,200 votes" or "1 vote".
    public func voteCount(_ count: Int, locale: Locale) -> String {
        if count == 1 { return detail.voteCountOne }
        let value = count.formatted(.number.locale(locale))
        return String(format: detail.voteCountMany, value)
    }

    /// Localized 0...100 Mariner score such as "85 / 100".
    public func marinerScoreValue(_ score: Int, locale: Locale) -> String {
        String(format: detail.marinerScoreValueFormat, localizedInteger(score, locale: locale))
    }

    /// Accessible person link label such as "View Ada Lovelace".
    public func openPerson(_ name: String) -> String {
        String(format: detail.openPersonFormat, name)
    }

    /// Accessible action-menu label naming the media subject.
    public func moreActions(_ title: String) -> String {
        String(format: itemActions.moreActionsFormat, title)
    }

    /// Accessible download label naming the media subject.
    public func downloadNamed(_ title: String) -> String {
        String(format: itemActions.downloadNamedFormat, title)
    }

    /// Accessible add-to-collection label naming the media subject.
    public func addToCollectionNamed(_ title: String) -> String {
        String(format: itemActions.addToCollectionNamedFormat, title)
    }

    /// Localized applied-filter count for filter toolbars and headers.
    public func appliedFilterCount(_ count: Int) -> String {
        String(format: browse.appliedCountFormat, count)
    }
}
