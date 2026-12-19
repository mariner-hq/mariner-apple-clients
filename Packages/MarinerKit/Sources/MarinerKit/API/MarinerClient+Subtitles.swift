import Foundation

extension MarinerClient {
    /// `GET /api/v1/items/{id}/subtitles/search` -- provider candidates for
    /// the viewer to pick from. The server answers 404 when providers found
    /// nothing and 422 when provider downloads are disabled.
    public func searchSubtitles(itemId: String) async throws -> [SubtitleCandidate] {
        let request = try makeRequest(endpoint: .subtitleSearch(itemId: itemId))
        return try await send(request, as: [SubtitleCandidate].self).value
    }

    /// `POST /api/v1/items/{id}/subtitles/preview` -- provider subtitle as
    /// WebVTT text without storing a track. Downloads remain explicit viewer
    /// actions.
    public func previewSubtitle(
        itemId: String,
        candidate: SubtitleCandidate
    ) async throws -> String {
        let body = try encodeBody(SubtitleDownloadRequest(candidate: candidate))
        var request = try makeRequest(endpoint: .subtitlePreview(itemId: itemId), body: body)
        request.setValue("text/vtt", forHTTPHeaderField: "Accept")
        let (data, _) = try await perform(request)
        guard let text = String(data: data, encoding: .utf8) else {
            throw MarinerError.decoding("subtitle preview encoding")
        }
        return text
    }

    /// `POST /api/v1/items/{id}/subtitles/download` -- downloads one provider
    /// candidate and stores it as a `downloaded` subtitle track. A 429 maps to
    /// `.rateLimited`, which the subtitle manager reports as the per-item
    /// downloaded-subtitle quota.
    public func downloadSubtitle(
        itemId: String,
        candidate: SubtitleCandidate
    ) async throws -> SubtitleTrack {
        let body = try encodeBody(SubtitleDownloadRequest(candidate: candidate))
        let request = try makeRequest(endpoint: .subtitleDownload(itemId: itemId), body: body)
        return try await send(request, as: SubtitleTrack.self).value
    }

    /// `DELETE /api/v1/items/{id}/subtitles/{track_id}` -- deletes a
    /// provider-downloaded subtitle track and its cached file. Embedded streams
    /// and sidecar files cannot be deleted through this endpoint.
    public func deleteSubtitle(itemId: String, trackId: String) async throws {
        let request = try makeRequest(
            endpoint: .deleteSubtitle(itemId: itemId, trackId: trackId)
        )
        _ = try await perform(request)
    }
}
