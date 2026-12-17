import AVFoundation


/// Builds AVURLAsset instances with header options shared by solo, offline and
/// party playback.
public enum PlaybackAssetFactory {
    /// AVFoundation's documented-in-practice options key for adding headers to
    /// media requests (HLS playlists/segments and direct streams).
    private static let headerFieldsKey = "AVURLAssetHTTPHeaderFieldsKey"

    public static func makeAsset(url: URL, headers: [String: String]) -> AVURLAsset {
        let options: [String: Any] = headers.isEmpty ? [:] : [headerFieldsKey: headers]
        return AVURLAsset(url: url, options: options)
    }
}
