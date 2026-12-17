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
    /// restriction for this session. A wrong PIN returns 401 and must not be
    /// treated as session expiry, so it is mapped as a credentials error.
    public func overridePin(_ pin: String) async throws {
        let body = try encodeBody(PinOverrideBody(pin: pin))
        let request = try makeRequest(path: "api/v1/auth/pin-override", method: "POST", body: body)
        _ = try await perform(request, unauthorizedContext: .credentials)
    }

    /// `PUT /api/v1/me/profile` -- updates the viewer's display name while
    /// preserving the current avatar key.
    public func updateProfile(displayName: String, avatarKey: String?) async throws -> UserProfile {
        let body = try encodeBody(UpdateProfileBody(displayName: displayName, avatarKey: avatarKey))
        let request = try makeRequest(path: "api/v1/me/profile", method: "PUT", body: body)
        return try await send(request, as: UserProfile.self).value
    }

    /// `PUT /api/v1/me/password` -- changes the account password.
    public func changePassword(currentPassword: String, newPassword: String) async throws {
        let body = try encodeBody(
            ChangePasswordBody(currentPassword: currentPassword, newPassword: newPassword)
        )
        let request = try makeRequest(path: "api/v1/me/password", method: "PUT", body: body)
        _ = try await send(request, as: ChangePasswordResponse.self).value
    }

    /// `GET /api/v1/me/devices` -- the viewer's grouped client installations.
    public func devices() async throws -> [UserDevice] {
        let request = try makeRequest(path: "api/v1/me/devices")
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
        let request = try makeRequest(
            path: "api/v1/me/devices/\(pathComponent(id))",
            method: "PATCH",
            body: body
        )
        _ = try await perform(request)
    }

    /// `POST /api/v1/me/devices/{id}/merge` -- merge this device into another.
    public func mergeDevice(id: String, targetId: String) async throws {
        let body = try encodeBody(MergeDeviceBody(targetId: targetId))
        let request = try makeRequest(
            path: "api/v1/me/devices/\(pathComponent(id))/merge",
            method: "POST",
            body: body
        )
        _ = try await perform(request)
    }

    /// `POST /api/v1/me/devices/{id}/revoke` -- revokes the device sessions.
    public func revokeDevice(id: String) async throws {
        let request = try makeRequest(
            path: "api/v1/me/devices/\(pathComponent(id))/revoke",
            method: "POST"
        )
        _ = try await perform(request)
    }

    private struct SmartPlaylistBody: Encodable {
        let name: String
        let rules: JSONValue?
        let sorts: [String]?
    }

    /// `GET /api/v1/smart-playlists` -- viewer's saved smart playlists.
    public func smartPlaylists() async throws -> [SmartPlaylist] {
        let request = try makeRequest(path: "api/v1/smart-playlists")
        return try await send(request, as: [SmartPlaylist].self).value
    }

    /// `POST /api/v1/smart-playlists` -- create a saved smart playlist.
    public func createSmartPlaylist(
        name: String,
        rules: JSONValue?,
        sorts: [String]?
    ) async throws -> SmartPlaylist {
        let body = try encodeBody(SmartPlaylistBody(name: name, rules: rules, sorts: sorts))
        let request = try makeRequest(path: "api/v1/smart-playlists", method: "POST", body: body)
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
            path: "api/v1/smart-playlists/\(pathComponent(id))",
            method: "PUT",
            body: body
        )
        return try await send(request, as: SmartPlaylist.self).value
    }

    /// `DELETE /api/v1/smart-playlists/{id}` -- delete a smart playlist.
    public func deleteSmartPlaylist(id: String) async throws {
        let request = try makeRequest(
            path: "api/v1/smart-playlists/\(pathComponent(id))",
            method: "DELETE"
        )
        _ = try await perform(request)
    }

    /// `GET /api/v1/smart-playlists/{id}/items` -- paginated playlist results.
    public func smartPlaylistItems(
        id: String,
        offset: Int = 0,
        limit: Int = 40
    ) async throws -> PaginatedLibraryEntries {
        let request = try makeRequest(
            path: "api/v1/smart-playlists/\(pathComponent(id))/items",
            queryItems: [
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
        )
        return try await send(request, as: PaginatedLibraryEntries.self).value
    }

    /// `GET /api/v1/downloads` -- the viewer's prepared copies, newest first.
    public func downloads() async throws -> [DownloadItem] {
        let request = try makeRequest(path: "api/v1/downloads")
        return try await send(request, as: [DownloadItem].self).value
    }

    /// `GET /api/v1/items/{id}/download/options` -- tiers, codecs and original.
    public func downloadOptions(itemId: String) async throws -> DownloadOptions {
        let request = try makeRequest(path: "api/v1/items/\(pathComponent(itemId))/download/options")
        return try await send(request, as: DownloadOptions.self).value
    }

    private struct RequestDownloadBody: Encodable {
        let tier: String?
        let videoCodec: String?
        let subtitleTrackId: String?
    }

    /// `POST /api/v1/items/{id}/download` -- enqueue a prepared copy.
    public func requestDownload(
        itemId: String,
        tier: String? = nil,
        videoCodec: String? = nil,
        subtitleTrackId: String? = nil
    ) async throws -> DownloadItem {
        let body = try encodeBody(
            RequestDownloadBody(tier: tier, videoCodec: videoCodec, subtitleTrackId: subtitleTrackId)
        )
        let request = try makeRequest(
            path: "api/v1/items/\(pathComponent(itemId))/download",
            method: "POST",
            body: body
        )
        return try await send(request, as: DownloadItem.self).value
    }

    /// `POST /api/v1/downloads/{id}/cancel` -- cancel an active preparation.
    public func cancelDownload(id: String) async throws -> DownloadItem {
        let request = try makeRequest(
            path: "api/v1/downloads/\(pathComponent(id))/cancel",
            method: "POST"
        )
        return try await send(request, as: DownloadItem.self).value
    }

    /// `POST /api/v1/downloads/{id}/retry` -- retry a failed preparation.
    public func retryDownload(id: String) async throws -> DownloadItem {
        let request = try makeRequest(
            path: "api/v1/downloads/\(pathComponent(id))/retry",
            method: "POST"
        )
        return try await send(request, as: DownloadItem.self).value
    }

    /// `DELETE /api/v1/downloads/{id}` -- remove the record and artifact.
    public func deleteDownload(id: String) async throws {
        let request = try makeRequest(
            path: "api/v1/downloads/\(pathComponent(id))",
            method: "DELETE"
        )
        _ = try await perform(request)
    }
}
