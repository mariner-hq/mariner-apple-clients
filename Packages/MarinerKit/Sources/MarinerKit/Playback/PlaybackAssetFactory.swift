import AVFoundation

/// Builds AVURLAsset instances with header options shared by solo, offline and
/// party playback.
public enum PlaybackAssetFactory {
    /// Undocumented AVFoundation option. The initial URL is scoped by the
    /// playback service. AVFoundation controls redirects and HLS subrequests
    /// independently of our URLSession delegate.
    private static let headerFieldsKey = "AVURLAssetHTTPHeaderFieldsKey"

    public static func makeAsset(url: URL, headers: [String: String]) -> AVURLAsset {
        let options: [String: Any] = headers.isEmpty || !ServerScope.isWebURL(url)
            ? [:] : [headerFieldsKey: headers]
        return AVURLAsset(url: url, options: options)
    }
}
