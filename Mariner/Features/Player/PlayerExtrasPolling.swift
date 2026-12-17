import Foundation
import MarinerKit

extension PlayerModel {
    func startMarkerPolling(itemId: String, client: MarinerClient) {
        markerPollTask?.cancel()
        markerPollTask = Task { [weak self] in
            for _ in 0..<12 {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, !self.isTornDownForPolling else { return }
                do {
                    let response = try await client.markers(itemId: itemId)
                    self.storeMarkers(response)
                    if !response.isAnalysisPending { return }
                } catch MarinerError.unauthorized {
                    self.markAuthExpiredFromPolling()
                    return
                } catch {
                    return
                }
            }
        }
    }

    func startTrickplayPolling(itemId: String, client: MarinerClient) {
        trickplayPollTask?.cancel()
        trickplayPollTask = Task { [weak self] in
            for _ in 0..<12 {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, !self.isTornDownForPolling else { return }
                do {
                    if let manifest = try await client.trickplayManifest(itemId: itemId) {
                        self.storeTrickplayValue(manifest)
                        return
                    }
                } catch MarinerError.unauthorized {
                    self.markAuthExpiredFromPolling()
                    return
                } catch {
                    return
                }
            }
        }
    }
}
