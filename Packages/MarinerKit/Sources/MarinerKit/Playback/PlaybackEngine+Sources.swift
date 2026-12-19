import Foundation

/// Source startup and installation for `PlaybackEngine`.
extension PlaybackEngine {
    // MARK: - Starting sources

    private func beginSource() -> Int {
        _ = detach()
        didReachEnd = false
        isBuffering = true
        transition(.loading)
        return sourceGeneration
    }

    func isCurrent(_ generation: Int) -> Bool {
        generation == sourceGeneration && !tornDown && !Task.isCancelled
    }

    public func start(
        plan: PlaybackPlan,
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?
    ) async throws {
        switch plan.mode {
        case .direct:
            try await startDirect(
                itemId: itemId,
                resume: resume,
                knownDuration: knownDuration,
                volume: volume
            )
        case .hls:
            try await startHls(
                itemId: itemId,
                resume: resume,
                knownDuration: knownDuration,
                volume: volume
            )
        }
    }

    public func startDirect(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?
    ) async throws {
        guard let url = service?.streamURL(itemId: itemId) else {
            throw MarinerError.invalidServerAddress
        }
        guard !tornDown, !Task.isCancelled, self.itemId == itemId else { return }
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        _ = beginSource()
        resetQualityControls()
        let total = max(knownDuration, 0)
        duration = total
        position = clampedPosition(resume)
        windowStart = 0
        currentSessionId = nil
        let source = PlaybackSource.direct(url: url, contentDuration: total)
        install(
            source: source,
            volume: volume,
            pendingSeekContent: position,
            pendingSeekThreshold: 0
        )
    }

    public func startHls(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?
    ) async throws {
        try await startHls(itemId: itemId, resume: resume, knownDuration: knownDuration, volume: volume, subtitleTrackId: nil)
    }

    public func startHls(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?,
        subtitleTrackId: String?
    ) async throws {
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        try await loadHls(
            itemId: itemId,
            resume: resume,
            knownDuration: knownDuration,
            volume: volume,
            subtitleTrackId: subtitleTrackId
        )
    }

    func loadHls(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?,
        subtitleTrackId: String?
    ) async throws {
        guard let service else {
            throw MarinerError.invalidServerAddress
        }
        guard !tornDown, !Task.isCancelled, self.itemId == itemId else { return }
        let generation = beginSource()
        availableQualityCaps = []
        // A shared session may be returned again before the previous reader's
        // DELETE completes. Never reuse that registration for its replacement.
        let reader = PlaybackHLSReader(service: service, clientId: clientSessionId)
        clientSessionId = UUID().uuidString
        self.reader = reader
        let session: HlsSession
        let url: URL
        let requestedBurn = subtitleTrackId?.trimmedNonEmpty
        do {
            session = try await reader.start(
                itemId: itemId,
                resume: resume,
                subtitleTrackId: requestedBurn
            )
            guard isCurrent(generation) else { throw CancellationError() }
            updateQualityCaps(for: session)
            currentSessionId = session.sessionId
            duration = max(session.durationSeconds > 0 ? session.durationSeconds : knownDuration, 0)
            position = clampedPosition(resume)
            windowStart = session.startSeconds
            try await service.waitForPlaylist(path: session.masterPlaylistUrl)
            guard isCurrent(generation) else { throw CancellationError() }
            guard let resolved = service.resolvedURL(forPath: session.masterPlaylistUrl) else {
                throw MarinerError.invalidServerAddress
            }
            url = resolved
        } catch {
            if sourceGeneration == generation {
                self.reader = nil
                currentSessionId = nil
                availableQualityCaps = []
            }
            await reader.release()?.value
            guard isCurrent(generation) else { return }
            throw error
        }
        requestedBurnSubtitleTrackId = requestedBurn
        let source = PlaybackSource.hls(
            url: url,
            session: session,
            knownDuration: knownDuration
        )
        install(
            source: source,
            volume: volume,
            pendingSeekContent: nil,
            pendingSeekThreshold: 0
        )
    }

    public func startOffline(
        url: URL,
        volume: Float?,
        resume: Double = 0,
        knownDuration: Double = 0,
        saveProgress: (@MainActor (Double, Double) async throws -> Void)? = nil
    ) async {
        guard !tornDown, !Task.isCancelled else { return }
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        let generation = beginSource()
        resetQualityControls()
        let loadedDuration = await player.assetDurationSeconds(for: url)
        guard isCurrent(generation) else { return }
        if let loadedDuration, loadedDuration.isFinite, loadedDuration > 0 {
            duration = loadedDuration
        } else {
            duration = max(knownDuration.isFinite ? knownDuration : 0, 0)
        }
        position = clampedPosition(resume)
        windowStart = 0
        currentSessionId = nil
        offlineProgressHandler = saveProgress
        let source = PlaybackSource.offline(url: url, contentDuration: duration)
        install(
            source: source,
            volume: volume,
            pendingSeekContent: position > 0 ? position : nil,
            pendingSeekThreshold: 0
        )
    }

    public func attachParty(
        session: PartySessionInfo,
        transport: PartyTransport,
        duration: Double,
        volume: Float?
    ) async throws {
        guard let service else {
            throw MarinerError.invalidServerAddress
        }
        guard !tornDown, !Task.isCancelled, phase != .ended else { return }
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        let generation = beginSource()
        resetQualityControls()
        currentSessionId = session.sessionId
        windowStart = session.sessionStartSeconds
        self.duration = max(duration, 0)
        position = max(transport.positionSeconds, 0)
        pendingSeekContentSeconds = transport.positionSeconds
        pendingSeekThreshold = 0.25
        shouldPlayWhenReady = transport.playing
        let path = "/api/v1/hls/\(session.sessionId)/master.m3u8"
        do {
            try await service.waitForPlaylist(path: path)
        } catch {
            guard isCurrent(generation) else { return }
            currentSessionId = nil
            throw error
        }
        guard isCurrent(generation) else { return }
        guard let url = service.resolvedURL(forPath: path) else {
            throw MarinerError.invalidServerAddress
        }
        let source = PlaybackSource.party(
            url: url,
            session: session,
            contentDuration: self.duration
        )
        install(
            source: source,
            volume: volume,
            pendingSeekContent: pendingSeekContentSeconds,
            pendingSeekThreshold: 0.25
        )
    }

    func install(
        source: PlaybackSource,
        volume: Float?,
        pendingSeekContent: Double?,
        pendingSeekThreshold: Double
    ) {
        self.source = source
        windowStart = source.windowStart
        duration = max(source.contentDuration, 0)
        if source.kind != .offline { offlineProgressHandler = nil }
        if let sessionId = source.sessionId {
            currentSessionId = sessionId
        }
        pendingSeekContentSeconds = pendingSeekContent ?? 0
        self.pendingSeekThreshold = pendingSeekThreshold
        if source.kind == .party || !player.supportsPlaybackRate {
            playbackRate = 1
        }
        if let volume {
            currentVolume = volume
            player.setVolume(volume)
        }
        let request = source.kind == .offline ? nil : service?.mediaRequest(for: source.url)
        isBuffering = true
        transition(.loading)
        let generation = sourceGeneration
        player.eventHandler = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.isCurrent(generation) else { return }
                await self.handle(event)
            }
        }
        player.install(url: request?.url ?? source.url, headers: request?.headers ?? [:])
        applyQualityPreference()
        if player.supportsPlaybackRate {
            player.setPlaybackRate(playbackRate)
        }
    }

}
