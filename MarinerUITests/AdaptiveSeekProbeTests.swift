import XCTest

/// Isolated real-AVPlayer HLS timeline probe. It lives in its own XCTestCase
/// and runs through scripts/verify/adaptive_seek_probe.py so the existing
/// SessionUITests journey set, adaptive journey and fixture account remain
/// unchanged.
@MainActor
final class AdaptiveSeekProbeTests: XCTestCase {
    private struct TimelineReading {
        let position: Double
        let duration: Double
    }

    private struct InsideTapPlan {
        let touchPoint: CGPoint
        let normalizedOffset: CGVector
        let summary: String
    }

    private struct DragPlan {
        let startOffset: CGVector
        let endOffset: CGVector
        let summary: String
    }

    private enum ProbeError: Error, CustomStringConvertible {
        case timelineTimeout(String)
        case missingElement(String)
        case invalidGeometry(String)

        var description: String {
            switch self {
            case let .timelineTimeout(message): return "Timeline timeout: \(message)"
            case let .missingElement(message): return "Missing element: \(message)"
            case let .invalidGeometry(message): return "Invalid slider geometry: \(message)"
            }
        }
    }

    private let username = "seekprobe"
    private let password = "seekprobe123"

    func testAdaptiveSeekTimelineTapAndDragProbe() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let port = try XCTUnwrap(env["MARINER_FIXTURE_PORT"].flatMap(UInt16.init))
        XCTAssertEqual(env["SIMULATOR_UDID"], try XCTUnwrap(env["MARINER_FIXTURE_DEVICE"]))
        let address = "http://127.0.0.1:\(port)"
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        try signIn(app, address: address)
        let homeTab = tabButtons(app)["Home"].firstMatch
        try require(homeTab)
        if !homeTab.isSelected { homeTab.tap() }
        try requireHomeResume(in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        app.terminate()
        app.launch()
        try require(tabButtons(app)["Home"].firstMatch)
        let play = try requireHomeResume(in: app)
        play.tap()

        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 30), "Player never reached playing state")
        pause.tap()
        try require(app.staticTexts["Playback mode: Adaptive stream"])
        let slider = app.sliders["Seek"]
        try require(slider)
        XCTAssertTrue(slider.isHittable, "Timeline slider is not hittable")

        let initial = try waitForPausedTimeline(app, slider, timeout: 15) { reading in
            reading.position <= 1.0 && abs(reading.duration - 60) < 1.0
        }
        capture("Probe Initial Paused")
        XCTAssertFalse(app.buttons["Pause"].exists, "Player must stay paused before timeline input")

        // Tap inside the bounded initial 12 second HLS window on clear track,
        // derived from the actual element frame and paused value. This should
        // use a native seek on the same reader and advance from real ticks.
        let tapPlan = try insideTapPlan(
            slider: slider,
            paused: initial,
            windowSeconds: 12.0
        )
        captureText("Probe Inside Tap Geometry", tapPlan.summary)
        captureText("Probe Inside Tap Pre", readingSummary(initial))
        capture("Probe Before Inside Tap")
        slider.coordinate(withNormalizedOffset: tapPlan.normalizedOffset).tap()
        let insidePaused: TimelineReading
        do {
            insidePaused = try waitForPausedTimeline(app, slider, timeout: 20) { reading in
                reading.position >= initial.position + 1.0
                    && reading.position <= 11.5
            }
        } catch {
            captureText(
                "Probe Inside Tap Post (Failed)",
                "\(String(describing: error)); slider.value=\(String(describing: slider.value)); "
                    + "slider.frame=\(slider.frame)"
            )
            capture("Probe Inside Tap Failed")
            throw error
        }
        captureText("Probe Inside Tap Post", readingSummary(insidePaused))
        // Allow for native thumb insets and whole-second clock rounding, but
        // reject a small relative skip or a jump to the end of the window.
        XCTAssertEqual(insidePaused.position, 8, accuracy: 3)
        XCTAssertFalse(app.buttons["Pause"].exists, "Inside-window tap must keep paused intent")
        let insideAfterTicks = try assertMediaAdvances(
            app,
            slider,
            baseline: insidePaused,
            label: "inside-window tap"
        )
        capture("Probe Inside Window Tap")

        // Tap forward outside the 12 second transcoded window. The probe
        // fixture must receive a fresh reader anchored at the tapped offset.
        let forwardFraction = 0.55
        slider.coordinate(withNormalizedOffset: CGVector(dx: forwardFraction, dy: 0.5)).tap()
        let forwardPaused = try waitForPausedTimeline(app, slider, timeout: 30) { reading in
            reading.position >= 20.0
                && reading.position <= 50.0
                && abs(reading.position - insideAfterTicks.position) >= 10.0
        }
        XCTAssertFalse(app.buttons["Pause"].exists, "Forward restart must preserve paused intent")
        XCTAssertEqual(forwardPaused.position, forwardFraction * initial.duration, accuracy: 2)
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "Paused player must expose Play")
        let forwardAfterTicks = try assertMediaAdvances(
            app,
            slider,
            baseline: forwardPaused,
            label: "forward out-of-window tap"
        )
        capture("Probe Forward Out Of Window Tap")

        // Drag backward outside the new bounded window. The probe fixture
        // must receive another fresh reader anchored at the dragged offset and
        // authenticate the old reader's release.
        let dragStartFraction = min(
            max(forwardAfterTicks.position / forwardAfterTicks.duration, 0.05),
            0.95
        )
        let dragStart = slider.coordinate(withNormalizedOffset: CGVector(dx: dragStartFraction, dy: 0.5))
        let dragEnd = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        dragStart.press(forDuration: 0.1, thenDragTo: dragEnd)
        let backwardPaused = try waitForPausedTimeline(app, slider, timeout: 30) { reading in
            reading.position >= 5.0
                && reading.position <= 20.0
                && reading.position <= forwardAfterTicks.position - 10.0
        }
        XCTAssertFalse(app.buttons["Pause"].exists, "Backward restart must preserve paused intent")
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "Paused player must expose Play")
        _ = try assertMediaAdvances(
            app,
            slider,
            baseline: backwardPaused,
            label: "backward out-of-window drag"
        )
        capture("Probe Backward Out Of Window Drag")

        let close = app.buttons["Close player"]
        try require(close)
        close.tap()
        try requireHomeResume(in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }

    func testAdaptiveSeekTimelineDragProbe() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let port = try XCTUnwrap(env["MARINER_FIXTURE_PORT"].flatMap(UInt16.init))
        XCTAssertEqual(env["SIMULATOR_UDID"], try XCTUnwrap(env["MARINER_FIXTURE_DEVICE"]))
        let address = "http://127.0.0.1:\(port)"
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        try signIn(app, address: address)
        let homeTab = tabButtons(app)["Home"].firstMatch
        try require(homeTab)
        if !homeTab.isSelected { homeTab.tap() }
        try requireHomeResume(in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        app.terminate()
        app.launch()
        try require(tabButtons(app)["Home"].firstMatch)
        let play = try requireHomeResume(in: app)
        play.tap()

        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 30), "Player never reached playing state")
        pause.tap()
        try require(app.staticTexts["Playback mode: Adaptive stream"])
        let slider = app.sliders["Seek"]
        try require(slider)
        XCTAssertTrue(slider.isHittable, "Timeline slider is not hittable")

        let initial = try waitForPausedTimeline(app, slider, timeout: 15) { reading in
            reading.position <= 1.0 && abs(reading.duration - 60) < 1.0
        }
        capture("Probe Drag Initial Paused")
        XCTAssertFalse(app.buttons["Pause"].exists, "Player must stay paused before timeline input")

        // Drag forward outside the bounded initial 12 second window: fresh
        // reader, anchored offset, authenticated old-reader cleanup and ticks.
        let forwardPlan = try dragPlan(
            slider: slider,
            paused: initial,
            targetSeconds: 33.0,
            label: "forward out-of-window drag"
        )
        captureText("Probe Drag Forward Geometry", forwardPlan.summary)
        captureText("Probe Drag Forward Pre", readingSummary(initial))
        performDrag(slider, plan: forwardPlan)
        let forwardPaused: TimelineReading
        do {
            forwardPaused = try waitForPausedTimeline(app, slider, timeout: 30) { reading in
                reading.position >= 20.0
                    && reading.position <= 50.0
                    && abs(reading.position - initial.position) >= 10.0
            }
        } catch {
            captureText(
                "Probe Drag Forward Post (Failed)",
                "\(String(describing: error)); slider.value=\(String(describing: slider.value)); "
                    + "slider.frame=\(slider.frame)"
            )
            capture("Probe Drag Forward Failed")
            throw error
        }
        captureText("Probe Drag Forward Post", readingSummary(forwardPaused))
        XCTAssertFalse(app.buttons["Pause"].exists, "Forward restart must preserve paused intent")
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "Paused player must expose Play")
        let forwardAfterTicks = try assertMediaAdvances(
            app,
            slider,
            baseline: forwardPaused,
            label: "forward out-of-window drag"
        )
        capture("Probe Forward Out Of Window Drag")

        // Drag backward outside the new bounded window: another fresh reader
        // anchored below it, with the old reader authenticated release.
        let backwardPlan = try dragPlan(
            slider: slider,
            paused: forwardAfterTicks,
            targetSeconds: 12.0,
            label: "backward out-of-window drag"
        )
        captureText("Probe Drag Backward Geometry", backwardPlan.summary)
        captureText("Probe Drag Backward Pre", readingSummary(forwardAfterTicks))
        performDrag(slider, plan: backwardPlan)
        let backwardPaused: TimelineReading
        do {
            backwardPaused = try waitForPausedTimeline(app, slider, timeout: 30) { reading in
                reading.position >= 5.0
                    && reading.position <= 20.0
                    && reading.position <= forwardAfterTicks.position - 10.0
            }
        } catch {
            captureText(
                "Probe Drag Backward Post (Failed)",
                "\(String(describing: error)); slider.value=\(String(describing: slider.value)); "
                    + "slider.frame=\(slider.frame)"
            )
            capture("Probe Drag Backward Failed")
            throw error
        }
        captureText("Probe Drag Backward Post", readingSummary(backwardPaused))
        XCTAssertFalse(app.buttons["Pause"].exists, "Backward restart must preserve paused intent")
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "Paused player must expose Play")
        _ = try assertMediaAdvances(
            app,
            slider,
            baseline: backwardPaused,
            label: "backward out-of-window drag"
        )
        capture("Probe Backward Out Of Window Drag")

        let close = app.buttons["Close player"]
        try require(close)
        close.tap()
        try requireHomeResume(in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }

    @discardableResult
    private func requireHomeResume(
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> XCUIElement {
        let spotlight = app.buttons["home.spotlight.play"]
        try require(spotlight, file: file, line: line)
        XCTAssertEqual(spotlight.label, "Resume, Interstellar", file: file, line: line)
        return spotlight
    }

    private func dragPlan(
        slider: XCUIElement,
        paused: TimelineReading,
        targetSeconds: Double,
        label: String
    ) throws -> DragPlan {
        let frame = slider.frame
        guard frame.width > 100,
              frame.height > 10,
              paused.duration > 0,
              paused.position >= 0,
              targetSeconds > 0,
              targetSeconds < paused.duration
        else {
            throw ProbeError.invalidGeometry(
                "\(label): frame=\(frame) paused=\(paused) target=\(targetSeconds)"
            )
        }
        let thumbInset: CGFloat = 22
        let usableWidth = max(frame.width - thumbInset * 2, 1)
        let pausedCenterSeconds = min(paused.position + 0.5, paused.duration)
        let startX = frame.minX + thumbInset
            + CGFloat(pausedCenterSeconds / paused.duration) * usableWidth
        let endX = frame.minX + thumbInset
            + CGFloat(targetSeconds / paused.duration) * usableWidth
        let startOffset = CGVector(dx: (startX - frame.minX) / frame.width, dy: 0.5)
        let endOffset = CGVector(dx: (endX - frame.minX) / frame.width, dy: 0.5)
        let summary = """
            label=\(label)
            slider.frame=\(frame)
            pausedReading=\(readingSummary(paused))
            targetSeconds=\(targetSeconds)
            thumbInset=\(thumbInset) usableWidth=\(usableWidth)
            computedStartPoint=(x: \(startX), y: \(frame.midY))
            computedEndPoint=(x: \(endX), y: \(frame.midY))
            startNormalizedOffset=(dx: \(startOffset.dx), dy: 0.5)
            endNormalizedOffset=(dx: \(endOffset.dx), dy: 0.5)
            estimatedEndValueInsetMapping=\(targetSeconds)s
            """
        return DragPlan(
            startOffset: startOffset,
            endOffset: endOffset,
            summary: summary
        )
    }

    private func performDrag(_ slider: XCUIElement, plan: DragPlan) {
        let start = slider.coordinate(withNormalizedOffset: plan.startOffset)
        let end = slider.coordinate(withNormalizedOffset: plan.endOffset)
        start.press(forDuration: 0.15, thenDragTo: end)
    }

    private func insideTapPlan(
        slider: XCUIElement,
        paused: TimelineReading,
        windowSeconds: Double
    ) throws -> InsideTapPlan {
        let frame = slider.frame
        guard frame.width > 100,
              frame.height > 10,
              paused.duration > 0,
              paused.position >= 0,
              windowSeconds > 4
        else {
            throw ProbeError.invalidGeometry(
                "frame=\(frame) paused=\(paused) window=\(windowSeconds)"
            )
        }
        // Native slider thumbs sit inside horizontal edge insets. Keep the
        // touch clear of the upper-bound thumb position for the paused second
        // while staying inside the bounded transcoded window under either a
        // full-frame or inset track mapping.
        let thumbInset: CGFloat = 22
        let thumbRadius: CGFloat = 22
        let clearance: CGFloat = 4
        let usableWidth = max(frame.width - thumbInset * 2, 1)
        let pausedUpperBound = min(paused.position + 1.0, paused.duration)
        let thumbCenterX = frame.minX + thumbInset
            + CGFloat(pausedUpperBound / paused.duration) * usableWidth
        let clearTrackX = thumbCenterX + thumbRadius + clearance
        let desiredSeconds = min(8.0, windowSeconds - 4.0)
        let desiredX = frame.minX + thumbInset
            + CGFloat(desiredSeconds / paused.duration) * usableWidth
        let maxSafeSeconds = windowSeconds - 1.5
        let maxSafeX = frame.minX + CGFloat(maxSafeSeconds / paused.duration) * frame.width
        let touchX = min(max(desiredX, clearTrackX), maxSafeX)
        guard touchX > frame.minX + thumbInset,
              touchX < frame.maxX - thumbInset,
              touchX >= clearTrackX,
              touchX <= maxSafeX
        else {
            throw ProbeError.invalidGeometry(
                "no clear track: frame=\(frame) paused=\(paused) window=\(windowSeconds) "
                    + "clearTrackX=\(clearTrackX) desiredX=\(desiredX) maxSafeX=\(maxSafeX)"
            )
        }
        let touchY = frame.midY
        let touchPoint = CGPoint(x: touchX, y: touchY)
        let normalizedDX = (touchX - frame.minX) / frame.width
        let insetMappingSeconds = Double(
            (touchX - frame.minX - thumbInset) / usableWidth
        ) * paused.duration
        let fullFrameMappingSeconds = Double(
            (touchX - frame.minX) / frame.width
        ) * paused.duration
        let summary = """
            slider.frame=\(frame)
            pausedReading=\(readingSummary(paused))
            pausedUpperBoundSeconds=\(pausedUpperBound)
            windowSeconds=\(windowSeconds)
            thumbInset=\(thumbInset) thumbRadius=\(thumbRadius) clearance=\(clearance)
            thumbCenterXUpperBound=\(thumbCenterX) clearTrackX=\(clearTrackX)
            desiredSeconds=\(desiredSeconds) desiredX=\(desiredX)
            maxSafeSeconds=\(maxSafeSeconds) maxSafeX=\(maxSafeX)
            resolvedTouchPoint=(x: \(touchX), y: \(touchY))
            normalizedOffset=(dx: \(normalizedDX), dy: 0.5)
            estimatedValueAtTouchInsetMapping=\(insetMappingSeconds)s
            estimatedValueAtTouchFullFrameMapping=\(fullFrameMappingSeconds)s
            """
        return InsideTapPlan(
            touchPoint: touchPoint,
            normalizedOffset: CGVector(dx: normalizedDX, dy: 0.5),
            summary: summary
        )
    }

    private func readingSummary(_ reading: TimelineReading) -> String {
        "position=\(reading.position)s duration=\(reading.duration)s"
    }

    private func assertMediaAdvances(
        _ app: XCUIApplication,
        _ slider: XCUIElement,
        baseline: TimelineReading,
        label: String
    ) throws -> TimelineReading {
        let play = app.buttons["Play"].firstMatch
        try require(play)
        XCTAssertTrue(play.isHittable, "\(label): Play is not hittable")
        play.tap()
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5), "\(label): playback did not start")
        _ = try waitForPlayingTimeline(app, slider, timeout: 8) { reading in
            reading.position >= baseline.position + 0.75
        }
        pause.tap()
        let paused = try waitForPausedTimeline(app, slider, timeout: 8) { reading in
            reading.position >= baseline.position + 0.75
                && reading.position < baseline.position + 8.0
        }
        XCTAssertGreaterThanOrEqual(
            paused.position,
            baseline.position + 0.75,
            "\(label): media time did not advance from ticks after seek"
        )
        captureText(
            "Probe ticks: \(label)",
            "\(readingSummary(baseline)) -> \(readingSummary(paused))"
        )
        return paused
    }

    private func waitForPausedTimeline(
        _ app: XCUIApplication,
        _ slider: XCUIElement,
        timeout: TimeInterval,
        where predicate: (TimelineReading) -> Bool
    ) throws -> TimelineReading {
        let deadline = Date().addingTimeInterval(timeout)
        var last: TimelineReading?
        while Date() < deadline {
            if slider.exists,
               slider.isHittable,
               !app.buttons["Pause"].exists,
               app.staticTexts["Playback mode: Adaptive stream"].exists,
               let reading = timelineReading(in: app, slider: slider) {
                last = reading
                if predicate(reading) { return reading }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        throw ProbeError.timelineTimeout(
            "paused state not reached; last=\(String(describing: last)) "
                + "slider=\(String(describing: slider.value))"
        )
    }

    private func waitForPlayingTimeline(
        _ app: XCUIApplication,
        _ slider: XCUIElement,
        timeout: TimeInterval,
        where predicate: (TimelineReading) -> Bool
    ) throws -> TimelineReading {
        let deadline = Date().addingTimeInterval(timeout)
        var last: TimelineReading?
        while Date() < deadline {
            if slider.exists, let reading = timelineReading(in: app, slider: slider) {
                last = reading
                if predicate(reading) { return reading }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        throw ProbeError.timelineTimeout(
            "playing timeline did not advance; last=\(String(describing: last)) "
                + "slider=\(String(describing: slider.value))"
        )
    }

    private func timelineReading(
        in app: XCUIApplication,
        slider: XCUIElement
    ) -> TimelineReading? {
        if let raw = slider.value as? String {
            let parts = raw.components(separatedBy: " / ")
            if parts.count == 2,
               let position = clockSeconds(parts[0]),
               let duration = clockSeconds(parts[1]),
               duration > 0 {
                return TimelineReading(position: position, duration: duration)
            }
        }
        let labels = app.staticTexts.allElementsBoundByIndex.map(\.label)
        let clocks = labels.compactMap(clockSeconds)
        guard clocks.count >= 2, let duration = clocks.max(), duration > 0 else {
            return nil
        }
        let positions = clocks.filter { $0 < duration }
        let position = positions.max() ?? 0
        return TimelineReading(position: position, duration: duration)
    }

    private func clockSeconds(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var numbers: [UInt32] = []
        for part in parts {
            guard let number = UInt32(part) else { return nil }
            numbers.append(number)
        }
        switch numbers.count {
        case 2:
            return Double(numbers[0]) * 60 + Double(numbers[1])
        case 3:
            return Double(numbers[0]) * 3600 + Double(numbers[1]) * 60 + Double(numbers[2])
        default:
            return nil
        }
    }

    private func signIn(_ app: XCUIApplication, address: String) throws {
        let server = app.textFields["login.server"]
        let username = app.textFields["Your username"]
        let password = app.secureTextFields.firstMatch
        try require(server)
        try require(username)
        try require(password)
        server.tap()
        server.typeText(address)
        XCTAssertEqual(server.value as? String, address)
        username.tap()
        username.typeText(self.username)
        password.tap()
        password.typeText(self.password + "\n")
        dismissPasswordPromptIfPresent(in: app)
    }

    private func dismissPasswordPromptIfPresent(
        in app: XCUIApplication,
        timeout: TimeInterval = 6
    ) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func promptButton() -> XCUIElement? {
            let appButton = app.buttons["Not Now"]
            if appButton.exists { return appButton }
            let springButton = springboard.buttons["Not Now"]
            if springButton.exists { return springButton }
            return nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        var appeared = false
        while Date() < deadline {
            if promptButton() != nil {
                appeared = true
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        guard appeared else { return }
        for _ in 0..<3 {
            guard let notNow = promptButton() else { return }
            if notNow.isHittable {
                notNow.tap()
            } else {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            if notNow.waitForNonExistence(timeout: 4) { continue }
        }
    }

    private func tabButtons(_ app: XCUIApplication) -> XCUIElementQuery {
        app.tabBars.firstMatch.exists ? app.tabBars.buttons : app.descendants(matching: .any)
    }

    private func require(
        _ element: XCUIElement,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        if !element.waitForExistence(timeout: timeout) {
            XCTFail("Missing element: \(element)", file: file, line: line)
            throw ProbeError.missingElement("\(element)")
        }
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func captureText(_ name: String, _ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
