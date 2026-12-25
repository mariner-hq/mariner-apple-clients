import Foundation
import XCTest

private final class FixtureControlResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<[String: Any], Error>?

    func set(_ result: Result<[String: Any], Error>) {
        lock.lock()
        value = result
        lock.unlock()
    }

    func get() -> Result<[String: Any], Error>? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@MainActor
final class SessionUITests: XCTestCase {
    private let rejectedRequest = "The server couldn't accept those details. Check them and try again."
    func testViewerSession() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let port = try XCTUnwrap(env["MARINER_FIXTURE_PORT"].flatMap(UInt16.init))
        XCTAssertEqual(env["SIMULATOR_UDID"], try XCTUnwrap(env["MARINER_FIXTURE_DEVICE"]))
        let address = "http://127.0.0.1:\(port)"
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let connect = app.buttons["Connect"]
        requireElement(connect)
        XCTAssertFalse(connect.isEnabled)
        XCTAssertGreaterThanOrEqual(connect.frame.height, 44)
        capture("Sign in")
        // Single-line UIKit fields report potential clipping even with room
        // for the placeholder. Measure actual Dynamic Type growth on relaunch.
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait])

        let server = app.textFields["login.server"]
        let username = app.textFields["Your username"]
        let password = app.secureTextFields.firstMatch
        requireElement(server)
        requireElement(username)
        requireElement(password)
        let standardHeight = username.frame.height
        fillServer(server, address: address)
        username.tap()
        username.typeText("viewer")
        password.tap()
        password.typeText("demo")
        XCTAssertTrue(connect.isEnabled)
        password.typeText("\n")
        requireElement(app.staticTexts["invalid username or password"])
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        password.tap()
        password.typeText("demo123\n")

        let tabs = tabButtons(app)
        let homeTab = tabs["Home"].firstMatch
        requireElement(homeTab)
        dismissPasswordPromptIfPresent(in: app)
        ensureSelected(homeTab)
        requireElement(app.staticTexts["Your library is waiting"])
        requireElement(app.staticTexts["When the server owner adds a library, your media will show up here."])
        requireElement(app.staticTexts["Welcome back, Fixture Viewer"])
        // Relaunch before navigation so the system Save Password sheet cannot
        // intercept tab gestures. Only authenticated /auth/me returns this name.
        app.terminate()
        app.launch()
        requireHomeResume(in: app)
        let railResume = app.buttons["home.continueWatching.play.6"]
        requireElement(railResume)
        XCTAssertEqual(railResume.label, "Play Interstellar")
        // iPad exposes its floating tab items outside the phone's tab bar.
        let details = app.buttons["Details"]
        requireElement(details)
        capture("Home")
        details.tap()
        let genres = text(containing: "Science Fiction", in: app)
        let expectedMode = app.staticTexts["Direct play"]
        requireElement(genres)
        requireElement(expectedMode)
        XCTAssertLessThan(genres.frame.minY, app.buttons["Play Interstellar"].frame.minY)
        XCTAssertLessThan(expectedMode.frame.minY, app.buttons["Play Interstellar"].frame.minY)
        requireElement(app.buttons["Watch together"])
        requireElement(app.buttons["Download"])
        capture("Movie")
        let related = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        reveal(related, in: app)
        requireElement(app.staticTexts["More like this"])
        capture("Related Movies")
        related.tap()
        requireElement(app.buttons["Play Dune: Part Two"])
        app.navigationBars.buttons.firstMatch.tap()
        requireElement(app.staticTexts["More like this"])
        app.navigationBars.buttons.firstMatch.tap()
        requireElement(details)
        XCTAssertLessThan(tabs["Home"].firstMatch.frame.midX, tabs["Account"].firstMatch.frame.midX)
        select(tabs["Libraries"].firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cinema'")).firstMatch)
        capture("Libraries")
        try audit(app)
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(dune)
        dune.tap()
        requireElement(app.buttons["Play Dune: Part Two"])
        app.navigationBars.buttons.firstMatch.tap()
        requireElement(dune)
        select(tabs["More"].firstMatch)
        requireElement(app.buttons["Downloads"])
        capture("More")
        app.buttons["Search"].tap()
        requireElement(app.searchFields.firstMatch)
        requireElement(dune)
        capture("Search")
        let query = app.searchFields.firstMatch
        query.tap()
        query.typeText("orbit\n")
        let show = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Far Orbit'")).firstMatch
        requireElement(show)
        show.tap()
        let season = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Season 1'")).firstMatch
        requireElement(season)
        capture("Show")
        season.tap()
        requireElement(app.buttons["Play First Light"])
        capture("Season")
        select(tabs["Account"].firstMatch)
        requireElement(app.staticTexts["Restored Viewer"])
        capture("Account")

        // Returning viewer cold launches offline: the server preference read
        // is unknown, not first-run, so no blocking tour may appear. The cached
        // shell, Help replay and Downloads stay reachable without network.
        _ = try fixtureControl("/control/offline", body: ["offline": true])
        app.terminate()
        app.launch()
        let offlineTabs = tabButtons(app)
        waitForElement(app.staticTexts["Restored Viewer"])
        XCTAssertFalse(text(containing: "Quick tour", in: app).exists)
        XCTAssertFalse(app.staticTexts["Welcome to Mariner"].exists)
        XCTAssertFalse(app.buttons["Skip tour"].exists)
        capture("Offline Account")
        let offlineHelp = app.buttons["Help"]
        reveal(offlineHelp, in: app, maxSwipes: 24)
        offlineHelp.tap()
        waitForElement(text(containing: "Quick tour", in: app))
        waitForElement(app.staticTexts["Welcome to Mariner"])
        let replaySkip = app.buttons["Skip tour"]
        waitForElement(replaySkip)
        replaySkip.tap()
        waitUntil(5) { !text(containing: "Quick tour", in: app).exists }
        XCTAssertEqual(fixtureInt(try fixtureControl(), "write_requests"), 0)
        tapTab(offlineTabs["Home"].firstMatch)
        waitForElement(text(containing: "Could not load your home", in: app))
        XCTAssertFalse(text(containing: "Quick tour", in: app).exists)
        capture("Offline Home")
        tapTab(offlineTabs["More"].firstMatch)
        let offlineDownloads = app.buttons["Downloads"]
        waitForElement(offlineDownloads)
        offlineDownloads.tap()
        waitForElement(text(containing: "Couldn't load your downloads.", in: app))
        let offlineDownloadsRetry = app.buttons["Try again"]
        waitForElement(offlineDownloadsRetry)
        XCTAssertTrue(offlineDownloadsRetry.isHittable)
        XCTAssertFalse(text(containing: "Quick tour", in: app).exists)
        capture("Offline Downloads")
        app.terminate()
        _ = try fixtureControl("/control/offline", body: ["offline": false])

        // Genuine first run with a deterministic failed write: the final CTA
        // stays interactive, no local completion is claimed, and the retry can
        // wait behind a releasable delayed write while Skip still dismisses.
        _ = try fixtureControl(
            "/control/onboarding",
            body: [
                "tour_completed": false,
                "write_mode": "fail",
                "reset_writes": true,
            ]
        )
        app.launch()
        waitForElement(text(containing: "Quick tour", in: app))
        waitForElement(app.staticTexts["Welcome to Mariner"])
        for step in 2...5 {
            let next = app.buttons["Next"]
            waitForElement(next)
            next.tap()
            waitForElement(app.staticTexts["\(step) of 5"])
        }
        waitForElement(app.staticTexts["Make it yours"])
        let done = app.buttons["Got it"]
        waitForElement(done)
        done.tap()
        let saveError = text(containing: "Couldn't save your progress. Try again.", in: app)
        waitForElement(saveError)
        try waitForFixtureControl { self.fixtureWriteResults($0) == [500] }
        XCTAssertFalse(fixtureBool(try fixtureControl(), "tour_completed"))
        let skipTour = app.buttons["Skip tour"]
        XCTAssertTrue(skipTour.exists && skipTour.isHittable && skipTour.isEnabled)
        XCTAssertFalse(done.exists)
        let tryAgain = app.buttons["Try again"]
        XCTAssertTrue(tryAgain.exists && tryAgain.isHittable && tryAgain.isEnabled)
        capture("Tour Save Failed")
        _ = try fixtureControl(
            "/control/onboarding",
            body: ["write_mode": "delay", "write_result": "ok"]
        )
        tryAgain.tap()
        try waitForFixtureControl { self.fixtureBool($0, "write_in_flight") }
        waitForElement(app.staticTexts["Saving your progress..."])
        XCTAssertTrue(skipTour.exists && skipTour.isHittable && skipTour.isEnabled)
        XCTAssertFalse(done.exists)
        XCTAssertFalse(tryAgain.exists)
        XCTAssertFalse(saveError.exists)
        XCTAssertTrue(text(containing: "Quick tour", in: app).exists)
        XCTAssertFalse(fixtureBool(try fixtureControl(), "tour_completed"))
        capture("Tour Save Pending")
        skipTour.tap()
        waitUntil(5) { !text(containing: "Quick tour", in: app).exists }
        XCTAssertFalse(fixtureBool(try fixtureControl(), "tour_completed"))
        _ = try fixtureControl("/control/release_write", body: [:])
        try waitForFixtureControl {
            self.fixtureWriteResults($0) == [500, 200]
                && self.fixtureBool($0, "tour_completed")
        }
        tapTab(tabButtons(app)["Account"].firstMatch)
        waitForElement(app.staticTexts["Restored Viewer"])

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"]
        app.launch()
        requireElement(app.staticTexts["Restored Viewer"])
        requireElement(tabs["الحساب"].firstMatch)
        XCTAssertTrue(tabs["الحساب"].firstMatch.isSelected)
        XCTAssertGreaterThan(tabs["الرئيسية"].firstMatch.frame.midX, tabs["الحساب"].firstMatch.frame.midX)
        select(tabs["الرئيسية"].firstMatch)
        requireHomeResume(in: app, label: "تشغيل Interstellar")
        capture("Arabic Home")
        select(tabs["المكتبات"].firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cinema'")).firstMatch)
        try audit(app)
        select(tabs["الحساب"].firstMatch)
        let signOut = app.buttons["account.requestSignOut"]
        reveal(signOut, in: app, maxSwipes: 10)
        XCTAssertEqual(signOut.label, "تسجيل الخروج")
        XCTAssertTrue(signOut.isHittable)
        signOut.tap()
        let arabicConfirmTitle = text(containing: "تسجيل الخروج من هذا الحساب؟", in: app)
        requireElement(arabicConfirmTitle)
        requireElement(text(containing: "تبقى التنزيلات المحفوظة على هذا الجهاز", in: app))
        requireElement(text(containing: "يمكنك الوصول إليها مجددًا عند تسجيل الدخول", in: app))
        requireElement(text(containing: "بالحساب نفسه على هذا الخادم فقط", in: app))
        requireSignOutAction("تسجيل الخروج", in: app)
        cancelConfirmation("إلغاء", in: app)
        XCTAssertTrue(waitUntilGone(arabicConfirmTitle, timeout: 5))
        XCTAssertTrue(app.staticTexts["Restored Viewer"].exists)
        XCTAssertFalse(app.buttons["اتصال"].exists)
        reveal(signOut, in: app, maxSwipes: 10)
        signOut.tap()
        requireElement(arabicConfirmTitle)
        requireSignOutAction("تسجيل الخروج", in: app)?.tap()
        requireElement(app.buttons["اتصال"])
        app.terminate()
        app.launchArguments = [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"
        ]
        app.launch()
        requireElement(connect)
        requireElement(username)
        XCTAssertGreaterThan(username.frame.height, standardHeight)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertEqual(server.value as? String, address)
    }

    func testErrorRecovery() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        let fields = requireLoginFields(in: app)
        fillServer(fields.server, address: context.address)
        fields.username.tap()
        fields.username.typeText("recovery")
        fields.password.tap()
        fields.password.typeText("wrongpass\n")
        requireElement(app.staticTexts["invalid username or password"])
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertEqual(fields.server.value as? String, context.address)
        XCTAssertEqual(fields.username.value as? String, "recovery")
        capture("Sign In Error")

        fields.password.tap()
        fields.password.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "wrongpass".count))
        fields.password.typeText("recover123\n")
        requireElement(tabButtons(app)["Home"].firstMatch)
        capture("Recovery Signed In")

        app.terminate()
        app.launch()
        let homeTab = tabButtons(app)["Home"].firstMatch
        requireElement(homeTab)
        ensureSelected(homeTab)
        requireHomeResume(in: app)
        select(tabButtons(app)["Libraries"].firstMatch)
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(dune)
        dune.tap()
        requireElement(app.staticTexts["Could not load this title"])
        requireElement(app.staticTexts[rejectedRequest])
        capture("Title Error")
        let retry = app.buttons["Try again"]
        requireElement(retry)
        retry.tap()
        requireElement(app.buttons["Play Dune: Part Two"])
        requireElement(app.staticTexts["Crew"])
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Zoe Director, Director'")).firstMatch)
        requireElement(app.staticTexts["Direct play"])
        XCTAssertFalse(app.staticTexts["Playback"].exists)
        requireElement(text(containing: "H264", in: app))
        requireElement(text(containing: "AAC", in: app))
        XCTAssertFalse(app.staticTexts["Request failed with status 404."].exists)
        capture("Title Recovered")
        signOutAndVerify(app: app, context: context)
    }

    func testSignInRotationPreservesInputAndKeyboard() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launchEnglish(app)
        let fields = requireLoginFields(in: app)
        fillServer(fields.server, address: context.address)
        fields.username.tap()
        fields.username.typeText("rotator")
        fields.password.tap()
        fields.password.typeText("rotate123")
        XCTAssertEqual(fields.server.value as? String, context.address)
        XCTAssertEqual(fields.username.value as? String, "rotator")
        XCTAssertTrue(app.keyboards.firstMatch.exists)

        rotate(app, to: .landscapeLeft)
        XCTAssertEqual(fields.server.value as? String, context.address)
        XCTAssertEqual(fields.username.value as? String, "rotator")
        // The keyboard can finish rotating after the window reaches landscape.
        XCTAssertTrue(waitForHittable(fields.password, timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        capture("Sign In Landscape")

        rotate(app, to: .portrait)
        XCTAssertEqual(fields.server.value as? String, context.address)
        XCTAssertEqual(fields.username.value as? String, "rotator")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        capture("Sign In Portrait Restored")

        fields.password.typeText("\n")
        requireElement(tabButtons(app)["Home"].firstMatch)

        app.terminate()
        app.launch()
        let homeTab = tabButtons(app)["Home"].firstMatch
        requireElement(homeTab)
        ensureSelected(homeTab)
        requireHomeResume(in: app)
        signOutAndVerify(app: app, context: context)
    }

    func testPopulatedRotationPreservesNavigation() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launchEnglish(app)
        let fields = requireLoginFields(in: app)
        fillServer(fields.server, address: context.address)
        fields.username.tap()
        fields.username.typeText("navigator")
        fields.password.tap()
        fields.password.typeText("navigate123\n")
        requireElement(tabButtons(app)["Home"].firstMatch)

        app.terminate()
        app.launch()
        let homeTab = tabButtons(app)["Home"].firstMatch
        requireElement(homeTab)
        ensureSelected(homeTab)
        requireHomeResume(in: app)
        let tabs = tabButtons(app)
        select(tabs["Libraries"].firstMatch)
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(dune)
        capture("Libraries Populated")
        dune.tap()
        requireElement(app.buttons["Play Dune: Part Two"])
        capture("Movie Before Rotation")

        rotate(app, to: .landscapeLeft)
        XCTAssertTrue(tabButtons(app)["Libraries"].firstMatch.isSelected)
        XCTAssertTrue(app.buttons["Play Dune: Part Two"].isHittable)
        XCTAssertTrue(app.buttons["Download"].isHittable)
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.exists)
        capture("Movie Landscape")

        rotate(app, to: .portrait)
        XCTAssertTrue(tabButtons(app)["Libraries"].firstMatch.isSelected)
        requireElement(app.buttons["Play Dune: Part Two"])
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.exists)
        capture("Movie Portrait Restored")

        app.navigationBars.buttons.firstMatch.tap()
        requireElement(dune)
        XCTAssertTrue(tabButtons(app)["Libraries"].firstMatch.isSelected)
        capture("Libraries Restored")
        signOutAndVerify(app: app, context: context)
    }

    func testLibraryCoverOpensImmediatelyUnderSlowResponse() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        signIn(app, context: context, username: "library", password: "library123")
        requireElement(tabButtons(app)["Home"].firstMatch)

        app.terminate()
        app.launch()
        let tabs = tabButtons(app)
        let libraries = tabs["Libraries"].firstMatch
        requireElement(libraries)
        select(libraries)
        let cover = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cinema'")).firstMatch
        requireElement(cover)
        XCTAssertTrue(cover.isHittable)
        let loading = text(containing: "Loading Cinema", in: app)
        // Tap the blank artwork area above the title copy, not the default center.
        let coverTap = cover.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.38))
        let clock = ContinuousClock()
        let started = clock.now
        coverTap.tap()
        XCTAssertTrue(
            waitUntilExists(loading, timeout: 4),
            "one coordinate tap should reveal the pushed loading destination while browse is held"
        )
        let elapsed = started.duration(to: clock.now)
        let elapsedSeconds = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000
        // Upper bound: includes XCUITest tap delivery, idle waits and 1s polling.
        print(String(
            format: "[ui-timing] library cover coordinate tap through XCTest wait to loading label: %.3f s (upper bound)",
            elapsedSeconds
        ))
        XCTAssertTrue(waitUntilExists(app.navigationBars["Cinema"], timeout: 2))
        let back = app.navigationBars.buttons.firstMatch
        requireElement(back)
        capture("Library Loading")

        back.tap()
        XCTAssertTrue(waitUntilGone(loading, timeout: 4))
        requireElement(cover)
        XCTAssertTrue(libraries.isSelected)
        XCTAssertFalse(app.navigationBars["Cinema"].exists)
        signOutAndVerify(app: app, context: context)
    }

    func testActivityPaginationFailureAndRetry() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        let fields = requireLoginFields(in: app)
        fillServer(fields.server, address: context.address)
        fields.username.tap()
        fields.username.typeText("activity")
        fields.password.tap()
        fields.password.typeText("activity123\n")
        requireElement(tabButtons(app)["Home"].firstMatch)

        app.terminate()
        app.launch()
        let homeTab = tabButtons(app)["Home"].firstMatch
        requireElement(homeTab)
        ensureSelected(homeTab)
        requireHomeResume(in: app)
        select(tabButtons(app)["More"].firstMatch)
        let activity = app.buttons["Activity"]
        reveal(activity, in: app)
        activity.tap()
        requireElement(text(containing: "Playback First Light", in: app))
        capture("Activity Loaded")

        let loadMore = app.buttons["Load more"]
        XCTAssertFalse(loadMore.exists)
        reveal(loadMore, in: app, maxSwipes: 30)
        requireElement(app.staticTexts[rejectedRequest])
        XCTAssertFalse(app.buttons["Try again"].exists)
        requireElement(text(containing: "Library Scan 50", in: app))
        capture("Activity Pagination Error")

        loadMore.tap()
        requireElement(text(containing: "Playback Last Beacon", in: app))
        XCTAssertFalse(app.staticTexts[rejectedRequest].exists)
        XCTAssertFalse(app.buttons["Try again"].exists)
        XCTAssertFalse(app.buttons["Load more"].exists)
        requireElement(text(containing: "Library Scan 50", in: app))
        capture("Activity Pagination Recovered")
        signOutAndVerify(app: app, context: context)
    }

    func testDirectPlaybackAndRotation() throws {
        try exercisePlayback(username: "cinema", mode: "Direct play")
    }

    func testAdaptivePlaybackAndRotation() throws {
        try exercisePlayback(username: "adaptive", mode: "Adaptive stream")
    }

    private func exercisePlayback(username: String, mode: String) throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launchEnglish(app)
        signIn(app, context: context, username: username, password: username + "123")
        let home = tabButtons(app)["Home"].firstMatch
        requireElement(home)
        ensureSelected(home)
        requireHomeResume(in: app)
        app.terminate()
        app.launch()
        let launch = requireHomeResume(in: app)
        launch.tap()
        if username == "cinema" {
            let retry = app.buttons["Try again"]
            requireElement(retry)
            XCTAssertTrue(app.buttons["Close player"].isHittable)
            XCTAssertFalse(app.sliders["Seek"].exists)
            capture("Player Preparation Failed")
            retry.tap()
        }
        let pause = app.buttons["Pause"]
        // Initial AVFoundation configuration can outlast an ordinary UI
        // transition, especially for the first HLS asset on a fresh device.
        XCTAssertTrue(waitUntilExists(pause, timeout: 30))
        pause.tap()
        requireElement(app.staticTexts["Playback mode: \(mode)"])
        requireElement(app.staticTexts["1:00"])
        let forward = app.buttons["Go forward 10 seconds"]
        requireElement(forward)
        forward.tap()
        let sought = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:1[0-9]'")).firstMatch
        requireElement(sought)
        let pausedTime = sought.label
        let playerName = username == "cinema" ? "Direct Player" : "Adaptive Player"
        capture("\(playerName) Paused")
        rotate(app, to: .landscapeLeft)
        requireElement(app.staticTexts[pausedTime])
        XCTAssertFalse(pause.exists)
        XCTAssertTrue(app.buttons["Playback settings"].isHittable)
        XCTAssertTrue(app.buttons["Close player"].isHittable)
        XCTAssertTrue(app.sliders["Seek"].isHittable)
        capture("\(playerName) Landscape")
        rotate(app, to: .portrait)
        requireElement(app.staticTexts[pausedTime])
        XCTAssertFalse(pause.exists)

        let minimize = app.buttons["Minimize player"]
        requireElement(minimize)
        XCTAssertTrue(minimize.isHittable)
        minimize.tap()
        let expand = app.buttons["Expand player, Interstellar"]
        requireElement(expand)
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: pausedTime)
        XCTAssertFalse(app.buttons["Playback settings"].exists)
        XCTAssertFalse(app.sliders["Seek"].exists)
        capture("\(playerName) Minimized")

        select(tabButtons(app)["Libraries"].firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cinema'")).firstMatch)
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: pausedTime)
        select(tabButtons(app)["More"].firstMatch)
        requireElement(app.buttons["Downloads"])
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: pausedTime)
        select(tabButtons(app)["Home"].firstMatch)
        requireElement(launch)
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: pausedTime)

        var expandedTime = pausedTime
        if username == "cinema" {
            let play = app.buttons["Play"]
            requireElement(play)
            XCTAssertTrue(play.isEnabled && play.isHittable)
            play.tap()
            let miniPause = app.buttons["Pause"]
            XCTAssertTrue(waitUntilExists(miniPause, timeout: 5))
            miniPause.tap()
            XCTAssertTrue(waitUntilExists(app.buttons["Play"], timeout: 5))
            let beforeSkip = try XCTUnwrap(miniPlayerTimeline(in: app, title: "Interstellar"))
            let forwardAgain = app.buttons["Go forward 10 seconds"]
            requireElement(forwardAgain)
            XCTAssertTrue(forwardAgain.isEnabled && forwardAgain.isHittable)
            forwardAgain.tap()
            waitUntil(5) {
                miniPlayerTimeline(in: app, title: "Interstellar") != beforeSkip
            }
            let current = try XCTUnwrap(miniPlayerCurrentTime(in: app, title: "Interstellar"))
            XCTAssertNotEqual(current, pausedTime)
            expandedTime = current
        }

        expand.tap()
        requireElement(app.buttons["Playback settings"])
        requireElement(app.staticTexts["Playback mode: \(mode)"])
        requireElement(app.staticTexts[expandedTime])
        XCTAssertFalse(app.buttons["Expand player, Interstellar"].exists)
        XCTAssertTrue(app.sliders["Seek"].isHittable)
        XCTAssertTrue(app.buttons["Close player"].isHittable)

        if username == "cinema" {
            let minimizeAgain = app.buttons["Minimize player"]
            requireElement(minimizeAgain)
            minimizeAgain.tap()
            requireElement(app.buttons["Expand player, Interstellar"])
            let replace = requireHomeResume(in: app)
            XCTAssertTrue(replace.isHittable)
            replace.tap()
            let replacementPause = app.buttons["Pause"]
            XCTAssertTrue(waitUntilExists(replacementPause, timeout: 30))
            replacementPause.tap()
            requireElement(app.staticTexts["Playback mode: Direct play"])
            requireElement(app.staticTexts["1:00"])
            XCTAssertFalse(app.buttons["Expand player, Interstellar"].exists)
            XCTAssertTrue(app.buttons["Playback settings"].isHittable)
            XCTAssertTrue(app.buttons["Close player"].isHittable)
            let replacementForward = app.buttons["Go forward 10 seconds"]
            requireElement(replacementForward)
            replacementForward.tap()
            requireElement(app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:1[0-9]'")).firstMatch)
            capture("Direct Player Replaced")

            let minimizeReplacement = app.buttons["Minimize player"]
            requireElement(minimizeReplacement)
            minimizeReplacement.tap()
            requireElement(app.buttons["Expand player, Interstellar"])
            let accountTab = tabButtons(app)["Account"].firstMatch
            requireElement(accountTab)
            XCTAssertTrue(accountTab.isHittable)
            accountTab.tap()
            requireElement(app.staticTexts["Your session is no longer valid. Sign in again."])
            XCTAssertFalse(app.tabBars.firstMatch.exists)
            XCTAssertFalse(app.buttons["Expand player, Interstellar"].exists)
            XCTAssertFalse(app.buttons["Close player"].exists)
            let expiredFields = requireLoginFields(in: app)
            XCTAssertEqual(expiredFields.server.value as? String, context.address)
            capture("Mini Player Expired")

            signIn(app, context: context, username: username, password: username + "123")
            let resumedHome = tabButtons(app)["Home"].firstMatch
            requireElement(resumedHome)
            ensureSelected(resumedHome)
            requireHomeResume(in: app)
            signOutAndVerify(app: app, context: context)
        } else {
            let minimizeForSignOut = app.buttons["Minimize player"]
            requireElement(minimizeForSignOut)
            minimizeForSignOut.tap()
            requireElement(app.buttons["Expand player, Interstellar"])
            signOutAndVerify(app: app, context: context)
        }
    }

    func testPasswordChangeRejectionRetainsSession() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        signIn(app, context: context, username: "password", password: "original123")
        requireElement(tabButtons(app)["Home"].firstMatch)

        app.terminate()
        app.launch()
        let tabs = tabButtons(app)
        requireElement(tabs["Home"].firstMatch)
        ensureSelected(tabs["Home"].firstMatch)
        requireHomeResume(in: app)
        select(tabs["Account"].firstMatch)
        requireElement(app.staticTexts["Restored Password Viewer"])

        let current = app.secureTextFields["Current password"]
        let next = app.secureTextFields["New password"]
        reveal(current, in: app, maxSwipes: 24)
        current.tap()
        dismissStrongPasswordOffer(in: app)
        current.typeText("wrongcurrent123")
        XCTAssertEqual((current.value as? String)?.count, "wrongcurrent123".count)
        current.typeText("\n")
        reveal(next, in: app, maxSwipes: 6)
        next.tap()
        dismissStrongPasswordOffer(in: app)
        next.typeText("replacement123")
        XCTAssertEqual((next.value as? String)?.count, "replacement123".count)
        next.typeText("\n")
        let change = app.buttons["Change password"]
        reveal(change, in: app, maxSwipes: 8)
        change.tap()

        requireElement(app.staticTexts["invalid username or password"])
        requireElement(tabs["Account"].firstMatch)
        XCTAssertTrue(tabs["Account"].firstMatch.isSelected)
        XCTAssertFalse(app.buttons["Connect"].exists)
        capture("Password Rejected")

        app.terminate()
        app.launch()
        let restoredTabs = tabButtons(app)
        requireElement(restoredTabs["Account"].firstMatch)
        select(restoredTabs["Account"].firstMatch)
        requireElement(app.staticTexts["Restored Password Viewer"])
        capture("Password Session Retained")
        signOutAndVerify(app: app, context: context)
    }

    func testRestoreExpiryAllowsAnotherAccount() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        signIn(app, context: context, username: "expiring", password: "expire123")
        let tabs = tabButtons(app)
        requireElement(tabs["Home"].firstMatch)
        select(tabs["Account"].firstMatch)
        requireElement(app.staticTexts["Expiring Viewer"])
        requireElement(app.staticTexts["@expiring"])
        capture("Expiring Account Signed In")

        app.terminate()
        app.launch()
        requireElement(app.staticTexts["Your session is no longer valid. Sign in again."])
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        let fields = requireLoginFields(in: app)
        XCTAssertEqual(fields.server.value as? String, context.address)
        capture("Session Expired")

        fields.username.tap()
        fields.username.typeText("successor")
        fields.password.tap()
        fields.password.typeText("success123\n")
        dismissPasswordPromptIfPresent(in: app)
        let nextTabs = tabButtons(app)
        requireElement(nextTabs["Home"].firstMatch)
        select(nextTabs["Account"].firstMatch)
        requireElement(app.staticTexts["Second Viewer"])
        requireElement(app.staticTexts["@successor"])
        XCTAssertFalse(app.staticTexts["Expiring Viewer"].exists)
        XCTAssertFalse(app.staticTexts["@expiring"].exists)
        capture("Second Account Signed In")

        app.terminate()
        app.launch()
        let restoredTabs = tabButtons(app)
        requireElement(restoredTabs["Home"].firstMatch)
        ensureSelected(restoredTabs["Home"].firstMatch)
        requireHomeResume(in: app)
        select(restoredTabs["Account"].firstMatch)
        requireElement(app.staticTexts["Restored Second Viewer"])
        requireElement(app.staticTexts["@successor"])
        XCTAssertFalse(app.staticTexts["Expiring Viewer"].exists)
        capture("Second Account Restored")
        signOutAndVerify(app: app, context: context)
    }

    func testThemeEngineDisabledAndLightOverride() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        signIn(app, context: context, username: "unthemed", password: "unthemed123")
        var tabs = tabButtons(app)
        requireElement(tabs["Home"].firstMatch)
        select(tabs["Account"].firstMatch)
        requireElement(app.staticTexts["Disabled Theme Viewer"])
        XCTAssertFalse(app.staticTexts["Appearance"].exists)
        XCTAssertFalse(app.buttons["Server default"].exists)
        XCTAssertFalse(app.buttons["Mariner Light"].exists)
        capture("Theme Engine Disabled")

        app.terminate()
        app.launch()
        tabs = tabButtons(app)
        requireElement(tabs["Account"].firstMatch)
        select(tabs["Account"].firstMatch)
        requireElement(app.staticTexts["Restored Disabled Theme Viewer"])
        XCTAssertFalse(app.staticTexts["Appearance"].exists)
        XCTAssertFalse(app.buttons["Server default"].exists)
        signOutAndVerify(app: app, context: context)

        signIn(app, context: context, username: "themer", password: "themer123")
        tabs = tabButtons(app)
        requireElement(tabs["Home"].firstMatch)
        select(tabs["Account"].firstMatch)
        requireElement(app.staticTexts["Theme Viewer"])
        requireElement(app.buttons["Server default, selected"])
        let light = app.buttons["Mariner Light"]
        requireElement(light)
        reveal(light, in: app, maxSwipes: 20)
        capture("Theme Picker")
        light.tap()
        requireElement(app.buttons["Mariner Light, selected"])
        XCTAssertFalse(app.buttons["Server default, selected"].exists)
        capture("Light Theme Selected")

        app.terminate()
        app.launch()
        tabs = tabButtons(app)
        requireElement(tabs["Account"].firstMatch)
        select(tabs["Account"].firstMatch)
        requireElement(app.staticTexts["Restored Theme Viewer"])
        requireElement(app.buttons["Mariner Light, selected"])
        XCTAssertFalse(app.buttons["Server default, selected"].exists)
        capture("Light Theme Restored")
        signOutAndVerify(app: app, context: context)
    }

    func testFavoritesGenresAndPeopleDirectory() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "discovery", password: "discovery123")
        select(tabButtons(app)["More"].firstMatch)
        let favorites = app.buttons["Favorites"]
        reveal(favorites, in: app)
        favorites.tap()
        let interstellar = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Interstellar'")).firstMatch
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(interstellar)
        requireElement(dune)
        capture("Favorites")
        let sort = app.buttons["Sort titles"]
        requireElement(sort)
        sort.tap()
        let primaryField = app.buttons["Sort by"]
        requireElement(primaryField)
        primaryField.tap()
        let titleField = app.buttons["Title"]
        requireElement(titleField)
        titleField.tap()
        let descending = app.buttons["Descending"]
        requireElement(descending)
        descending.tap()
        requireElement(app.buttons["Ascending"])
        let applySort = app.buttons["Apply"]
        reveal(applySort, in: app, maxSwipes: 16)
        applySort.tap()
        waitUntil { dune.exists && interstellar.exists && dune.frame.minX < interstellar.frame.minX }
        capture("Favorites Sorted")
        app.navigationBars.buttons.firstMatch.tap()
        let genres = app.buttons["Genres"]
        reveal(genres, in: app)
        genres.tap()
        let scienceFiction = app.buttons["Science Fiction, 2 titles"]
        requireElement(scienceFiction)
        capture("Genres")
        scienceFiction.tap()
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Interstellar'")).firstMatch)
        requireElement(text(containing: "2 items", in: app))
        capture("Genre Browse")
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        let people = app.buttons["People"]
        requireElement(people)
        reveal(people, in: app, maxSwipes: 20)
        people.tap()
        requireElement(text(containing: "3 people", in: app))
        let actors = app.buttons["Actors"]
        let directors = app.buttons["Directors"]
        let allRoles = app.buttons["All roles"]
        requireElement(actors)
        requireElement(directors)
        requireElement(allRoles)
        actors.tap()
        requireElement(text(containing: "2 people", in: app))
        directors.tap()
        requireElement(text(containing: "3 people", in: app))
        actors.tap()
        requireElement(text(containing: "1 person", in: app))
        allRoles.tap()
        requireElement(text(containing: "3 people", in: app))
        let sortMenu = app.buttons["Sort"]
        requireElement(sortMenu)
        sortMenu.tap()
        let nameAsc = app.buttons["Name A-Z"]
        requireElement(nameAsc)
        nameAsc.tap()
        let zoe = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Zoe Director'")).firstMatch
        let ben = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Ben Actor'")).firstMatch
        waitUntil { ben.exists && zoe.exists && ben.frame.minY <= zoe.frame.minY }
        guard let listToggle = requireUniqueHittableButton("List", in: app) else { return }
        capture("People Grid")
        listToggle.tap()
        guard requireUniqueHittableButton("Grid", in: app) != nil else { return }
        requireElement(text(containing: "Zoe Director", in: app))
        capture("People List")
        signOutAndVerify(app: app, context: context)
    }

    func testPersonDetailCreditsToolbarAndFilteredEmpty() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "credits", password: "credits123")
        select(tabButtons(app)["More"].firstMatch)
        let people = app.buttons["People"]
        reveal(people, in: app, maxSwipes: 20)
        people.tap()
        let person = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Zoe Director'")).firstMatch
        requireElement(person)
        person.tap()
        requireElement(app.staticTexts["Zoe Director"])
        requireElement(app.staticTexts["5 credits"])
        requireElement(app.staticTexts["Credits"])
        let filters = app.buttons["Filters"]
        let sort = app.buttons["Sort titles"]
        requireElement(filters)
        guard let listToggle = requireUniqueHittableButton("List", in: app) else { return }
        requireElement(sort)
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        let interstellar = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Interstellar'")).firstMatch
        requireElement(dune)
        requireElement(interstellar)
        listToggle.tap()
        guard let gridToggle = requireUniqueHittableButton("Grid", in: app) else { return }
        capture("Person Credits List")
        gridToggle.tap()
        guard requireUniqueHittableButton("List", in: app) != nil else { return }
        sort.tap()
        let titleDesc = app.buttons["Title Z-A"]
        requireElement(titleDesc)
        titleDesc.tap()
        waitUntil { dune.exists && interstellar.exists && interstellar.frame.minX < dune.frame.minX }
        filters.tap()
        applyMinimumRatingFilter(in: app)
        requireElement(text(containing: "No matches", in: app))
        requireElement(text(containing: "Nothing in these credits matches your filters.", in: app))
        capture("Person Filtered Empty")
        let clearAll = app.buttons["Clear all"]
        requireElement(clearAll)
        clearAll.tap()
        requireElement(text(containing: "Dune: Part Two", in: app))
        requireElement(text(containing: "Interstellar", in: app))
        signOutAndVerify(app: app, context: context)
    }

    private func applyMinimumRatingFilter(in app: XCUIApplication) {
        requireElement(app.buttons["Apply"])
        let ratingFrom = app.textFields["Rating, From"]
        requireElement(ratingFrom)
        reveal(ratingFrom, in: app, maxSwipes: 12)
        ratingFrom.tap()
        ratingFrom.typeText("8")
        let applyFilters = app.buttons["Apply"]
        reveal(applyFilters, in: app, maxSwipes: 30)
        applyFilters.tap()
    }

    func testCollectionsOverviewCRUDAndPicker() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "curator", password: "curator123")
        select(tabButtons(app)["More"].firstMatch)
        let collections = app.buttons["Collections"]
        reveal(collections, in: app)
        collections.tap()
        requireElement(app.buttons["New collection"])
        requireElement(text(containing: "2 collections", in: app))
        requireElement(text(containing: "Weekend", in: app))
        requireElement(text(containing: "Sci-fi picks", in: app))
        capture("Collections Overview")
        app.buttons["New collection"].tap()
        let createAlert = app.alerts["New collection"]
        requireElement(createAlert)
        let createField = createAlert.textFields["Collection name"]
        requireElement(createField)
        createField.tap()
        createField.typeText("Road Trip")
        createAlert.buttons["Create"].tap()
        requireElement(text(containing: "Road Trip", in: app))
        requireElement(text(containing: "3 collections", in: app))
        let newMenu = app.buttons["Road Trip"]
        requireElement(newMenu)
        newMenu.tap()
        let rename = app.buttons["Rename"]
        requireElement(rename)
        rename.tap()
        let renameAlert = app.alerts["Rename"]
        requireElement(renameAlert)
        let renameField = renameAlert.textFields["Collection name"]
        requireElement(renameField)
        renameField.tap()
        let currentName = (renameField.value as? String) ?? "Road Trip"
        renameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: currentName.count + 1))
        renameField.typeText("Road Trip Plus")
        renameAlert.buttons["Save"].tap()
        requireElement(text(containing: "Road Trip Plus", in: app))
        capture("Collections Renamed")
        app.navigationBars.buttons.firstMatch.tap()
        select(tabButtons(app)["Libraries"].firstMatch)
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(dune)
        dune.tap()
        requireElement(app.buttons["Play Dune: Part Two"])
        let addToCollection = app.buttons["Add to collection"]
        reveal(addToCollection, in: app, maxSwipes: 8)
        addToCollection.tap()
        requireElement(app.navigationBars["Add to collection"])
        let addWeekend = app.buttons["Add Weekend"]
        requireElement(addWeekend)
        addWeekend.tap()
        requireElement(text(containing: rejectedRequest, in: app))
        requireElement(app.buttons["Add Weekend"])
        capture("Add To Collection Error")
        app.buttons["Add Weekend"].tap()
        requireElement(app.buttons["Remove Weekend"])
        capture("Add To Collection Selected")
        app.buttons["Close"].firstMatch.tap()
        select(tabButtons(app)["More"].firstMatch)
        let collectionsAgain = app.buttons["Collections"]
        reveal(collectionsAgain, in: app)
        collectionsAgain.tap()
        requireElement(app.buttons["New collection"])
        requireElement(text(containing: "Road Trip Plus", in: app))
        let weekendCard = app.buttons.containing(
            NSPredicate(format: "label CONTAINS 'Weekend' AND label CONTAINS 'item'")
        ).firstMatch
        requireElement(weekendCard)
        weekendCard.tap()
        requireElement(app.staticTexts["Weekend"])
        requireElement(text(containing: "Dune: Part Two", in: app))
        requireElement(text(containing: "Interstellar", in: app))
        requireElement(text(containing: "2 items", in: app))
        app.buttons["Filters"].tap()
        applyMinimumRatingFilter(in: app)
        requireElement(app.staticTexts["No titles match your filters."])
        XCTAssertFalse(app.staticTexts["This collection is empty"].exists)
        capture("Collection Filtered Empty")
        app.buttons["Clear all"].tap()
        requireElement(text(containing: "2 items", in: app))
        guard let detailList = requireUniqueHittableButton("List", in: app) else { return }
        detailList.tap()
        guard let detailGrid = requireUniqueHittableButton("Grid", in: app) else { return }
        capture("Collection Detail List")
        detailGrid.tap()
        let removeDune = app.buttons["Remove Dune: Part Two"]
        requireElement(removeDune)
        removeDune.tap()
        waitUntil { !app.buttons["Remove Dune: Part Two"].exists }
        requireElement(text(containing: "Interstellar", in: app))
        requireElement(text(containing: "1 item", in: app))
        capture("Collection Detail")
        let deleteButton = app.buttons["Delete"]
        requireElement(deleteButton)
        deleteButton.tap()
        requireElement(text(containing: "Delete this collection?", in: app))
        capture("Collection Delete Confirmation")
        tapConfirmation("Delete", in: app)
        waitUntil {
            !app.buttons.containing(NSPredicate(format: "label CONTAINS 'Weekend'")).firstMatch.exists
        }
        requireElement(text(containing: "Road Trip Plus", in: app))
        capture("Collections After Delete")
        signOutAndVerify(app: app, context: context)
    }

    func testSmartPlaylistEditorAndDetail() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "playlist", password: "playlist123")
        select(tabButtons(app)["More"].firstMatch)
        let smartPlaylists = app.buttons["Smart playlists"]
        reveal(smartPlaylists, in: app, maxSwipes: 16)
        smartPlaylists.tap()
        let newPlaylist = app.buttons["New smart playlist"]
        requireElement(newPlaylist)
        requireElement(app.staticTexts["No smart playlists yet"])
        newPlaylist.tap()
        requireElement(app.navigationBars["New Smart Playlist"])
        let nameField = app.textFields["Playlist name"]
        requireElement(nameField)
        nameField.tap()
        nameField.typeText("Late Night\n")
        requireElement(text(containing: "5 titles match", in: app))
        let removeGroup = app.buttons["Remove group"]
        reveal(removeGroup, in: app)
        removeGroup.tap()
        waitUntil { !app.buttons["Remove group"].exists }
        let addRule = app.buttons["Add rule"]
        reveal(addRule, in: app)
        addRule.tap()
        let field1 = app.buttons["Rule 1 field"]
        requireElement(field1)
        field1.tap()
        let marinerScore = app.buttons["Mariner score"]
        requireElement(marinerScore)
        marinerScore.tap()
        let value1 = app.textFields["Rule 1 value"]
        requireElement(value1)
        reveal(value1, in: app)
        value1.tap()
        value1.typeText("150")
        XCTAssertEqual(value1.value as? String, "150")
        // Let the 300ms preview debounce run so a regression that sends the
        // out-of-range value reaches the fixture and fails its range check.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(text(containing: "5 titles match", in: app).exists)
        value1.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        value1.typeText("90")
        requireElement(text(containing: "2 titles match", in: app))
        let addSecondRule = app.buttons["Add rule"]
        reveal(addSecondRule, in: app)
        addSecondRule.tap()
        let field2 = app.buttons["Rule 2 field"]
        requireElement(field2)
        field2.tap()
        let titleField = app.buttons["Title"]
        requireElement(titleField)
        titleField.tap()
        let value2 = app.textFields["Rule 2 value"]
        requireElement(value2)
        reveal(value2, in: app)
        value2.tap()
        value2.typeText("Orbit")
        requireFieldValue(value2, equals: "Orbit")
        value2.typeText("\n")
        requireFieldValue(value2, equals: "Orbit")
        // Return does not edit the draft; require the exact settled preview
        // count after submission and recheck the retained field value.
        requireElement(text(containing: "1 title matches", in: app))
        requireFieldValue(value2, equals: "Orbit")
        let matchAny = app.buttons["Match mode, Match any"]
        reveal(matchAny, in: app)
        matchAny.tap()
        requireElement(text(containing: "3 titles match", in: app))
        let addGroup = app.buttons["Add group"]
        reveal(addGroup, in: app)
        addGroup.tap()
        let genreChip = app.buttons["Science Fiction"]
        requireElement(genreChip)
        reveal(genreChip, in: app, maxSwipes: 16)
        genreChip.tap()
        requireElement(text(containing: "4 titles match", in: app))
        let removeRule2 = app.buttons["Remove rule 2"]
        requireElement(removeRule2)
        reveal(removeRule2, in: app, maxSwipes: 16)
        removeRule2.tap()
        requireElement(text(containing: "3 titles match", in: app))
        let sort = app.buttons["Sort"]
        reveal(sort, in: app, maxSwipes: 16)
        sort.tap()
        requireElement(app.buttons["Add tiebreaker"])
        capture("Smart Playlist Editor")
        let save = app.buttons["Save playlist"]
        reveal(save, in: app, maxSwipes: 20)
        save.tap()
        let card = app.buttons.containing(
            NSPredicate(format: "label CONTAINS 'Late Night' AND label CONTAINS 'Smart'")
        ).firstMatch
        requireElement(card)
        capture("Smart Playlists Populated")
        card.tap()
        requireElement(app.staticTexts["Mariner score at least 90 or Genre is any of Science Fiction"])
        requireElement(text(containing: "This list updates itself as your library changes", in: app))
        requireElement(app.staticTexts["2 items"])
        let detailBar = app.navigationBars["Late Night"]
        requireElement(detailBar)
        guard let listToggle = requireUniqueHittableButton("List", in: detailBar) else { return }
        capture("Smart Playlist Detail")
        listToggle.tap()
        guard requireUniqueHittableButton("Grid", in: detailBar) != nil else { return }
        capture("Smart Playlist List")
        let menu = app.buttons["Late Night"]
        requireElement(menu)
        menu.tap()
        let deleteItem = app.buttons["Delete"]
        requireElement(deleteItem)
        deleteItem.tap()
        requireElement(text(containing: "Delete this smart playlist?", in: app))
        tapConfirmation("Delete", in: app)
        requireElement(app.staticTexts["No smart playlists yet"])
        capture("Smart Playlists Empty")
        signOutAndVerify(app: app, context: context)
    }

    func testDownloadsManagerMetadataAndActions() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "downloader", password: "downloader123")
        select(tabButtons(app)["More"].firstMatch)
        let downloads = app.buttons["Downloads"]
        reveal(downloads, in: app)
        downloads.tap()
        requireElement(app.buttons["Cancel preparation, Arrival"])
        let refreshError = text(containing: rejectedRequest, in: app)
        requireElement(refreshError)
        capture("Downloads Refresh Error")
        XCTAssertTrue(waitUntilGone(refreshError, timeout: 15))
        requireElement(text(containing: "Preparing on the server", in: app))
        requireElement(text(containing: "720P", in: app))
        requireElement(text(containing: "MP4 · H264", in: app))
        requireElement(text(containing: "Pixel 9", in: app))
        requireElement(text(containing: "Waiting for playback to finish", in: app))
        requireElement(text(containing: "Living Room TV", in: app))
        requireElement(text(containing: "Expires", in: app))
        requireElement(text(containing: "The server couldn't prepare this copy.", in: app))
        XCTAssertFalse(text(containing: "Transcode failed", in: app).exists)
        requireElement(text(containing: "Ready on the server", in: app))
        requireElement(text(containing: "Not saved on this device", in: app))
        capture("Downloads Manager")

        let saveInterstellar = app.buttons["Save to device, Interstellar"]
        reveal(saveInterstellar, in: app, maxSwipes: 20)
        saveInterstellar.tap()
        let cancelSave = app.buttons["Cancel save, Interstellar"]
        requireElement(cancelSave)
        XCTAssertTrue(text(containing: "Saving to this device...", in: app).exists)
        waitUntil(5) { text(containing: " of ", in: app).exists }
        capture("Downloads Local Saving")
        cancelSave.tap()
        requireElement(app.buttons["Retry save, Interstellar"])
        requireElement(text(containing: "Ready on the server", in: app))
        requireElement(text(containing: "Saving cancelled", in: app))
        capture("Downloads Save Cancelled")
        let retrySave = app.buttons["Retry save, Interstellar"]
        reveal(retrySave, in: app, maxSwipes: 20)
        retrySave.tap()
        let playOffline = app.buttons["Play offline, Interstellar"]
        waitUntil(20) { playOffline.exists }
        reveal(playOffline, in: app, maxSwipes: 20)
        requireElement(text(containing: "Saved on this device", in: app))
        capture("Downloads Manager Saved")

        app.terminate()
        app.launchArguments = [
            "-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
        ]
        app.launch()
        let arabicMore = tabButtons(app)["المزيد"].firstMatch
        requireElement(arabicMore)
        select(arabicMore)
        let arabicDownloads = app.buttons["التنزيلات"]
        reveal(arabicDownloads, in: app, maxSwipes: 24)
        arabicDownloads.tap()
        requireElement(app.navigationBars["التنزيلات"])
        let arabicPlay = app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Interstellar' AND label CONTAINS %@", "تشغيل")
        ).firstMatch
        let arabicSaved = app.staticTexts["محفوظ على هذا الجهاز"]
        reveal(arabicSaved, in: app, maxSwipes: 40)
        requireElement(app.staticTexts["جاهز على الخادم"])
        capture("Downloads Arabic RTL Large Text")
        reveal(arabicPlay, in: app, maxSwipes: 40)
        capture("Downloads Arabic RTL Actions")
        _ = try fixtureControl(
            "/control/home",
            body: ["hidden_item_ids": ["6", "7", "8", "10", "11"]]
        )
        try markFixturePhase("home_hidden")
        app.terminate()
        launchEnglish(app)
        let restoredMore = tabButtons(app)["More"].firstMatch
        requireElement(restoredMore)
        select(restoredMore)
        let restoredDownloads = app.buttons["Downloads"]
        reveal(restoredDownloads, in: app, maxSwipes: 24)
        restoredDownloads.tap()
        let restoredPlay = app.buttons["Play offline, Interstellar"]
        reveal(restoredPlay, in: app, maxSwipes: 40)
        try markFixturePhase("offline_playback")
        restoredPlay.tap()
        let offlinePause = app.buttons["Pause"]
        waitForElement(offlinePause, timeout: 15)
        offlinePause.tap()
        requireElement(app.staticTexts["1:00"])
        let offlineForward = app.buttons["Go forward 10 seconds"]
        requireElement(offlineForward)
        offlineForward.tap()
        let offlineSought = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:1[0-9]'")).firstMatch
        requireElement(offlineSought)
        let offlinePausedTime = offlineSought.label
        capture("Downloads Offline Playback")
        let minimizeOffline = app.buttons["Minimize player"]
        requireElement(minimizeOffline)
        minimizeOffline.tap()
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: offlinePausedTime)
        capture("Offline Mini Player")
        try markFixturePhase("offline_navigation")
        select(tabButtons(app)["Home"].firstMatch)
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: offlinePausedTime)
        select(tabButtons(app)["Libraries"].firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cinema'")).firstMatch)
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: offlinePausedTime)
        select(tabButtons(app)["More"].firstMatch)
        requireElement(app.buttons["Play offline, Interstellar"])
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: offlinePausedTime)
        let offlinePlay = app.buttons["Play"]
        requireElement(offlinePlay)
        XCTAssertTrue(offlinePlay.isEnabled && offlinePlay.isHittable)
        try markFixturePhase("offline_resume")
        offlinePlay.tap()
        let offlineResumePause = app.buttons["Pause"]
        waitForElement(offlineResumePause, timeout: 5)
        offlineResumePause.tap()
        waitForElement(app.buttons["Play"], timeout: 5)
        let offlineExpand = app.buttons["Expand player, Interstellar"]
        requireElement(offlineExpand)
        let offlineResumedTime = miniPlayerCurrentTime(in: app, title: "Interstellar") ?? offlinePausedTime
        offlineExpand.tap()
        requireElement(app.buttons["Close player"])
        XCTAssertTrue(app.sliders["Seek"].isHittable)
        requireElement(app.staticTexts[offlineResumedTime])
        let minimizeOfflineAgain = app.buttons["Minimize player"]
        requireElement(minimizeOfflineAgain)
        minimizeOfflineAgain.tap()
        assertMiniPlayerControls(in: app, title: "Interstellar", containTime: offlineResumedTime)
        app.buttons["Close player"].tap()
        XCTAssertFalse(app.buttons["Expand player, Interstellar"].exists)
        XCTAssertFalse(app.buttons["Close player"].exists)

        try markFixturePhase("home_identity")
        select(tabButtons(app)["Home"].firstMatch)
        let identityDetails = app.buttons["home.continueWatching.details.6"]
        let identityPlay = app.buttons["home.continueWatching.play.6"]
        waitForElement(identityDetails, timeout: 15)
        XCTAssertTrue(identityPlay.exists, "\(identityPlay)")
        XCTAssertEqual(identityDetails.label, "Open Interstellar details")
        XCTAssertEqual(identityPlay.label, "Resume, Interstellar")
        reveal(identityDetails, in: app, maxSwipes: 6)
        XCTAssertTrue(identityDetails.isHittable)
        XCTAssertTrue(identityPlay.isHittable)
        XCTAssertNotEqual(identityDetails.frame, identityPlay.frame)
        try markFixturePhase("library_details")
        identityDetails.tap()
        requireElement(app.buttons["Play Interstellar"])
        requireElement(app.staticTexts["Direct play"])
        app.navigationBars.buttons.firstMatch.tap()
        reveal(identityPlay, in: app, maxSwipes: 6)
        try markFixturePhase("local_resume")
        identityPlay.tap()
        let identityPause = app.buttons["Pause"]
        waitForElement(identityPause, timeout: 15)
        requireElement(app.staticTexts["Interstellar"])
        let identityClose = app.buttons["Close player"]
        waitForElement(identityClose, timeout: 15)
        identityClose.tap()
        XCTAssertFalse(app.buttons["Close player"].exists)
        try markFixturePhase("post_local_resume")
        // The player can leave the accessibility tree before its dismissal
        // animation releases hit testing. Wait for the underlying tab first.
        let moreAfterPlayback = tabButtons(app)["More"].firstMatch
        XCTAssertTrue(moreAfterPlayback.wait(for: \.isHittable, toEqual: true, timeout: 5))
        select(moreAfterPlayback)

        let cancelArrival = app.buttons["Cancel preparation, Arrival"]
        for _ in 0..<3 {
            if cancelArrival.isHittable { break }
            app.swipeDown()
        }
        reveal(cancelArrival, in: app, maxSwipes: 4)
        cancelArrival.tap()
        let retryArrival = app.buttons["Retry, Arrival"]
        waitUntil(10) { retryArrival.exists }
        requireElement(text(containing: "Preparation cancelled", in: app))
        app.navigationBars.buttons.firstMatch.tap()
        let reopenDownloads = app.buttons["Downloads"]
        reveal(reopenDownloads, in: app, maxSwipes: 20)
        reopenDownloads.tap()
        let retryOppenheimer = app.buttons["Retry, Oppenheimer"]
        reveal(retryOppenheimer, in: app, maxSwipes: 20)
        retryOppenheimer.tap()
        let cancelOppenheimer = app.buttons["Cancel preparation, Oppenheimer"]
        waitUntil(10) { cancelOppenheimer.exists }
        let deleteInterstellar = app.buttons["Delete, Interstellar"]
        reveal(deleteInterstellar, in: app, maxSwipes: 30)
        deleteInterstellar.tap()
        requireElement(text(containing: "Delete Interstellar?", in: app))
        requireElement(text(containing: "The prepared copy is removed from the server and this device.", in: app))
        capture("Download Delete Confirmation")
        tapConfirmation("Cancel", in: app)
        requireElement(app.buttons["Delete, Interstellar"])
        app.buttons["Delete, Interstellar"].tap()
        requireElement(text(containing: "Delete Interstellar?", in: app))
        tapConfirmation("Delete", in: app)
        waitUntil(10) { !app.buttons["Delete, Interstellar"].exists }
        XCTAssertFalse(app.buttons["Play offline, Interstellar"].exists)
        capture("Downloads Manager Updated")
        signOutAndVerify(app: app, context: context)
    }

    func testDownloadOptionsRecommendationAndErrors() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "options", password: "options123")
        select(tabButtons(app)["Libraries"].firstMatch)
        let interstellar = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Interstellar'")).firstMatch
        requireElement(interstellar)
        interstellar.tap()
        requireElement(app.buttons["Play Interstellar"])
        let download = app.buttons["Download"]
        reveal(download, in: app)
        download.tap()
        requireElement(app.navigationBars["Download this title"])
        let original = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Original file'")).firstMatch
        let copy = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Playable copy'")).firstMatch
        requireElement(original)
        requireElement(copy)
        XCTAssertTrue(original.label.contains("Recommended"), original.label)
        XCTAssertFalse(copy.label.contains("Recommended"), copy.label)
        XCTAssertTrue(original.isSelected)
        let offline = app.buttons["Save offline in Mariner, Interstellar"]
        let share = app.buttons["Share or save to Files, Interstellar"]
        requireElement(offline)
        requireElement(text(containing: "Keep the file in Mariner’s Downloads", in: app))
        requireElement(text(containing: "Mariner downloads a temporary copy", in: app))
        reveal(share, in: app)
        capture("Download Options Original Recommended")
        share.tap()
        requireElement(app.buttons["Close"].firstMatch)
        dismissShareSheet(in: app)
        waitUntil(10) { offline.isHittable && offline.isEnabled }
        XCTAssertFalse(app.staticTexts["Original file saved on this device"].exists)
        offline.tap()
        requireElement(app.staticTexts["Original file saved on this device"])
        requireElement(text(containing: "This file can't play on this device.", in: app))
        requireElement(text(containing: "Your offline file stays on this device.", in: app))
        requireElement(share)
        capture("Download Options Original Unsupported")
        reveal(app.buttons["View downloads"], in: app)
        app.buttons["View downloads"].tap()
        let exportOriginal = app.buttons["Export original file, Interstellar"]
        reveal(exportOriginal, in: app, maxSwipes: 20)
        requireElement(exportOriginal)
        requireElement(text(containing: "Opens the share sheet for a temporary copy", in: app))
        requireElement(text(containing: "This file can't play on this device.", in: app))
        requireElement(text(containing: "Export the original file to use another app", in: app))
        XCTAssertFalse(app.buttons["Play offline, Interstellar"].exists)
        capture("Downloads Original Unsupported")
        exportOriginal.tap()
        let shareClose = app.buttons["Close"].firstMatch
        requireElement(shareClose)
        waitUntil(5) { shareClose.isHittable }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        capture("Original Export Share Sheet")
        dismissShareSheet(in: app)
        waitUntil(10) {
            exportOriginal.isHittable && app.navigationBars["Downloads"].exists
        }
        requireElement(exportOriginal)
        requireElement(text(containing: "This file can't play on this device.", in: app))
        let backToOptions = app.navigationBars["Downloads"].buttons.firstMatch
        requireElement(backToOptions)
        waitUntil(10) { backToOptions.isHittable }
        backToOptions.tap()
        requireElement(app.navigationBars["Download this title"])
        let closeOptions = app.navigationBars["Download this title"].buttons["Close"]
        requireElement(closeOptions)
        waitUntil(10) { closeOptions.isHittable }
        closeOptions.tap()
        XCTAssertTrue(waitUntilGone(app.navigationBars["Download this title"], timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(dune)
        dune.tap()
        requireElement(app.buttons["Play Dune: Part Two"])
        let duneDownload = app.buttons["Download"]
        reveal(duneDownload, in: app)
        duneDownload.tap()
        requireElement(app.navigationBars["Download this title"])
        let copyRecommended = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Playable copy'")).firstMatch
        let originalOption = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Original file'")).firstMatch
        requireElement(copyRecommended)
        requireElement(originalOption)
        XCTAssertTrue(copyRecommended.label.contains("Recommended"), copyRecommended.label)
        XCTAssertFalse(originalOption.label.contains("Recommended"), originalOption.label)
        XCTAssertTrue(copyRecommended.isSelected)
        capture("Download Options Copy Recommended")
        originalOption.tap()
        let saveOriginal = app.buttons["Save offline in Mariner, Dune: Part Two"]
        reveal(saveOriginal, in: app)
        saveOriginal.tap()
        requireElement(app.staticTexts["Couldn't download the original file."])
        requireElement(text(containing: rejectedRequest, in: app))
        capture("Original Download Error")
        copyRecommended.tap()
        let start = app.buttons["Prepare copy"]
        requireElement(start)
        requireElement(app.staticTexts["Quality"])
        requireElement(app.staticTexts["Burn in subtitles"])
        let more = app.buttons["More options"]
        reveal(more, in: app)
        more.tap()
        requireElement(app.staticTexts["Codec"])
        requireElement(text(containing: "GPU encoding: faster and lighter on the CPU.", in: app))
        capture("Download Options Copy Details")
        reveal(start, in: app, maxSwipes: 12)
        start.tap()
        let queued = app.staticTexts["Queued on the server"]
        requireElement(queued)
        requireElement(app.staticTexts["When the copy is ready, open Downloads and choose Save to device."])
        XCTAssertFalse(app.staticTexts["Saved on this device"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "View downloads").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "Close").count, 1)
        requireElement(closeOptions)
        capture("Download Queued")
        app.buttons["View downloads"].tap()
        requireElement(app.navigationBars["Downloads"])
        requireElement(backToOptions)
        waitUntil(10) { backToOptions.isHittable }
        backToOptions.tap()
        requireElement(closeOptions)
        waitUntil(10) { closeOptions.isHittable }
        closeOptions.tap()
        XCTAssertTrue(waitUntilGone(app.navigationBars["Download this title"], timeout: 5))
        XCTAssertFalse(queued.exists)
        signOutAndVerify(app: app, context: context)
    }

    func testPreferencesRegistryRollbackAndReset() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "prefs", password: "prefs123")
        select(tabButtons(app)["Account"].firstMatch)
        let preferences = app.buttons["Preferences"]
        reveal(preferences, in: app, maxSwipes: 20)
        preferences.tap()
        requireElement(app.navigationBars["Preferences"])
        requireElement(app.staticTexts["Interface"])
        requireElement(app.staticTexts["Playback"])
        requireElement(app.staticTexts["Subtitles"])
        requireElement(app.staticTexts["experiments"])
        requireElement(app.staticTexts["Start the next episode when one finishes."])
        requireElement(app.staticTexts["Seconds before the next episode starts. At 0 it plays right away."])
        requireElement(app.staticTexts["Default"])
        let autoplay = app.switches["Autoplay next episode"]
        reveal(autoplay, in: app)
        requireElement(autoplay)
        XCTAssertEqual(autoplay.value as? String, "1")
        let waitSlider = app.sliders["Next-up prompt delay"]
        requireElement(waitSlider)
        XCTAssertTrue(waitSlider.isEnabled)
        XCTAssertEqual(waitSlider.value as? String, "8 sec")
        capture("Preferences Registry")
        autoplay.tap()
        waitUntil { (autoplay.value as? String) == "0" && !waitSlider.isEnabled }
        capture("Preferences Next Up Disabled")
        autoplay.tap()
        waitUntil { (autoplay.value as? String) == "1" && waitSlider.isEnabled }
        waitSlider.adjust(toNormalizedSliderPosition: 0.5)
        waitUntil {
            let value = (waitSlider.value as? String) ?? ""
            return value.contains("sec") && value != "8 sec"
        }
        let preferForced = app.switches["Prefer forced subtitles"]
        reveal(preferForced, in: app, maxSwipes: 12)
        requireElement(preferForced)
        XCTAssertEqual(preferForced.value as? String, "0")
        preferForced.tap()
        let rejectionMessage = text(containing: rejectedRequest, in: app)
        requireElement(rejectionMessage)
        waitUntil { (preferForced.value as? String) == "0" }
        capture("Preference Rolled Back")
        preferForced.tap()
        waitUntil { (preferForced.value as? String) == "1" && preferForced.isEnabled }
        XCTAssertTrue(waitUntilGone(rejectionMessage, timeout: 5))
        let reset = app.buttons["Reset Next-up prompt delay to default"]
        for _ in 0..<20 {
            if reset.isHittable { break }
            app.swipeDown()
        }
        reveal(reset, in: app, maxSwipes: 16)
        requireElement(reset)
        reset.tap()
        let resetSlider = app.sliders["Next-up prompt delay"]
        waitUntil { (resetSlider.value as? String) == "8 sec" }
        capture("Preferences Reset")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(waitUntilGone(app.navigationBars["Preferences"], timeout: 5))
        signOutAndVerify(app: app, context: context)
    }

    func testAccountProfileAvatarAndStats() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "accounting", password: "accounting123")
        select(tabButtons(app)["Account"].firstMatch)
        requireElement(text(containing: "ADMIN", in: app))
        requireElement(text(containing: "Administrator", in: app))
        requireElement(text(containing: "No limit", in: app))
        requireElement(text(containing: "Standard · Set by an administrator", in: app))
        requireElement(app.staticTexts["Couldn't load your activity."])
        capture("Account Stats Error")
        let retry = app.buttons["Try again"]
        requireElement(retry)
        retry.tap()
        requireElement(text(containing: "Completed titles", in: app))
        requireElement(text(containing: "Total plays", in: app))
        requireElement(text(containing: "Watch time", in: app))
        requireElement(text(containing: "Last six months", in: app))
        requireElement(text(containing: "43", in: app))
        requireElement(text(containing: "65", in: app))
        capture("Account Stats Loaded")
        let avatar = app.buttons["Change avatar for Restored Account Admin"]
        reveal(avatar, in: app, maxSwipes: 12)
        requireElement(avatar)
        XCTAssertEqual(avatar.value as? String, "Initials")
        avatar.tap()
        requireElement(app.navigationBars["Avatar"])
        let nour = app.buttons["NourAlhadi"]
        requireElement(nour)
        capture("Avatar Picker")
        nour.tap()
        waitUntil {
            (app.buttons["Change avatar for Restored Account Admin"].value as? String) == "NourAlhadi"
        }
        capture("Account Profile Updated")
        signOutAndVerify(app: app, context: context)
    }

    func testAccountPinRejectionAndUnlock() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        signIn(app, context: context, username: "guardian", password: "guardian123")
        let tabs = tabButtons(app)
        let account = tabs["Account"].firstMatch
        requireElement(account)
        select(account)
        requireElement(app.staticTexts["Guardian Viewer"])
        requireElement(text(containing: "Restricted to PG-13", in: app))
        requireElement(text(containing: "Viewer", in: app))
        let unlock = app.buttons["Unlock restricted content"]
        reveal(unlock, in: app, maxSwipes: 12)
        requireElement(unlock)
        unlock.tap()
        let alert = app.alerts["Unlock restricted content"]
        requireElement(alert)
        let pinField = alert.textFields["Parental PIN"]
        requireElement(pinField)
        pinField.tap()
        pinField.typeText("0000")
        alert.buttons["Unlock"].tap()
        requireElement(app.staticTexts["That PIN didn't match. Try again."])
        XCTAssertFalse(app.buttons["Connect"].exists)
        requireElement(tabButtons(app)["Account"].firstMatch)
        capture("PIN Rejected")
        let retryAlert = app.alerts["Unlock restricted content"]
        requireElement(retryAlert)
        let retryField = retryAlert.textFields["Parental PIN"]
        requireElement(retryField)
        retryField.tap()
        retryField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "4321")
        XCTAssertEqual(retryField.value as? String, "4321")
        let retryUnlock = retryAlert.buttons["Unlock"]
        // The number pad can move the alert while XCTest is dispatching a tap.
        var previousFrame = CGRect.zero
        var stableSince = ContinuousClock.now
        waitUntil {
            let frame = retryUnlock.frame
            if frame != previousFrame || !retryUnlock.isHittable {
                previousFrame = frame
                stableSince = .now
                return false
            }
            return stableSince.duration(to: .now) >= .milliseconds(800)
        }
        retryUnlock.tap()
        requireElement(app.staticTexts["Restricted content unlocked for this session."])
        XCTAssertTrue(tabButtons(app)["Account"].firstMatch.isSelected)
        capture("PIN Unlocked")
        signOutAndVerify(app: app, context: context)
    }

    func testDevicesRenameMergeAndRevoke() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "devices", password: "devices123")
        select(tabButtons(app)["Account"].firstMatch)
        requireElement(text(containing: "Pixel 9", in: app))
        requireElement(text(containing: "Living Room Browser", in: app))
        requireElement(text(containing: "Apple TV", in: app))
        requireElement(text(containing: "Active now", in: app))
        requireElement(text(containing: "2 active", in: app))
        capture("Devices")
        let pixelMenu = app.buttons["Device actions for Pixel 9"]
        reveal(pixelMenu, in: app, maxSwipes: 24)
        requireElement(pixelMenu)
        pixelMenu.tap()
        let rename = app.buttons["Rename"]
        requireElement(rename)
        rename.tap()
        let alert = app.alerts["Rename"]
        requireElement(alert)
        let nameField = alert.textFields["Device name"]
        requireElement(nameField)
        nameField.tap()
        let currentName = (nameField.value as? String) ?? "Pixel 9"
        nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: currentName.count + 1))
        nameField.typeText("My Phone")
        XCTAssertEqual(nameField.value as? String, "My Phone")
        let save = alert.buttons["Save"]
        requireElement(save)
        var saveFrame = CGRect.zero
        var saveStableSince = ContinuousClock.now
        waitUntil {
            let frame = save.frame
            if frame != saveFrame || !save.isHittable {
                saveFrame = frame
                saveStableSince = .now
                return false
            }
            return saveStableSince.duration(to: .now) >= .milliseconds(800)
        }
        save.tap()
        XCTAssertTrue(waitUntilGone(alert, timeout: 5))
        requireElement(text(containing: "My Phone", in: app))
        waitUntil { !text(containing: "Pixel 9", in: app).exists }
        let myPhoneMenu = app.buttons["Device actions for My Phone"]
        reveal(myPhoneMenu, in: app, maxSwipes: 20)
        requireElement(myPhoneMenu)
        myPhoneMenu.tap()
        let mergeInto = app.buttons["Merge into"]
        requireElement(mergeInto)
        mergeInto.tap()
        let mergeTarget = app.buttons["Living Room Browser"]
        requireElement(mergeTarget)
        mergeTarget.tap()
        requireElement(text(containing: "Merge into Living Room Browser", in: app))
        tapConfirmation("Merge into Living Room Browser", in: app)
        waitUntil { !text(containing: "My Phone", in: app).exists }
        requireElement(text(containing: "Living Room Browser", in: app))
        let appleMenu = app.buttons["Device actions for Apple TV"]
        reveal(appleMenu, in: app, maxSwipes: 20)
        requireElement(appleMenu)
        appleMenu.tap()
        let revoke = app.buttons["Revoke"]
        requireElement(revoke)
        revoke.tap()
        waitUntil { !text(containing: "Apple TV", in: app).exists }
        capture("Devices Updated")
        signOutAndVerify(app: app, context: context)
    }

    func testAccessibilityLightRTLCapturesAndAudits() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        signIn(app, context: context, username: "a11y", password: "a11y123")
        let firstHome = tabButtons(app)["Home"].firstMatch
        requireElement(firstHome)
        ensureSelected(firstHome)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.terminate()
        app.launchArguments = [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
        ]
        app.launch()
        var tabs = tabButtons(app)
        let home = tabs["Home"].firstMatch
        requireElement(home)
        ensureSelected(home)
        requireHomeResume(in: app)
        capture("Accessibility Light Home")
        try auditDescriptions(app)
        select(tabs["Libraries"].firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cinema'")).firstMatch)
        capture("Accessibility Light Libraries")
        try auditDescriptions(app)
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(dune)
        reveal(dune, in: app)
        dune.tap()
        requireElement(text(containing: "Dune: Part Two", in: app))
        capture("Accessibility Light Detail")
        try auditDescriptions(app)
        app.navigationBars.buttons.firstMatch.tap()
        select(tabs["Account"].firstMatch)
        requireElement(app.staticTexts["Restored Accessibility Viewer"])
        let light = app.buttons["Mariner Light, selected"]
        requireElement(light)
        reveal(light, in: app, maxSwipes: 30)
        capture("Accessibility Light Account")
        try auditDescriptions(app)
        // The theme picker sits below Preferences; scroll back to the top
        // before opening the settings destination.
        for _ in 0..<12 {
            let preferences = app.buttons["Preferences"]
            if preferences.isHittable { break }
            app.swipeDown()
        }
        let preferences = app.buttons["Preferences"]
        requireElement(preferences)
        reveal(preferences, in: app, maxSwipes: 30)
        preferences.tap()
        requireElement(app.navigationBars["Preferences"])
        requireElement(app.staticTexts["Interface language"])
        capture("Accessibility Light Settings")
        try auditDescriptions(app)
        app.navigationBars.buttons.firstMatch.tap()
        app.terminate()
        app.launchArguments = [
            "-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
        ]
        app.launch()
        tabs = tabButtons(app)
        let arabicHome = tabs["الرئيسية"].firstMatch
        requireElement(arabicHome)
        select(arabicHome)
        requireHomeResume(in: app, label: "تشغيل Interstellar")
        capture("Accessibility RTL Home")
        try auditDescriptions(app)
        select(tabs["المكتبات"].firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cinema'")).firstMatch)
        capture("Accessibility RTL Libraries")
        try auditDescriptions(app)
        let arabicDune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(arabicDune)
        reveal(arabicDune, in: app)
        arabicDune.tap()
        requireElement(text(containing: "Dune: Part Two", in: app))
        capture("Accessibility RTL Detail")
        try auditDescriptions(app)
        app.navigationBars.buttons.firstMatch.tap()
        select(tabs["الحساب"].firstMatch)
        requireElement(app.staticTexts["Restored Accessibility Viewer"])
        capture("Accessibility RTL Account")
        try auditDescriptions(app)
        app.terminate()
        launchEnglish(app)
        let restoredTabs = tabButtons(app)
        let restoredAccount = restoredTabs["Account"].firstMatch
        requireElement(restoredAccount)
        select(restoredAccount)
        requireElement(app.staticTexts["Restored Accessibility Viewer"])
        let restoredLight = app.buttons["Mariner Light, selected"]
        requireElement(restoredLight)
        reveal(restoredLight, in: app, maxSwipes: 30)
        signOutAndVerify(app: app, context: context)
    }

    func testSearchFailureAndRetry() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "searcher", password: "search123")
        select(tabButtons(app)["More"].firstMatch)
        let search = app.buttons["Search"]
        requireElement(search)
        search.tap()
        let field = app.searchFields.firstMatch
        requireElement(field)
        field.tap()
        field.typeText("orbit\n")
        requireElement(app.staticTexts[rejectedRequest])
        let retry = app.buttons["Try again"]
        requireElement(retry)
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Far Orbit'")).firstMatch.exists)
        capture("Search Error")
        retry.tap()
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Far Orbit'")).firstMatch)
        XCTAssertFalse(app.staticTexts[rejectedRequest].exists)
        capture("Search Recovered")
        signOutAndVerify(app: app, context: context)
    }

    func testPlaybackSettingsChaptersSpeedAndQuality() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launchRestored(app, context: context, username: "settings", password: "settings123")
        let play = requireHomeResume(in: app)
        play.tap()
        let pause = app.buttons["Pause"]
        XCTAssertTrue(waitUntilExists(pause, timeout: 30))
        pause.tap()
        requireElement(app.staticTexts["Playback mode: Adaptive stream"])
        requireElement(app.staticTexts["1:00"])
        let settings = app.buttons["Playback settings"]
        requireElement(settings)
        settings.tap()
        requireElement(app.navigationBars["Playback settings"])
        requireElement(text(containing: "Adaptive streaming chooses quality for your connection.", in: app))
        let automatic = app.buttons["Automatic, Let the player adapt for your connection"]
        requireElement(automatic)
        XCTAssertTrue(automatic.isSelected)
        let preferred720 = app.buttons["Prefer up to 720p, Prefer up to 3.3 Mbps"]
        reveal(preferred720, in: app)
        requireElement(preferred720)
        preferred720.tap()
        waitUntil { preferred720.isSelected }
        requireElement(app.buttons["Prefer up to 1080p, Prefer up to 5.8 Mbps"])
        requireElement(app.buttons["Prefer up to 480p, Prefer up to 1.7 Mbps"])
        let speed = app.buttons["Playback speed, 1.5×"]
        reveal(speed, in: app, maxSwipes: 12)
        requireElement(speed)
        speed.tap()
        waitUntil { speed.isSelected }
        let english = app.buttons["English, EN"]
        reveal(english, in: app, maxSwipes: 16)
        requireElement(english)
        english.tap()
        waitUntil { english.isSelected }
        requireElement(text(containing: "Image-only track, not available here", in: app))
        requireElement(text(containing: "Subtitle sync", in: app))
        requireElement(app.staticTexts["Subtitle style"])
        let reset = app.buttons["Reset"]
        reveal(reset, in: app, maxSwipes: 12)
        requireElement(reset)
        XCTAssertFalse(reset.isEnabled)
        let earlier = app.buttons["Earlier"]
        requireElement(earlier)
        earlier.tap()
        waitUntil { reset.isEnabled }
        requireElement(text(containing: "+0.5s", in: app))
        let opening = app.buttons["Opening, 0:00"]
        reveal(opening, in: app, maxSwipes: 24)
        requireElement(opening)
        XCTAssertTrue(opening.isSelected)
        XCTAssertEqual(opening.value as? String, "Current chapter")
        let relay = app.buttons["Relay, 0:20"]
        let docking = app.buttons["Docking, 0:40"]
        // Opening can sit at the viewport edge with later rows still lazy.
        reveal(docking, in: app, maxSwipes: 16)
        requireElement(docking)
        requireElement(relay)
        XCTAssertTrue(relay.isHittable)
        capture("Playback Settings")
        relay.tap()
        XCTAssertTrue(waitUntilGone(app.navigationBars["Playback settings"], timeout: 5))
        let sought = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:2[0-9]'")).firstMatch
        requireElement(sought)
        requireElement(text(containing: "Orbital approach confirmed.", in: app))
        capture("Playback Subtitles Chapter")
        let forward = app.buttons["Go forward 10 seconds"]
        requireElement(forward)
        forward.tap()
        requireElement(app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:3[0-9]'")).firstMatch)
        let settingsAgain = app.buttons["Playback settings"]
        requireElement(settingsAgain)
        settingsAgain.tap()
        requireElement(app.navigationBars["Playback settings"])
        let qualityAgain = app.buttons["Prefer up to 720p, Prefer up to 3.3 Mbps"]
        reveal(qualityAgain, in: app)
        requireElement(qualityAgain)
        XCTAssertTrue(qualityAgain.isSelected)
        let speedAgain = app.buttons["Playback speed, 1.5×"]
        reveal(speedAgain, in: app, maxSwipes: 12)
        requireElement(speedAgain)
        XCTAssertTrue(speedAgain.isSelected)
        let englishAgain = app.buttons["English, EN"]
        reveal(englishAgain, in: app, maxSwipes: 16)
        requireElement(englishAgain)
        XCTAssertTrue(englishAgain.isSelected)
        let relayAgain = app.buttons["Relay, 0:20"]
        reveal(relayAgain, in: app, maxSwipes: 24)
        requireElement(relayAgain)
        XCTAssertTrue(relayAgain.isSelected)
        capture("Playback Settings Persisted")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(waitUntilGone(app.navigationBars["Playback settings"], timeout: 5))
        let closePlayer = app.buttons["Close player"]
        requireElement(closePlayer)
        closePlayer.tap()
        requireHomeResume(in: app)
        signOutAndVerify(app: app, context: context)
    }

    func testPartyLobbyJoinLivePresenceAndEndedStates() throws {
        continueAfterFailure = false
        let context = try launchContext()
        let app = context.app
        launchRestored(app, context: context, username: "partier", password: "partier123")
        let openMatinee = app.buttons["Open room, Interstellar"]
        requireElement(openMatinee)
        reveal(openMatinee, in: app)
        capture("Party Home Spotlight")
        openMatinee.tap()
        requireElement(text(containing: "Started by Nora", in: app))
        requireElement(text(containing: "Online", in: app))
        requireElement(text(containing: "Away", in: app))
        capture("Party Live Lobby")
        let join = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Join'")).firstMatch
        requireElement(join)
        join.tap()
        requireElement(app.navigationBars["Party already started"])
        requireElement(app.staticTexts["This party is live. Join to watch from the current position."])
        capture("Join Live Confirmation")
        let joinLive = app.buttons["Join live"]
        requireElement(joinLive)
        joinLive.tap()
        requireElement(app.staticTexts[rejectedRequest])
        capture("Join Live Error")
        joinLive.tap()
        // Joining a live room intentionally auto-enters the live player.
        let pause = app.buttons["Pause"]
        XCTAssertTrue(waitUntilExists(pause, timeout: 30), "Live party playback did not become ready")
        requireElement(app.buttons["Leave the watch-together session"])
        capture("Party Live Member")
        pause.tap()
        XCTAssertTrue(
            waitUntilExists(app.staticTexts["You're no longer in this party"], timeout: 25),
            "Live party membership loss did not arrive"
        )
        requireElement(app.buttons["Close"])
        capture("Party Membership Lost")
        app.buttons["Close"].tap()
        // Close returns to the lobby through the supported player dismissal.
        requireElement(app.staticTexts["You're no longer in this party"])
        requireElement(app.buttons["Join"])
        requireElement(app.staticTexts["Party ended"])
        requireElement(app.staticTexts["This room is no longer available."])
        capture("Party Ended")
        app.terminate()
        app.launch()
        let restoredHome = tabButtons(app)["Home"].firstMatch
        requireElement(restoredHome)
        ensureSelected(restoredHome)
        let openRehearsal = app.buttons["Open room, Dune: Part Two"]
        requireElement(openRehearsal)
        reveal(openRehearsal, in: app)
        capture("Party Home Lobby Spotlight")
        openRehearsal.tap()
        requireElement(text(containing: "Started by Nora", in: app))
        requireElement(app.staticTexts["1 of 2 ready"])
        let start = app.buttons["Start watching"]
        requireElement(start)
        XCTAssertFalse(start.isEnabled)
        requireElement(app.staticTexts["Waiting for everyone to be ready"])
        capture("Party Ready Gate")
        let ready = app.buttons["I'm ready"]
        requireElement(ready)
        ready.tap()
        requireElement(app.staticTexts["Everyone is ready"])
        waitUntil { start.isEnabled }
        capture("Party Everyone Ready")
        start.tap()
        // Starting the lobby live also auto-enters the live player.
        let leavePlayer = app.buttons["Leave the watch-together session"]
        XCTAssertTrue(waitUntilExists(leavePlayer, timeout: 30), "Rehearsal live playback did not become ready")
        requireElement(app.buttons["Pause"])
        capture("Party Started Live")
        leavePlayer.tap()
        requireElement(text(containing: "Leave the party?", in: app))
        tapConfirmation("Leave", in: app)
        // Player dismissal returns to the lobby; leaving removed membership,
        // so the live lobby exposes Join for supported re-entry.
        let rejoin = app.buttons["Join"]
        requireElement(rejoin)
        rejoin.tap()
        requireElement(app.navigationBars["Party already started"])
        let rejoinLive = app.buttons["Join live"]
        requireElement(rejoinLive)
        rejoinLive.tap()
        requireElement(app.buttons["Back to watching"])
        requireElement(app.buttons["Leave"])
        capture("Party Lobby Re-entry")
        app.buttons["Leave"].tap()
        waitUntil { !app.buttons["Leave"].exists }
        signOutAndVerify(app: app, context: context)
    }

    private struct LaunchContext {
        let app: XCUIApplication
        let address: String
    }

    @discardableResult
    private func requireHomeResume(
        in app: XCUIApplication,
        label: String = "Play Interstellar",
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let spotlight = app.buttons["home.spotlight.play"]
        requireElement(spotlight, file: file, line: line)
        waitUntil { spotlight.label == label }
        XCTAssertEqual(spotlight.label, label, file: file, line: line)
        return spotlight
    }

    private func launchRestored(
        _ app: XCUIApplication,
        context: LaunchContext,
        username: String,
        password: String
    ) {
        XCUIDevice.shared.orientation = .portrait
        launchEnglish(app)
        signIn(app, context: context, username: username, password: password)
        let firstHome = tabButtons(app)["Home"].firstMatch
        requireElement(firstHome)
        ensureSelected(firstHome)
        requireHomeResume(in: app, label: username == "downloader" ? "Resume, Interstellar" : "Play Interstellar")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        app.terminate()
        app.launch()
        let home = tabButtons(app)["Home"].firstMatch
        requireElement(home)
        ensureSelected(home)
    }

    private let pollInterval: TimeInterval = 0.05

    private func pumpRunLoop(_ interval: TimeInterval? = nil) {
        RunLoop.current.run(until: Date().addingTimeInterval(interval ?? pollInterval))
    }

    // Poll with a short, fixed cadence instead of XCTest's ~1s wait timer so
    // already-ready controls resolve immediately while the caller's exact
    // timeout still bounds real readiness. Deadlines use a monotonic clock.
    private func poll(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        if condition() { return true }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        var interval = pollInterval
        while clock.now < deadline {
            let remaining = clock.now.duration(to: deadline)
            let components = remaining.components
            let remainingSeconds = Double(components.seconds)
                + Double(components.attoseconds) / 1_000_000_000_000_000_000
            if remainingSeconds > 0 {
                pumpRunLoop(min(interval, remainingSeconds))
            }
            if condition() { return true }
            // Back off after the first fast checks so long waits do not
            // hammer the accessibility hierarchy on a busy simulator.
            interval = min(interval * 1.5, 0.25)
        }
        return condition()
    }

    @discardableResult
    private func waitUntilExists(_ element: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        poll(timeout: timeout) { element.exists }
    }

    @discardableResult
    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        poll(timeout: timeout) { !element.exists }
    }

    private func waitUntil(
        _ timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) {
        XCTAssertTrue(
            poll(timeout: timeout, until: condition),
            "Condition did not become true in time",
            file: file,
            line: line
        )
    }

    private func waitForElement(
        _ element: XCUIElement,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            poll(timeout: timeout, until: { element.exists }),
            "\(element)",
            file: file,
            line: line
        )
    }

    // Poll at 50ms so present controls do not pay XCTest's ~1s wait gap.
    // isHittable alone resolves one snapshot; pairing it with exists doubles
    // accessibility queries on busy simulators.
    private func waitForHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        poll(timeout: timeout) { element.isHittable }
    }

    // Require exactly one hittable control matching the label or identifier
    // inside the container. Transient duplicate toolbar items during a push
    // transition are awaited until exactly one remains; persistent duplicates
    // fail with every matching element's frame, hittability and enabled state.
    private func requireUniqueHittableButton(
        _ label: String,
        in container: XCUIElement,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement? {
        let query = container.buttons.matching(
            NSPredicate(format: "label == %@ OR identifier == %@", label, label)
        )
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        var interval = pollInterval
        var matches: [XCUIElement] = []
        while true {
            matches = query.allElementsBoundByIndex
            if matches.count == 1, matches[0].isHittable {
                return matches[0]
            }
            if clock.now >= deadline { break }
            let remaining = clock.now.duration(to: deadline)
            let components = remaining.components
            let remainingSeconds = Double(components.seconds)
                + Double(components.attoseconds) / 1_000_000_000_000_000_000
            if remainingSeconds > 0 {
                pumpRunLoop(min(interval, remainingSeconds))
            }
            interval = min(interval * 1.5, 0.25)
        }
        let evidence = matches.enumerated().map { index, match in
            let frame = match.frame
            return "match \(index + 1): label='\(match.label)' identifier='\(match.identifier)' frame=\(frame) hittable=\(match.isHittable) enabled=\(match.isEnabled)"
        }.joined(separator: "; ")
        XCTFail(
            "Expected exactly one hittable \(label) control in \(container), found \(matches.count) [\(evidence)]",
            file: file,
            line: line
        )
        return nil
    }

    // Wait for a moving modal control to stop moving before tapping it.
    // An in-flight presentation can report hittable while the tap still lands
    // on the wrong coordinates.
    private func waitForStableHittable(
        _ element: XCUIElement,
        stableFor: TimeInterval = 0.3,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        var lastFrame = CGRect.null
        var stableSince: ContinuousClock.Instant?
        while clock.now < deadline {
            if element.isHittable {
                let frame = element.frame
                if frame.width > 0, frame.height > 0 {
                    if frame == lastFrame {
                        if let stableSince {
                            if stableSince.duration(to: .now) >= .seconds(stableFor) {
                                return true
                            }
                        } else {
                            stableSince = .now
                        }
                    } else {
                        lastFrame = frame
                        stableSince = .now
                    }
                } else {
                    lastFrame = .null
                    stableSince = nil
                }
            } else {
                lastFrame = .null
                stableSince = nil
            }
            pumpRunLoop()
        }
        XCTFail("Element did not reach a stable hittable frame in time: \(element)", file: file, line: line)
        return false
    }

    private func tapTab(
        _ tab: XCUIElement,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if poll(timeout: timeout, until: { tab.isHittable }) {
            tab.tap()
            return
        }
        XCTFail("Tab did not become hittable: \(tab)", file: file, line: line)
    }

    private func appWindowFrame(in app: XCUIApplication) -> CGRect {
        for window in app.windows.allElementsBoundByIndex {
            let frame = window.frame
            if frame.width > 0, frame.height > 0 { return frame }
        }
        return app.frame
    }

    private func miniPlayerTimeline(in app: XCUIApplication, title: String) -> String? {
        let expand = app.buttons["Expand player, \(title)"]
        guard expand.exists, let value = expand.value as? String else { return nil }
        return value.components(separatedBy: ", ").last
    }

    private func miniPlayerCurrentTime(in app: XCUIApplication, title: String) -> String? {
        guard let timeline = miniPlayerTimeline(in: app, title: title) else { return nil }
        return timeline.components(separatedBy: " / ").first
    }

    private func assertMiniPlayerControls(
        in app: XCUIApplication,
        title: String,
        containTime: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let expand = app.buttons["Expand player, \(title)"]
        waitForElement(expand, timeout: 5, file: file, line: line)
        let expandHittable = expand.isHittable
        let expandFrame = expand.frame
        XCTAssertTrue(expandHittable, file: file, line: line)
        XCTAssertGreaterThanOrEqual(expandFrame.height, 44, file: file, line: line)
        if let containTime {
            let value = (expand.value as? String) ?? ""
            XCTAssertTrue(
                value.contains(containTime),
                "Mini-player value \(value) missing \(containTime)",
                file: file,
                line: line
            )
        }
        let close = app.buttons["Close player"]
        let closeExists = close.exists
        let closeHittable = closeExists && close.isHittable
        let closeEnabled = closeExists && close.isEnabled
        XCTAssertTrue(closeExists && closeHittable && closeEnabled, file: file, line: line)
        let closeFrame = closeExists ? close.frame : .zero
        XCTAssertGreaterThanOrEqual(closeFrame.height, 44, file: file, line: line)
        XCTAssertGreaterThanOrEqual(closeFrame.width, 44, file: file, line: line)
        let play = app.buttons["Play"]
        let playExists = play.exists
        let transport = playExists ? play : app.buttons["Pause"]
        let transportExists = playExists || transport.exists
        let transportHittable = transportExists && transport.isHittable
        let transportEnabled = transportExists && transport.isEnabled
        XCTAssertTrue(
            transportExists && transportHittable && transportEnabled,
            file: file,
            line: line
        )
        let transportFrame = transportExists ? transport.frame : .zero
        XCTAssertGreaterThanOrEqual(transportFrame.height, 44, file: file, line: line)
        XCTAssertGreaterThanOrEqual(transportFrame.width, 44, file: file, line: line)
        let window = appWindowFrame(in: app)
        if window.width >= 375 {
            for label in ["Go back 10 seconds", "Go forward 10 seconds"] {
                let button = app.buttons[label]
                let exists = button.exists
                let hittable = exists && button.isHittable
                let enabled = exists && button.isEnabled
                XCTAssertTrue(
                    exists && hittable && enabled,
                    "\(label)",
                    file: file,
                    line: line
                )
                let frame = exists ? button.frame : .zero
                XCTAssertGreaterThanOrEqual(frame.height, 44, file: file, line: line)
                XCTAssertGreaterThanOrEqual(frame.width, 44, file: file, line: line)
            }
        }
        XCTAssertLessThanOrEqual(expandFrame.maxY, window.maxY + 1, file: file, line: line)
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists {
            let tabBarFrame = tabBar.frame
            if tabBarFrame.height > 0, tabBarFrame.minY > window.midY {
                XCTAssertLessThanOrEqual(
                    expandFrame.maxY,
                    tabBarFrame.minY + 1,
                    file: file,
                    line: line
                )
            }
        }
    }

    private func auditDescriptions(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait])
    }

    private func confirmationButton(
        _ label: String,
        in app: XCUIApplication,
        timeout: TimeInterval = 5
    ) -> XCUIElement? {
        let sheetButton = app.sheets.buttons[label]
        let button = app.buttons[label]
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        var interval = pollInterval
        while true {
            // Checking existence first avoids XCUITest's multi-second find
            // retries when the sheet candidate is absent on an alert/popover.
            if sheetButton.exists, sheetButton.isHittable { return sheetButton }
            if button.exists, button.isHittable { return button }
            if clock.now >= deadline { return nil }
            pumpRunLoop(interval)
            interval = min(interval * 1.5, 0.25)
        }
    }

    // The iPad popover may expose its actions directly under the app. Exclude
    // the identically labelled presenter and require one hittable match.
    @discardableResult
    private func requireSignOutAction(
        _ label: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement? {
        let action = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", label, "account.requestSignOut")
        ).element
        guard waitForHittable(action, timeout: 10) else {
            XCTFail("Missing sign-out confirmation action: \(label)", file: file, line: line)
            return nil
        }
        return action
    }

    private func cancelConfirmation(
        _ label: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let sheetButton = app.sheets.buttons[label]
        let button = app.buttons[label]
        let dismissRegion = app.otherElements["PopoverDismissRegion"]
        func dismissViaRegion() -> Bool {
            guard dismissRegion.exists else { return false }
            XCTAssertTrue(dismissRegion.isHittable, file: file, line: line)
            dismissRegion.tap()
            return true
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        var interval = pollInterval
        while clock.now < deadline {
            // Absent sheet/button candidates are common on popovers; resolve
            // existence first so isHittable does not pay XCUITest find retries.
            if sheetButton.exists, sheetButton.isHittable {
                sheetButton.tap()
                return
            }
            if button.exists, button.isHittable {
                button.tap()
                return
            }
            if dismissViaRegion() { return }
            pumpRunLoop(interval)
            interval = min(interval * 1.5, 0.25)
        }
        if dismissViaRegion() { return }
        XCTFail("Missing confirmation cancellation: \(label)", file: file, line: line)
    }

    private func tapConfirmation(
        _ label: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if label == "Cancel" {
            cancelConfirmation(label, in: app, file: file, line: line)
            return
        }
        if let button = confirmationButton(label, in: app) {
            button.tap()
            return
        }
        let buttons = app.buttons
            .matching(NSPredicate(format: "label == %@", label))
            .allElementsBoundByIndex
        if let button = buttons.first(where: { $0.isHittable }) {
            button.tap()
            return
        }
        XCTFail("Missing confirmation button: \(label)", file: file, line: line)
    }

    private func markFixturePhase(_ name: String) throws {
        _ = try fixtureControl("/control/phase", body: ["name": name])
    }

    private func fixtureControl(
        _ path: String = "/control/state",
        body: [String: Any]? = nil
    ) throws -> [String: Any] {
        let env = ProcessInfo.processInfo.environment
        let port = try XCTUnwrap(env["MARINER_FIXTURE_CONTROL_PORT"].flatMap(UInt16.init))
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)"))
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let semaphore = DispatchSemaphore(value: 0)
        let box = FixtureControlResult()
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            if let error {
                box.set(.failure(error))
                return
            }
            guard let response = response as? HTTPURLResponse,
                  response.statusCode == 200,
                  let data,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                box.set(.failure(NSError(domain: "FixtureControl", code: 1)))
                return
            }
            box.set(.success(object))
        }
        task.resume()
        guard semaphore.wait(timeout: .now() + 10) == .success else {
            task.cancel()
            XCTFail("Fixture control timed out: \(path)")
            return [:]
        }
        guard let result = box.get() else {
            XCTFail("Fixture control returned no result: \(path)")
            return [:]
        }
        switch result {
        case let .success(object):
            return object
        case let .failure(error):
            throw error
        }
    }

    private func waitForFixtureControl(
        timeout: TimeInterval = 10,
        _ condition: ([String: Any]) -> Bool
    ) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last = try fixtureControl()
        while Date() < deadline {
            if condition(last) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            last = try fixtureControl()
        }
        XCTFail("Fixture control state did not settle: \(last)")
    }

    private func fixtureWriteResults(_ state: [String: Any]) -> [Int] {
        (state["write_results"] as? [Any])?.compactMap {
            ($0 as? NSNumber)?.intValue
        } ?? []
    }

    private func fixtureInt(_ state: [String: Any], _ key: String) -> Int {
        (state[key] as? NSNumber)?.intValue ?? -1
    }

    private func fixtureBool(_ state: [String: Any], _ key: String) -> Bool {
        (state[key] as? NSNumber)?.boolValue ?? false
    }

    private func launchContext() throws -> LaunchContext {
        let env = ProcessInfo.processInfo.environment
        let port = try XCTUnwrap(env["MARINER_FIXTURE_PORT"].flatMap(UInt16.init))
        XCTAssertEqual(env["SIMULATOR_UDID"], try XCTUnwrap(env["MARINER_FIXTURE_DEVICE"]))
        return LaunchContext(app: XCUIApplication(), address: "http://127.0.0.1:\(port)")
    }

    private func launchEnglish(_ app: XCUIApplication) {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
    }

    private func requireLoginFields(in app: XCUIApplication) -> (
        server: XCUIElement, username: XCUIElement, password: XCUIElement
    ) {
        let server = app.textFields["login.server"]
        let username = app.textFields["Your username"]
        let password = app.secureTextFields.firstMatch
        requireElement(server)
        requireElement(username)
        requireElement(password)
        return (server, username, password)
    }

    private func fillServer(_ server: XCUIElement, address: String) {
        let current = server.value as? String ?? ""
        let placeholder = server.placeholderValue ?? ""
        if current == address && current != placeholder { return }
        // An empty UIKit field reports its placeholder as the XCUI value on a
        // fresh install. Accept only that actual reported placeholder or an
        // empty value, then type without clearing so a real prefill can never
        // be silently replaced.
        XCTAssertTrue(
            current.isEmpty || (!placeholder.isEmpty && current == placeholder),
            "Unexpected server prefill: \(current)"
        )
        server.tap()
        server.typeText(address)
        XCTAssertEqual(server.value as? String, address)
    }

    private func signIn(
        _ app: XCUIApplication,
        context: LaunchContext,
        username: String,
        password: String
    ) {
        let fields = requireLoginFields(in: app)
        fillServer(fields.server, address: context.address)
        fields.username.tap()
        fields.username.typeText(username)
        fields.password.tap()
        fields.password.typeText(password + "\n")
        dismissPasswordPromptIfPresent(in: app)
    }

    private func signOutAndVerify(app: XCUIApplication, context: LaunchContext) {
        let hadMiniPlayer = app.buttons
            .matching(NSPredicate(format: "label BEGINSWITH 'Expand player'"))
            .firstMatch.exists
        let account = tabButtons(app)["Account"].firstMatch
        requireElement(account)
        select(account)
        let signOut = app.buttons["account.requestSignOut"]
        // Sign Out is the last control. Fling toward the footer, then use
        // ordinary swipes for any remaining distance on taller layouts.
        if !signOut.isHittable {
            app.swipeUp(velocity: XCUIGestureVelocity(rawValue: 6_500))
            reveal(signOut, in: app, maxSwipes: 9)
        }
        XCTAssertEqual(signOut.label, "Sign out")
        XCTAssertTrue(signOut.isHittable)
        signOut.tap()
        let confirmTitle = text(containing: "Sign out of this account?", in: app)
        requireElement(confirmTitle)
        requireElement(text(containing: "Saved downloads stay on this device", in: app))
        requireElement(text(containing: "available again only when you sign in", in: app))
        requireElement(text(containing: "with the same account on this server", in: app))
        requireSignOutAction("Sign out", in: app)
        cancelConfirmation("Cancel", in: app)
        XCTAssertTrue(waitUntilGone(confirmTitle, timeout: 5))
        XCTAssertFalse(app.buttons["Connect"].exists)
        reveal(signOut, in: app, maxSwipes: 10)
        XCTAssertTrue(signOut.isHittable)
        signOut.tap()
        requireElement(confirmTitle)
        requireSignOutAction("Sign out", in: app)?.tap()
        requireElement(app.buttons["Connect"])
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(app.buttons["Close player"].exists)
        XCTAssertFalse(
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Expand player'"))
                .firstMatch.exists
        )
        if hadMiniPlayer {
            // Let the app's owned background teardown finish its reader
            // release before termination drops the process.
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }

        app.terminate()
        app.launch()
        requireElement(app.buttons["Connect"])
        let server = app.textFields["login.server"]
        requireElement(server)
        XCTAssertEqual(server.value as? String, context.address)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    private func rotate(
        _ app: XCUIApplication,
        to orientation: UIDeviceOrientation,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCUIDevice.shared.orientation = orientation
        let landscape = orientation == .landscapeLeft || orientation == .landscapeRight
        // The simulator reports the destination bounds before its window
        // rotation finishes. Require a stable layout before checking controls
        // or capturing the rendered screen.
        let deadline = ContinuousClock.now + .seconds(10)
        var previous = CGSize.zero
        var stableSince = ContinuousClock.now
        while ContinuousClock.now < deadline {
            let size = appWindowFrame(in: app).size
            let matches = landscape ? size.width > size.height : size.height > size.width
            if !matches || size != previous {
                previous = size
                stableSince = .now
            } else if stableSince.duration(to: .now) >= .milliseconds(800) {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail(
            "Window did not settle at \(orientation.rawValue), last size \(previous)",
            file: file,
            line: line
        )
    }

    private func reveal(
        _ element: XCUIElement,
        in app: XCUIApplication,
        maxSwipes: Int = 12,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for _ in 0..<maxSwipes {
            // Lazy rows may have no activation point until scrolled into view.
            if element.exists, !element.frame.isEmpty, element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, "\(element)", file: file, line: line)
    }

    private func dismissShareSheet(in app: XCUIApplication) {
        let close = app.buttons["Close"].firstMatch
        for _ in 0..<4 {
            guard close.exists else { return }
            if close.isHittable {
                close.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.125)).tap()
            }
            if waitUntilGone(close, timeout: 2) { return }
            pumpRunLoop(0.5)
        }
        app.swipeDown(velocity: .fast)
    }

    private func tabButtons(_ app: XCUIApplication) -> XCUIElementQuery {
        // iPad exposes its floating tab items outside the phone's tab bar.
        app.tabBars.firstMatch.exists ? app.tabBars.buttons : app.descendants(matching: .any)
    }

    private func ensureSelected(
        _ tab: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if !tab.isSelected {
            select(tab, file: file, line: line)
        }
    }

    private func dismissStrongPasswordOffer(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let offer = app.buttons["Fill Strong Password"]
        if waitUntilExists(offer, timeout: 3) {
            let close = app.buttons["Close"].firstMatch
            guard waitForStableHittable(close, file: file, line: line) else { return }
            close.tap()
            XCTAssertTrue(waitUntilGone(offer, timeout: 5), file: file, line: line)
        }
    }

    private func dismissPasswordPromptIfPresent(
        in app: XCUIApplication,
        timeout: TimeInterval = 10
    ) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let appButton = app.buttons["Not Now"]
        let springButton = springboard.buttons["Not Now"]
        func promptButton() -> XCUIElement? {
            if appButton.exists { return appButton }
            if springButton.exists { return springButton }
            return nil
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeout)
        var appeared = false
        while clock.now < deadline {
            if promptButton() != nil {
                appeared = true
                break
            }
            pumpRunLoop()
        }
        guard appeared else { return }
        // A rejected attempt and the successful sign-in can queue more than one
        // system Save Password sheet, and the sheet can arrive slowly in the
        // app or SpringBoard process; dismiss each instance patiently.
        for _ in 0..<3 {
            guard let notNow = promptButton() else { return }
            if notNow.isHittable {
                // The sheet can report hittable while its presentation
                // animation is still moving; wait for a stable frame so the
                // tap lands instead of being swallowed.
                guard waitForStableHittable(notNow, stableFor: 0.3, timeout: 2) else { return }
                notNow.tap()
            } else {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            if waitUntilGone(notNow, timeout: 4) { continue }
        }
    }

    private func text(containing fragment: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", fragment))
            .firstMatch
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func select(
        _ tab: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // Fast-path an already-ready tab, then poll only until selection lands.
        if !tab.isHittable {
            guard waitForHittable(tab, timeout: 5) else {
                XCTFail("Tab did not become available: \(tab)", file: file, line: line)
                return
            }
        }
        tab.tap()
        XCTAssertTrue(
            poll(timeout: 5, until: { tab.isSelected }),
            "Tab did not become selected: \(tab)",
            file: file,
            line: line
        )
    }

    private func requireElement(
        _ element: XCUIElement,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            poll(timeout: timeout, until: { element.exists }),
            "\(element)",
            file: file,
            line: line
        )
    }

    // Wait for a field to hold an exact value and report the observed value on
    // timeout so dropped or altered input is visible in failure evidence.
    private func requireFieldValue(
        _ field: XCUIElement,
        equals expected: String,
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let matched = poll(timeout: timeout) {
            (field.value as? String) == expected
        }
        XCTAssertTrue(
            matched,
            "Expected field value '\(expected)', got '\(field.value as? String ?? "nil")' for \(field)",
            file: file,
            line: line
        )
    }

    private func audit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .textClipped])
    }
}
