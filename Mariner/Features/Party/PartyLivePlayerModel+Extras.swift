import Foundation
import MarinerKit

/// Optional item extras for the party item: markers (skip pill and chapters)
/// and trickplay previews. Failures are silent because extras never block the
/// shared room transport.
extension PartyLivePlayerModel {
    func startExtras(itemId: String) {
        extrasTask?.cancel()
        extrasPoller.cancel()
        let generation = generation
        extrasTask = Task { [weak self] in
            await self?.loadExtras(itemId: itemId, generation: generation)
        }
    }

    private func loadExtras(itemId: String, generation: Int) async {
        guard !Task.isCancelled, isCurrent(generation) else { return }
        do {
            let response = try await client.markers(itemId: itemId)
            guard !Task.isCancelled, isCurrent(generation), detail?.itemId == itemId else { return }
            markers = response
            if response.isAnalysisPending {
                extrasPoller.startMarkerPolling(
                    itemId: itemId,
                    client: client,
                    onMarkers: { [weak self] updated in
                        guard let self, self.isCurrent(generation), self.detail?.itemId == itemId else { return }
                        self.markers = updated
                    },
                    onUnauthorized: { [weak self] in
                        guard let self, self.isCurrent(generation) else { return }
                        self.engine.markAuthExpired()
                    }
                )
            }
        } catch MarinerError.unauthorized {
            if isCurrent(generation) {
                engine.markAuthExpired()
            }
            return
        } catch {
            // Markers are optional (503 when not configured).
        }

        guard !Task.isCancelled, isCurrent(generation), detail?.itemId == itemId else { return }
        do {
            if let manifest = try await client.trickplayManifest(itemId: itemId) {
                guard !Task.isCancelled, isCurrent(generation), detail?.itemId == itemId else { return }
                trickplay = manifest
            } else if isCurrent(generation) {
                extrasPoller.startTrickplayPolling(
                    itemId: itemId,
                    client: client,
                    onManifest: { [weak self] manifest in
                        guard let self, self.isCurrent(generation), self.detail?.itemId == itemId else { return }
                        self.trickplay = manifest
                    },
                    onUnauthorized: { [weak self] in
                        guard let self, self.isCurrent(generation) else { return }
                        self.engine.markAuthExpired()
                    }
                )
            }
        } catch MarinerError.unauthorized {
            if isCurrent(generation) {
                engine.markAuthExpired()
            }
        } catch {
            // Trickplay is optional.
        }
    }

    func skipMarker(_ marker: MediaMarker) async {
        guard marker.isSkippable, let end = marker.endSeconds else { return }
        await seek(to: end)
    }

    /// Jumps to a chapter's start through the shared party seek control so the
    /// server timeline stays authoritative. A selection captured for an earlier
    /// item or reload generation is ignored.
    func selectChapter(_ chapter: MediaMarker, state: ChapterState) async {
        guard let itemId = detail?.itemId,
              isCurrent(state.generation),
              state.itemID == itemId,
              chapters.contains(chapter)
        else { return }
        await seek(to: chapter.startSeconds)
    }
}
