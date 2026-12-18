import XCTest

@MainActor
final class SessionUITests: XCTestCase {
    func testViewerSession() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let port = try XCTUnwrap(env["MARINER_FIXTURE_PORT"].flatMap(UInt16.init))
        XCTAssertEqual(env["SIMULATOR_UDID"], try XCTUnwrap(env["MARINER_FIXTURE_DEVICE"]))
        let address = "http://127.0.0.1:\(port)"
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
        server.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        server.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "http://localhost:7797".count))
        server.typeText(address)
        XCTAssertEqual(server.value as? String, address)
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

        requireElement(app.staticTexts["No libraries yet"])
        requireElement(app.staticTexts["Welcome back, Fixture Viewer"])
        // Relaunch before navigation so the system Save Password sheet cannot
        // intercept tab gestures. Only authenticated /auth/me returns this name.
        app.terminate()
        app.launch()
        requireElement(app.buttons["Play Interstellar"])
        // iPad exposes its floating tab items outside the phone's tab bar.
        let tabs = app.tabBars.firstMatch.exists ? app.tabBars.buttons : app.descendants(matching: .any)
        let details = app.buttons["Details"]
        requireElement(details)
        capture("Home")
        details.tap()
        requireElement(app.buttons["Watch together"])
        requireElement(app.buttons["Download"])
        capture("Movie")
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
        for _ in 0..<10 {
            if signOut.isHittable { break }
            app.swipeUp()
        }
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

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func select(_ tab: XCUIElement) {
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
