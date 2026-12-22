import Foundation

/// Bounded receipt ceilings for non-streaming API responses.
///
/// These are provisional client receipt ceilings, not server or publisher
/// maximums. Ordinary JSON, theme and locale boot scripts, and text subtitle
/// bodies use the 16 MiB default and stay in memory. Four legacy listing
/// endpoints back five client operations (`GET /api/v1/home`,
/// `POST /api/v1/browse` for both `browse` and `smartPlaylistPreview`,
/// `GET /api/v1/search`, and `GET /api/v1/smart-playlists/{id}/items`) whose
/// v0.4.0 responses can carry full show -> seasons -> episodes trees. Those
/// operations keep bodies up to the ordinary 16 MiB ceiling in memory, spill
/// larger successful bodies to a protected temporary file, and accept up to
/// the provisional 128 MiB delivered-byte ceiling before mapping the complete
/// body for full-fidelity decoding. v0.4.3 servers return compact summaries on
/// those routes; older servers still preserve embedded legacy seasons for
/// callers. The legacy decode gate bounds concurrent spilled JSON decode work,
/// not model memory retained after callers receive results. Error statuses
/// keep the 64 KiB body cap for typed status mapping without accepting
/// arbitrary diagnostics. Artwork and trickplay sprite ceilings are preserved
/// for their dedicated transfer paths.
public enum MarinerResponseLimitPolicy {
    public static let ordinaryBytes = 16 * 1024 * 1024
    public static let legacyDetailBytes = 128 * 1024 * 1024
    public static let errorBodyBytes = 64 * 1024
    public static let artworkBytes = 10 * 1024 * 1024
    public static let spriteBytes = 32 * 1024 * 1024
}
