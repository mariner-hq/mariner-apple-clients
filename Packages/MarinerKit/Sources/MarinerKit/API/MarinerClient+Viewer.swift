import Foundation

extension MarinerClient {
    private struct UpdateProfileBody: Encodable {
        let displayName: String
        let avatarKey: String?
    }

    private struct ChangePasswordBody: Encodable {
        let currentPassword: String
        let newPassword: String
    }

    private struct ChangePasswordResponse: Decodable {
        let status: String
    }

    private struct PinOverrideBody: Encodable {
        let pin: String
    }

    /// `POST /api/v1/auth/pin-override` -- lifts the account's content
    /// restriction for this session.
    ///
    /// A 401 is ambiguous: it means either an incorrect PIN or an expired
    /// session. Resolve it once with `GET /api/v1/auth/me` and never replay
    /// the PIN. Only a confirmed expired session maps to `.unauthorized`; a
    /// valid session keeps the credential rejection so the screen reports the
    /// wrong PIN without signing out.
    public func overridePin(_ pin: String) async throws {
        let body = try encodeBody(PinOverrideBody(pin: pin))
        let request = try makeRequest(endpoint: .pinOverride, body: body)
        do {
            _ = try await perform(request, unauthorizedContext: .credentials)
        } catch let rejection as MarinerError {
            throw try await validatedCredentialRejection(rejection)
        }
    }

    /// `PUT /api/v1/me/profile` -- updates the viewer's display name while
    /// preserving the current avatar key.
    public func updateProfile(displayName: String, avatarKey: String?) async throws -> UserProfile {
        let body = try encodeBody(UpdateProfileBody(displayName: displayName, avatarKey: avatarKey))
        let request = try makeRequest(endpoint: .updateProfile, body: body)
        return try await send(request, as: UserProfile.self).value
    }

    /// `PUT /api/v1/me/password` -- changes the account password.
    ///
    /// The server answers 401 with the generic `unauthorized` code both for a
    /// wrong current password and for an expired bearer session, so an
    /// ambiguous 401 is resolved by validating the existing session with
    /// `GET /api/v1/auth/me`. Only a confirmed expired session maps to
    /// `.unauthorized`; a valid session keeps the credential rejection so the
    /// account screen reports the wrong password without signing out.
    public func changePassword(currentPassword: String, newPassword: String) async throws {
        let body = try encodeBody(
            ChangePasswordBody(currentPassword: currentPassword, newPassword: newPassword)
        )
        let request = try makeRequest(endpoint: .changePassword, body: body)
        do {
            _ = try await send(
                request,
                as: ChangePasswordResponse.self,
                unauthorizedContext: .credentials
            ).value
        } catch let rejection as MarinerError {
            throw try await validatedCredentialRejection(rejection)
        }
    }

    /// A credential endpoint 401 can mean a rejected credential or an expired
    /// session. Confirm the session with one `GET /api/v1/auth/me` call and
    /// propagate expiry, cancellation and validation failures unchanged.
    private func validatedCredentialRejection(
        _ rejection: MarinerError
    ) async throws -> MarinerError {
        guard case let .server(status, _, _) = rejection, status == 401 else {
            return rejection
        }
        _ = try await me()
        return rejection
    }

    /// `GET /api/v1/me/devices` -- the viewer's grouped client installations.
    public func devices() async throws -> [UserDevice] {
        let request = try makeRequest(endpoint: .devices)
        return try await send(request, as: [UserDevice].self).value
    }

    private struct RenameDeviceBody: Encodable {
        let name: String?
    }

    private struct MergeDeviceBody: Encodable {
        let targetId: String
    }

    /// `PATCH /api/v1/me/devices/{id}` -- rename (or clear the name of) a device.
    public func renameDevice(id: String, name: String?) async throws {
        let body = try encodeBody(RenameDeviceBody(name: name))
        let request = try makeRequest(endpoint: .renameDevice(id: id), body: body)
        _ = try await perform(request)
    }

    /// `POST /api/v1/me/devices/{id}/merge` -- merge this device into another.
    public func mergeDevice(id: String, targetId: String) async throws {
        let body = try encodeBody(MergeDeviceBody(targetId: targetId))
        let request = try makeRequest(endpoint: .mergeDevice(id: id), body: body)
        _ = try await perform(request)
    }

    /// `POST /api/v1/me/devices/{id}/revoke` -- revokes the device sessions.
    public func revokeDevice(id: String) async throws {
        let request = try makeRequest(endpoint: .revokeDevice(id: id))
        _ = try await perform(request)
    }

    private struct SmartPlaylistBody: Encodable {
        let name: String
        let rules: JSONValue?
        let sorts: [String]?
    }

    /// `GET /api/v1/smart-playlists` -- viewer's saved smart playlists.
    public func smartPlaylists() async throws -> [SmartPlaylist] {
        let request = try makeRequest(endpoint: .smartPlaylists)
        return try await send(request, as: [SmartPlaylist].self).value
    }

    /// `POST /api/v1/smart-playlists` -- create a saved smart playlist.
    public func createSmartPlaylist(
        name: String,
        rules: JSONValue?,
        sorts: [String]?
    ) async throws -> SmartPlaylist {
        let body = try encodeBody(SmartPlaylistBody(name: name, rules: rules, sorts: sorts))
        let request = try makeRequest(endpoint: .createSmartPlaylist, body: body)
        return try await send(request, as: SmartPlaylist.self).value
    }

    /// `PUT /api/v1/smart-playlists/{id}` -- replace a smart playlist.
    public func updateSmartPlaylist(
        id: String,
        name: String,
        rules: JSONValue?,
        sorts: [String]?
    ) async throws -> SmartPlaylist {
        let body = try encodeBody(SmartPlaylistBody(name: name, rules: rules, sorts: sorts))
        let request = try makeRequest(
            endpoint: .updateSmartPlaylist(id: id),
            body: body
        )
        return try await send(request, as: SmartPlaylist.self).value
    }

    /// `DELETE /api/v1/smart-playlists/{id}` -- delete a smart playlist.
    public func deleteSmartPlaylist(id: String) async throws {
        let request = try makeRequest(endpoint: .deleteSmartPlaylist(id: id))
        _ = try await perform(request)
    }

    /// `POST /api/v1/browse` with `scope: all` and `limit: 1` -- the live match
    /// count for a draft smart-playlist rule tree and sort list.
    public func smartPlaylistPreview(rules: JSONValue?, sorts: [String]) async throws -> Int {
        let body = try encodeBody(SmartPlaylistPreviewRequest(rules: rules, sorts: sorts))
        let request = try makeRequest(endpoint: .browse, body: body)
        return try await send(
            request,
            as: PaginatedLibraryEntries.self,
            maxBytes: MarinerResponseLimitPolicy.legacyDetailBytes,
            spillThreshold: MarinerResponseLimitPolicy.ordinaryBytes
        ).value.total
    }

    /// `GET /api/v1/smart-playlists/{id}/items` -- paginated playlist results.
    public func smartPlaylistItems(
        id: String,
        offset: Int = 0,
        limit: Int = 40
    ) async throws -> PaginatedLibraryEntries {
        let request = try makeRequest(
            endpoint: .smartPlaylistItems(id: id),
            queryItems: [
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
        )
        return try await send(
            request,
            as: PaginatedLibraryEntries.self,
            maxBytes: MarinerResponseLimitPolicy.legacyDetailBytes,
            spillThreshold: MarinerResponseLimitPolicy.ordinaryBytes
        ).value
    }

    /// `GET /api/v1/downloads` -- the viewer's prepared copies, newest first.
    public func downloads() async throws -> [DownloadItem] {
        let request = try makeRequest(endpoint: .downloads)
        return try await send(request, as: [DownloadItem].self).value
    }

    /// `GET /api/v1/items/{id}/download/options` -- tiers, codecs and original.
    public func downloadOptions(itemId: String) async throws -> DownloadOptions {
        let request = try makeRequest(endpoint: .downloadOptions(itemId: itemId))
        return try await send(request, as: DownloadOptions.self).value
    }

    private struct RequestDownloadBody: Encodable {
        let tier: String?
        let videoCodec: String?
        let subtitleTrackId: String?
        let hdr: Bool?
    }

    /// `POST /api/v1/items/{id}/download` -- enqueue a prepared copy. `hdr`
    /// requests the server 0.4.0 HDR/10-bit copy when available; false omits
    /// the field so older servers receive the original body and default to
    /// SDR tone mapping.
    public func requestDownload(
        itemId: String,
        tier: String? = nil,
        videoCodec: String? = nil,
        subtitleTrackId: String? = nil,
        hdr: Bool = false
    ) async throws -> DownloadItem {
        let body = try encodeBody(
            RequestDownloadBody(
                tier: tier,
                videoCodec: videoCodec,
                subtitleTrackId: subtitleTrackId,
                hdr: hdr ? true : nil
            )
        )
        let request = try makeRequest(
            endpoint: .requestDownload(itemId: itemId),
            body: body
        )
        return try await send(request, as: DownloadItem.self).value
    }

    /// `POST /api/v1/downloads/{id}/cancel` -- cancel an active preparation.
    public func cancelDownload(id: String) async throws -> DownloadItem {
        let request = try makeRequest(endpoint: .cancelDownload(id: id))
        return try await send(request, as: DownloadItem.self).value
    }

    /// `POST /api/v1/downloads/{id}/retry` -- retry a failed preparation.
    public func retryDownload(id: String) async throws -> DownloadItem {
        let request = try makeRequest(endpoint: .retryDownload(id: id))
        return try await send(request, as: DownloadItem.self).value
    }

    /// `DELETE /api/v1/downloads/{id}` -- remove the record and artifact.
    public func deleteDownload(id: String) async throws {
        let request = try makeRequest(endpoint: .deleteDownload(id: id))
        _ = try await perform(request)
    }
}
