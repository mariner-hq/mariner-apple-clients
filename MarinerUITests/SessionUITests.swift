import XCTest

@MainActor
final class SessionUITests: XCTestCase {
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

        let server = app.textFields["http://localhost:7797"]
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
        requireElement(app.staticTexts["No libraries yet"])
        requireElement(app.staticTexts["Welcome back, Fixture Viewer"])
        // Relaunch before navigation so the system Save Password sheet cannot
        // intercept tab gestures. Only authenticated /auth/me returns this name.
        app.terminate()
        app.launch()
        requireElement(app.buttons["Play Interstellar"])
        // iPad exposes its floating tab items outside the phone's tab bar.
        let details = app.buttons["Details"]
        requireElement(details)
        capture("Home")
        details.tap()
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

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"]
        app.launch()
        requireElement(app.staticTexts["Restored Viewer"])
        requireElement(tabs["الحساب"].firstMatch)
        XCTAssertTrue(tabs["الحساب"].firstMatch.isSelected)
        XCTAssertGreaterThan(tabs["الرئيسية"].firstMatch.frame.midX, tabs["الحساب"].firstMatch.frame.midX)
        select(tabs["الرئيسية"].firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Interstellar'")).firstMatch)
        capture("Arabic Home")
        select(tabs["المكتبات"].firstMatch)
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cinema'")).firstMatch)
        try audit(app)
        select(tabs["الحساب"].firstMatch)
        let signOut = app.buttons["تسجيل الخروج"]
        reveal(signOut, in: app, maxSwipes: 10)
        XCTAssertTrue(signOut.isHittable)
        signOut.tap()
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
        requireElement(app.buttons["Play Interstellar"])
        select(tabButtons(app)["Libraries"].firstMatch)
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        requireElement(dune)
        dune.tap()
        requireElement(app.staticTexts["Could not load this title"])
        requireElement(app.staticTexts["Title details are temporarily unavailable"])
        capture("Title Error")
        let retry = app.buttons["Try again"]
        requireElement(retry)
        retry.tap()
        requireElement(app.buttons["Play Dune: Part Two"])
        requireElement(app.staticTexts["Playback"])
        requireElement(app.staticTexts["Direct play"])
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
        XCTAssertTrue(fields.password.isHittable)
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
        requireElement(app.buttons["Play Interstellar"])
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
        requireElement(app.buttons["Play Interstellar"])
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
        requireElement(app.buttons["Play Interstellar"])
        select(tabButtons(app)["More"].firstMatch)
        let activity = app.buttons["Activity"]
        reveal(activity, in: app)
        activity.tap()
        requireElement(text(containing: "Playback First Light", in: app))
        capture("Activity Loaded")

        let loadMore = app.buttons["Load more"]
        reveal(loadMore, in: app, maxSwipes: 30)
        loadMore.tap()
        requireElement(app.staticTexts["Activity page unavailable"])
        requireElement(app.buttons["Try again"])
        XCTAssertFalse(app.buttons["Load more"].exists)
        requireElement(text(containing: "Library Scan 50", in: app))
        capture("Activity Pagination Error")

        app.buttons["Try again"].tap()
        requireElement(text(containing: "Playback Last Beacon", in: app))
        XCTAssertFalse(app.staticTexts["Activity page unavailable"].exists)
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
        requireElement(app.buttons["Play Interstellar"])
        app.terminate()
        app.launch()
        let launch = app.buttons["Play Interstellar"]
        requireElement(launch)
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
        XCTAssertTrue(pause.waitForExistence(timeout: 30))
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
        app.buttons["Close player"].tap()
        requireElement(launch)
        signOutAndVerify(app: app, context: context)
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
        requireElement(app.buttons["Play Interstellar"])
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
        requireElement(app.buttons["Play Interstellar"])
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

    private struct LaunchContext {
        let app: XCUIApplication
        let address: String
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
        let server = app.textFields["http://localhost:7797"]
        let username = app.textFields["Your username"]
        let password = app.secureTextFields.firstMatch
        requireElement(server)
        requireElement(username)
        requireElement(password)
        return (server, username, password)
    }

    private func fillServer(_ server: XCUIElement, address: String) {
        if server.value as? String == address { return }
        server.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let current = (server.value as? String) ?? ""
        server.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: max(current.count, 1) + 1))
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
        let account = tabButtons(app)["Account"].firstMatch
        requireElement(account)
        select(account)
        let signOut = app.buttons["Sign out"]
        reveal(signOut, in: app, maxSwipes: 10)
        XCTAssertTrue(signOut.isHittable)
        signOut.tap()
        requireElement(app.buttons["Connect"])
        XCTAssertFalse(app.tabBars.firstMatch.exists)

        app.terminate()
        app.launch()
        requireElement(app.buttons["Connect"])
        let server = app.textFields["http://localhost:7797"]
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
        var previous = CGRect.zero
        var stableSince = ContinuousClock.now
        while ContinuousClock.now < deadline {
            let frame = app.windows.firstMatch.frame
            let matches = landscape ? frame.width > frame.height : frame.height > frame.width
            if !matches || frame != previous {
                previous = frame
                stableSince = .now
            } else if stableSince.duration(to: .now) >= .milliseconds(800) {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("Window did not settle at \(orientation.rawValue)", file: file, line: line)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 12) {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, "\(element)")
    }

    private func tabButtons(_ app: XCUIApplication) -> XCUIElementQuery {
        // iPad exposes its floating tab items outside the phone's tab bar.
        app.tabBars.firstMatch.exists ? app.tabBars.buttons : app.descendants(matching: .any)
    }

    private func ensureSelected(_ tab: XCUIElement) {
        if !tab.isSelected {
            select(tab)
        }
    }

    private func dismissStrongPasswordOffer(in app: XCUIApplication) {
        let offer = app.buttons["Fill Strong Password"]
        if offer.waitForExistence(timeout: 3) {
            app.buttons["Close"].firstMatch.tap()
            XCTAssertTrue(offer.waitForNonExistence(timeout: 5))
        }
    }

    private func dismissPasswordPromptIfPresent(in app: XCUIApplication) {
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 5) {
            notNow.tap()
            XCTAssertTrue(notNow.waitForNonExistence(timeout: 5))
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

    private func select(_ tab: XCUIElement) {
        guard tab.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            XCTFail("Tab did not become available: \(tab)")
            return
        }
        tab.tap()
        XCTAssertTrue(tab.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    private func requireElement(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element)", file: file, line: line)
    }

    private func audit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .textClipped])
    }
}
