import os

/// Category loggers for non-sensitive diagnostics. Never interpolate tokens,
/// passwords, full private URLs, or item search queries.
public enum MarinerLog {
    public static let session = Logger(subsystem: "com.marinerhq.mariner", category: "session")
    public static let network = Logger(subsystem: "com.marinerhq.mariner", category: "network")
    public static let downloads = Logger(subsystem: "com.marinerhq.mariner", category: "downloads")
    public static let party = Logger(subsystem: "com.marinerhq.mariner", category: "party")
    public static let playback = Logger(subsystem: "com.marinerhq.mariner", category: "playback")
    public static let ui = Logger(subsystem: "com.marinerhq.mariner", category: "ui")
    public static let store = Logger(subsystem: "com.marinerhq.mariner", category: "store")
}
