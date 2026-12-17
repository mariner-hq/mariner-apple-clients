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

        let tabs = app.tabBars.buttons
        requireElement(app.staticTexts["No libraries yet"])
        requireElement(app.staticTexts["Welcome back, Fixture Viewer"])
        // Relaunch before navigation so the system Save Password sheet cannot
        // intercept tab gestures. Only authenticated /auth/me returns this name.
        app.terminate()
        app.launch()
        requireElement(app.staticTexts["Welcome back, Restored Viewer"])
        requireElement(app.staticTexts["No libraries yet"])
        XCTAssertLessThan(tabs["Home"].frame.midX, tabs["Account"].frame.midX)
        select(tabs["Libraries"])
        requireElement(app.staticTexts["Add a library in the Mariner web app to get started."])
        try audit(app)
        select(tabs["Account"])
        requireElement(app.staticTexts["Restored Viewer"])

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"]
        app.launch()
        requireElement(app.staticTexts["Restored Viewer"])
        requireElement(tabs["الحساب"])
        XCTAssertTrue(tabs["الحساب"].isSelected)
        XCTAssertGreaterThan(tabs["الرئيسية"].frame.midX, tabs["الحساب"].frame.midX)
        select(tabs["المكتبات"])
        requireElement(app.staticTexts["لا توجد مكتبات بعد"])
        try audit(app)
        select(tabs["الحساب"])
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
