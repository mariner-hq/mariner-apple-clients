import AppKit
import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

@Suite("MarinerMac packaged resources")
@MainActor
struct MacResourceTests {
    private static let supportedLocales = ["en", "fr", "de", "ar", "es", "pt"]

    @Test("hosted app bundle identity and macOS deployment metadata")
    func appBundleIdentity() throws {
        let bundle = Bundle.main
        #expect(bundle.bundleIdentifier == "com.marinerhq.marinermac")
        #expect(bundle.bundleIdentifier != "com.marinerhq.mariner")
        #expect(bundle.bundleURL.pathExtension == "app")

        let executableURL = try #require(bundle.executableURL)
        #expect(FileManager.default.isExecutableFile(atPath: executableURL.path))

        let info = try #require(bundle.infoDictionary)
        #expect(info["CFBundleDisplayName"] as? String == "Mariner")
        #expect(info["CFBundleName"] as? String == "Mariner")
        #expect(info["CFBundlePackageType"] as? String == "APPL")
        #expect(info["LSMinimumSystemVersion"] as? String == "15.0")
        #expect(info["NSPrincipalClass"] as? String == "NSApplication")
        #expect((info["CFBundleShortVersionString"] as? String)?.isEmpty == false)
        #expect((info["CFBundleVersion"] as? String)?.isEmpty == false)
        #expect(info["ITSAppUsesNonExemptEncryption"] as? Bool == false)
    }

    @Test("self-hosted HTTP transport policy and local network usage copy")
    func selfHostedHTTPPolicy() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let transport = try #require(info["NSAppTransportSecurity"] as? [String: Any])
        #expect(transport["NSAllowsArbitraryLoads"] as? Bool == true)

        let defaultPrompt = try #require(info["NSLocalNetworkUsageDescription"] as? String)
        #expect(!defaultPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        var localizedPrompts: [String: String] = [:]
        for locale in Self.supportedLocales {
            localizedPrompts[locale] = try localizedPrompt(for: locale)
        }
        #expect(localizedPrompts["en"] == defaultPrompt)
        for locale in Self.supportedLocales where locale != "en" {
            #expect(localizedPrompts[locale] != defaultPrompt)
        }
    }

    @Test("privacy manifest declares no tracking or collection and UserDefaults reason CA92.1")
    func privacyManifest() throws {
        let resources = try #require(Bundle.main.resourceURL)
        let url = resources.appendingPathComponent("PrivacyInfo.xcprivacy")
        let data = try Data(contentsOf: url)
        let manifest = try #require(
            try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any]
        )

        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect((manifest["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)

        let accessed = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let usesDefaults = accessed.contains { entry in
            guard entry["NSPrivacyAccessedAPIType"] as? String
                == "NSPrivacyAccessedAPICategoryUserDefaults"
            else { return false }
            let reasons = entry["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? []
            return reasons.contains("CA92.1")
        }
        #expect(usesDefaults)
    }

    @Test("Port Light asset loads from the app icon and image catalog")
    func portLightAsset() throws {
        let image = try #require(NSImage(named: "PortLight"))
        #expect(image.isValid)
        #expect(image.size.width > 0)
        #expect(image.size.height > 0)
    }

    @Test("hosted sandbox Keychain session round-trips under an isolated service")
    func isolatedKeychainRoundTrip() throws {
        let service = "com.marinerhq.marinermac.tests.\(UUID().uuidString)"
        #expect(service != "com.marinerhq.mariner")
        let persistence = KeychainSessionPersistence(service: service, account: "session")
        defer { persistence.clear() }

        #expect(persistence.load() == nil)

        let user = User(
            id: "test-user",
            username: "test-viewer",
            displayName: "Test Viewer",
            isAdmin: false,
            profile: UserProfile(id: "test-profile", displayName: "Test Viewer", kind: "standard")
        )
        let session = PersistedSession(
            serverURL: try #require(URL(string: "http://localhost:7797")),
            token: "test-session-token",
            deviceToken: "test-device-token",
            user: user
        )
        try persistence.save(session)
        let loaded = try #require(persistence.load())
        #expect(loaded == session)

        persistence.clear()
        #expect(persistence.load() == nil)
    }

    @Test("macOS app icon is packaged as a valid multi-representation icon")
    func appIcon() throws {
        let resources = try #require(Bundle.main.resourceURL)
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["CFBundleIconFile"] as? String == "AppIcon")
        #expect(info["CFBundleIconName"] as? String == "AppIcon")

        let iconURL = resources.appendingPathComponent("AppIcon.icns")
        #expect(FileManager.default.fileExists(atPath: iconURL.path))

        let icon = try #require(NSImage(contentsOf: iconURL))
        #expect(icon.isValid)
        let icnsSizes = icon.representations.map { representation in
            (representation.pixelsWide, representation.pixelsHigh)
        }
        for expected in [16, 32, 128, 256] {
            #expect(icnsSizes.contains { $0.0 >= expected && $0.1 >= expected })
        }

        let workspaceIcon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        #expect(workspaceIcon.isValid)
        let catalogSizes = workspaceIcon.representations.map { representation in
            (representation.pixelsWide, representation.pixelsHigh)
        }
        for expected in [512, 1024] {
            #expect(catalogSizes.contains { $0.0 >= expected && $0.1 >= expected })
        }
    }

    private func localizedPrompt(for locale: String) throws -> String {
        let resources = try #require(Bundle.main.resourceURL)
        let url = resources
            .appendingPathComponent("\(locale).lproj")
            .appendingPathComponent("InfoPlist.strings")
        let data = try Data(contentsOf: url)
        let strings = try #require(
            try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any]
        )
        let prompt = try #require(strings["NSLocalNetworkUsageDescription"] as? String)
        #expect(!prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        return prompt
    }
}

@Suite("MarinerMac hosted test launch isolation")
@MainActor
struct MacHostedLaunchIsolationTests {
    @Test("real hosted app launch uses an isolated in-memory session and inert scene")
    func realHostedLaunchIsolation() async throws {
        #expect(NSApplication.shared.isRunning)
        #expect(Bundle.main.bundleIdentifier == "com.marinerhq.marinermac")
        #expect(MacHostedTestIsolation.isActive)
        let launch = try #require(MacHostedTestIsolation.hostLaunch)
        #expect(launch.persistence is InMemorySessionPersistence)
        #expect(launch.persistence.load() == nil)
        #expect(launch.model.session.currentSession == nil)
        #expect(launch.model.session.downloads == nil)
        #expect(MacHostedTestIsolation.inertHostScenePrepared)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !MacHostedTestIsolation.inertHostSceneMounted && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(MacHostedTestIsolation.inertHostSceneMounted)
    }
}
