import Foundation

/// Source startup and installation for `PlaybackEngine`.
extension PlaybackEngine {
    // MARK: - Starting sources

    private func beginSource() -> Int {
        _ = detach()
        didReachEnd = false
        localPlaybackHold = false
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
        _ = cancelHlsRestart()
        cancelDirectFallback()
        didFallBackToHLS = false
        directFallbackUsed = false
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
        guard !tornDown, !Task.isCancelled, self.itemId == itemId else { return }
        let pendingRestart = cancelHlsRestart()
        let lease = captureSourceLease()
        await pendingRestart.release?.value
        guard isCurrentLease(lease) else { return }
        try await performHlsStart(
            itemId: itemId,
            resume: resume,
            knownDuration: knownDuration,
            volume: volume,
            subtitleTrackId: subtitleTrackId,
            lease: lease
        )
    }

    func performHlsStart(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?,
        subtitleTrackId: String?,
        lease: SourceLease
    ) async throws {
        guard isCurrentLease(lease) else { return }
        cancelDirectFallback()
        directFallbackUsed = false
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        _ = try await loadHls(
            itemId: itemId,
            resume: resume,
            knownDuration: knownDuration,
            volume: volume,
            subtitleTrackId: subtitleTrackId
        )
    }

    @discardableResult
    func loadHls(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?,
        subtitleTrackId: String?
    ) async throws -> Int? {
        guard let service else {
            throw MarinerError.invalidServerAddress
        }
        guard !tornDown, !Task.isCancelled, self.itemId == itemId else { return nil }
        if let volume { currentVolume = volume }
        let restartToken = hlsRestartToken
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
            guard isCurrent(generation), hlsRestartToken == restartToken else {
                throw CancellationError()
            }
            updateQualityCaps(for: session)
            currentSessionId = session.sessionId
            duration = max(session.durationSeconds > 0 ? session.durationSeconds : knownDuration, 0)
            windowStart = session.startSeconds
            // The server may clamp a near-end request or back off an anchor
            // without playable content. Its returned start is where media time
            // zero really is, so the content clock must follow that effective
            // anchor instead of the requested position.
            position = clampedPosition(session.startSeconds)
            updateSeekLandingTarget(position)
            try await service.waitForPlaylist(path: session.masterPlaylistUrl)
            guard isCurrent(generation), hlsRestartToken == restartToken else {
                throw CancellationError()
            }
            guard let resolved = service.resolvedURL(forPath: session.masterPlaylistUrl) else {
                throw MarinerError.invalidServerAddress
            }
            url = resolved
        } catch {
            if sourceGeneration == generation {
                self.reader = nil
                currentSessionId = nil
                availableQualityCaps = []
                if !Task.isCancelled, !tornDown, !(error is CancellationError) {
                    duration = max(duration > 0 ? duration : knownDuration, 0)
                    position = clampedPosition(resume)
                    updateSeekLandingTarget(position)
                }
            }
            await reader.release()?.value
            guard isCurrent(generation), hlsRestartToken == restartToken else {
                return nil
            }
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
        return generation
    }

    public func startOffline(
        url: URL,
        volume: Float?,
        resume: Double = 0,
        knownDuration: Double = 0,
        saveProgress: (@MainActor (Double, Double) async throws -> Void)? = nil
    ) async {
        guard !tornDown, !Task.isCancelled else { return }
        _ = cancelHlsRestart()
        cancelDirectFallback()
        didFallBackToHLS = false
        directFallbackUsed = false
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
        _ = cancelHlsRestart()
        cancelDirectFallback()
        didFallBackToHLS = false
        directFallbackUsed = false
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        let generation = beginSource()
        resetQualityControls()
        currentSessionId = session.sessionId
        windowStart = session.sessionStartSeconds
        self.duration = max(duration, 0)
        position = clampedPosition(transport.positionSeconds)
        pendingSeekContentSeconds = position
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
        let installURL = request?.url ?? source.url
        let installHeaders: [String: String] = source.kind == .offline || !ServerScope.isWebURL(installURL)
            ? [:] : request?.headers ?? [:]
        isBuffering = true
        transition(.loading)
        let generation = sourceGeneration
        player.eventHandler = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.isCurrent(generation) else { return }
                await self.handle(event)
            }
        }
        player.install(url: installURL, headers: installHeaders)
        applyQualityPreference()
        if player.supportsPlaybackRate {
            player.setPlaybackRate(playbackRate)
        }
    }

    // MARK: - Direct failure fallback

    func cancelDirectFallback() {
        directFallbackToken += 1
        fallbackTask?.cancel()
        fallbackTask = nil
    }

    /// Starts one fresh solo HLS reader after the active direct source fails.
    /// The failed direct source is invalidated synchronously so the phase moves
    /// to loading without surfacing a terminal error or accepting late direct
    /// events. Offline, party, unauthorized and already-replaced sources never
    /// enter this path, and a direct source can trigger at most one fallback.
    func beginDirectFallbackIfNeeded() -> Bool {
        guard fallsBackToHLSOnDirectFailure,
              !directFallbackUsed,
              service != nil,
              source?.kind == .direct,
              !tornDown,
              !Task.isCancelled,
              !authExpired,
              phase == .loading || phase == .ready
        else { return false }
        directFallbackUsed = true
        directFallbackToken += 1
        let token = directFallbackToken
        let itemSnapshot = itemId
        let anchor = fallbackAnchorPosition()
        let durationSnapshot = max(duration, 0)
        let volumeSnapshot = currentVolume
        _ = detach()
        isBuffering = true
        transition(.loading)
        didFallBackToHLS = true
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        fallbackTask?.cancel()
        fallbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                let installedGeneration = try await self.loadHls(
                    itemId: itemSnapshot,
                    resume: anchor,
                    knownDuration: durationSnapshot,
                    volume: volumeSnapshot,
                    subtitleTrackId: nil
                )
                guard self.isCurrentFallback(token: token, itemId: itemSnapshot),
                      let installedGeneration,
                      installedGeneration == self.sourceGeneration,
                      self.source?.kind == .hls
                else { return }
                self.onPresentationChanged?()
            } catch is CancellationError {
                // Cancelled by teardown, item change or a newer source.
            } catch {
                guard self.isCurrentFallback(token: token, itemId: itemSnapshot) else { return }
                self.fail(error)
            }
        }
        return true
    }

    /// Mints a fresh solo HLS reader after a failed fallback or HLS source,
    /// anchored at the current content position while preserving rate, volume
    /// and play intent. The player's Retry action uses this instead of looping
    /// back through a failed direct attempt.
    public func retryWithFreshHLS() async throws {
        guard !tornDown, !Task.isCancelled, !itemId.isEmpty else { return }
        let pendingRestart = cancelHlsRestart()
        let lease = captureSourceLease()
        await pendingRestart.release?.value
        guard isCurrentLease(lease) else { return }
        let anchor = fallbackAnchorPosition()
        let durationSnapshot = max(duration, 0)
        let volumeSnapshot = currentVolume
        cancelDirectFallback()
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        let installedGeneration = try await loadHls(
            itemId: lease.itemId,
            resume: anchor,
            knownDuration: durationSnapshot,
            volume: volumeSnapshot,
            subtitleTrackId: nil
        )
        guard !tornDown, !Task.isCancelled,
              itemId == lease.itemId,
              hlsRestartToken == lease.restartToken,
              let installedGeneration,
              installedGeneration == sourceGeneration,
              source?.kind == .hls
        else { return }
        onPresentationChanged?()
    }

    private func isCurrentFallback(token: Int, itemId: String) -> Bool {
        token == directFallbackToken && !tornDown && self.itemId == itemId && !Task.isCancelled
    }

    private func fallbackAnchorPosition() -> Double {
        let current = max(0, position.isFinite ? position : 0)
        guard duration > 0 else { return current }
        return min(current, max(0, duration - 1))
    }
}
