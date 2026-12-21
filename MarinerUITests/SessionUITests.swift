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
        requireElement(app.buttons["Play Interstellar"])
        // iPad exposes its floating tab items outside the phone's tab bar.
        let details = app.buttons["Details"]
        requireElement(details)
        capture("Home")
        details.tap()
        let genres = text(containing: "Science fiction", in: app)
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
        let scienceFiction = app.buttons["Science fiction, 2 titles"]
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
        capture("People Grid")
        let listToggle = app.buttons["List"]
        requireElement(listToggle)
        listToggle.tap()
        requireElement(app.buttons["Grid"])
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
        let listToggle = app.buttons["List"]
        let sort = app.buttons["Sort titles"]
        requireElement(filters)
        requireElement(listToggle)
        requireElement(sort)
        let dune = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch
        let interstellar = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Interstellar'")).firstMatch
        requireElement(dune)
        requireElement(interstellar)
        requireElement(text(containing: "Director", in: app))
        listToggle.tap()
        requireElement(app.buttons["Grid"])
        capture("Person Credits List")
        app.buttons["Grid"].tap()
        requireElement(app.buttons["List"])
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
        requireElement(text(containing: "Could not add this item", in: app))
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
        let detailList = app.buttons["List"]
        requireElement(detailList)
        detailList.tap()
        requireElement(app.buttons["Grid"])
        capture("Collection Detail List")
        app.buttons["Grid"].tap()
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
        value2.typeText("Orbit\n")
        requireElement(text(containing: "1 title matches", in: app))
        let matchAny = app.buttons["Match mode, Match any"]
        reveal(matchAny, in: app)
        matchAny.tap()
        requireElement(text(containing: "3 titles match", in: app))
        let addGroup = app.buttons["Add group"]
        reveal(addGroup, in: app)
        addGroup.tap()
        let genreChip = app.buttons["Science fiction"]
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
        requireElement(app.staticTexts["Mariner score at least 90 or Genre is any of Science fiction"])
        requireElement(text(containing: "This list updates itself as your library changes", in: app))
        requireElement(app.staticTexts["2 items"])
        let listToggle = app.buttons["List"]
        requireElement(listToggle)
        capture("Smart Playlist Detail")
        listToggle.tap()
        requireElement(app.buttons["Grid"])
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
        requireElement(app.buttons["Cancel, Arrival"])
        requireElement(text(containing: "Downloads refresh unavailable", in: app))
        capture("Downloads Refresh Error")
        XCTAssertTrue(text(containing: "Downloads refresh unavailable", in: app).waitForNonExistence(timeout: 15))
        requireElement(text(containing: "Preparing", in: app))
        requireElement(text(containing: "720P", in: app))
        requireElement(text(containing: "MP4 · H264", in: app))
        requireElement(text(containing: "Pixel 9", in: app))
        requireElement(text(containing: "Waiting for playback to finish", in: app))
        requireElement(text(containing: "Living Room TV", in: app))
        requireElement(text(containing: "Expires", in: app))
        requireElement(text(containing: "Transcode failed", in: app))
        capture("Downloads Manager")
        let cancelArrival = app.buttons["Cancel, Arrival"]
        reveal(cancelArrival, in: app)
        cancelArrival.tap()
        requireElement(app.buttons["Retry, Arrival"])
        requireElement(text(containing: "Cancelled", in: app))
        let retryOppenheimer = app.buttons["Retry, Oppenheimer"]
        reveal(retryOppenheimer, in: app)
        retryOppenheimer.tap()
        requireElement(app.buttons["Cancel, Oppenheimer"])
        let deleteInterstellar = app.buttons["Delete, Interstellar"]
        reveal(deleteInterstellar, in: app)
        deleteInterstellar.tap()
        requireElement(text(containing: "Delete Interstellar?", in: app))
        requireElement(text(containing: "The prepared file is removed from the server.", in: app))
        capture("Download Delete Confirmation")
        tapConfirmation("Cancel", in: app)
        requireElement(app.buttons["Delete, Interstellar"])
        app.buttons["Delete, Interstellar"].tap()
        requireElement(text(containing: "Delete Interstellar?", in: app))
        tapConfirmation("Delete", in: app)
        waitUntil { !app.buttons["Delete, Interstellar"].exists }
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
        capture("Download Options Original Recommended")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Download this title"].waitForNonExistence(timeout: 5))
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
        capture("Download Options Copy Recommended")
        originalOption.tap()
        let saveOriginal = app.buttons["Save original file"]
        requireElement(saveOriginal)
        saveOriginal.tap()
        requireElement(app.staticTexts["Couldn't download the original file."])
        requireElement(text(containing: "Original file is unavailable", in: app))
        capture("Original Download Error")
        copyRecommended.tap()
        let start = app.buttons["Start download"]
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
        requireElement(text(containing: "Download queued", in: app))
        capture("Download Queued")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(text(containing: "Download queued", in: app).waitForNonExistence(timeout: 5))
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
        requireElement(text(containing: "Preferences are temporarily unavailable", in: app))
        waitUntil { (preferForced.value as? String) == "0" }
        capture("Preference Rolled Back")
        preferForced.tap()
        waitUntil { (preferForced.value as? String) == "1" && preferForced.isEnabled }
        XCTAssertTrue(text(containing: "Preferences are temporarily unavailable", in: app).waitForNonExistence(timeout: 5))
        let reset = app.buttons["Reset Next-up prompt delay to default"]
        for _ in 0..<20 {
            if reset.exists && reset.isHittable { break }
            app.swipeDown()
        }
        reveal(reset, in: app, maxSwipes: 16)
        requireElement(reset)
        reset.tap()
        let resetSlider = app.sliders["Next-up prompt delay"]
        waitUntil { (resetSlider.value as? String) == "8 sec" }
        capture("Preferences Reset")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Preferences"].waitForNonExistence(timeout: 5))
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
        alert.buttons["Save"].tap()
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
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Interstellar'")).firstMatch)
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
            if preferences.exists && preferences.isHittable { break }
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
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Interstellar'")).firstMatch)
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
        requireElement(app.staticTexts["Search is temporarily unavailable"])
        let retry = app.buttons["Try again"]
        requireElement(retry)
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Far Orbit'")).firstMatch.exists)
        capture("Search Error")
        retry.tap()
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Far Orbit'")).firstMatch)
        XCTAssertFalse(app.staticTexts["Search is temporarily unavailable"].exists)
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
        let play = app.buttons["Play Interstellar"]
        requireElement(play)
        play.tap()
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 30))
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
        requireElement(relay)
        let docking = app.buttons["Docking, 0:40"]
        reveal(docking, in: app, maxSwipes: 16)
        requireElement(docking)
        capture("Playback Settings")
        relay.tap()
        XCTAssertTrue(app.navigationBars["Playback settings"].waitForNonExistence(timeout: 5))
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
        XCTAssertTrue(app.navigationBars["Playback settings"].waitForNonExistence(timeout: 5))
        let closePlayer = app.buttons["Close player"]
        requireElement(closePlayer)
        closePlayer.tap()
        requireElement(app.buttons["Play Interstellar"])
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
        requireElement(app.staticTexts["Room is full"])
        capture("Join Live Error")
        joinLive.tap()
        requireElement(app.buttons["Back to watching"])
        requireElement(app.buttons["Leave"])
        capture("Party Live Member")
        requireElement(app.staticTexts["You're no longer in this party"])
        requireElement(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Join'")).firstMatch)
        capture("Party Membership Lost")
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
        requireElement(app.buttons["Back to watching"])
        capture("Party Started Live")
        let leave = app.buttons["Leave"]
        requireElement(leave)
        leave.tap()
        waitUntil { !app.buttons["Leave"].exists }
        signOutAndVerify(app: app, context: context)
    }

    private struct LaunchContext {
        let app: XCUIApplication
        let address: String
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
        requireElement(app.buttons["Play Interstellar"])
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        app.terminate()
        app.launch()
        let home = tabButtons(app)["Home"].firstMatch
        requireElement(home)
        ensureSelected(home)
    }

    private func waitUntil(_ timeout: TimeInterval = 8, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(condition(), "Condition did not become true in time")
    }

    private func auditDescriptions(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait])
    }

    private func tapConfirmation(_ label: String, in app: XCUIApplication) {
        let sheetButton = app.sheets.buttons[label]
        if sheetButton.waitForExistence(timeout: 2) {
            sheetButton.tap()
            return
        }
        let buttons = app.buttons
            .matching(NSPredicate(format: "label == %@", label))
            .allElementsBoundByIndex
        if let button = buttons.first(where: { $0.isHittable }) {
            button.tap()
            return
        }
        if label == "Cancel" {
            let dismissRegion = app.otherElements["PopoverDismissRegion"]
            if dismissRegion.waitForExistence(timeout: 2) {
                dismissRegion.tap()
                return
            }
        }
        XCTFail("Missing confirmation button: \(label)")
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
        if server.value as? String == address { return }
        XCTAssertEqual(server.value as? String ?? "", "", "First launch must not prefill a server")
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
        guard notNow.waitForExistence(timeout: 5) else { return }
        // A rejected attempt and the successful sign-in can queue more than one
        // system Save Password sheet; dismiss each instance patiently.
        for _ in 0..<3 {
            guard notNow.exists else { return }
            if notNow.isHittable {
                notNow.tap()
            } else {
                let frame = notNow.frame
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
                    .tap()
            }
            if notNow.waitForNonExistence(timeout: 4) { return }
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let springNotNow = springboard.buttons["Not Now"]
        if springNotNow.waitForExistence(timeout: 2) {
            springNotNow.tap()
            _ = springNotNow.waitForNonExistence(timeout: 4)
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
