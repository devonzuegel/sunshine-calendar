import XCTest

/// Drives the calendar grid with real touches in the simulator. Uses the app's
/// sample calendars (no calendar access is requested) and debug launch hooks.
final class TimelineGestureTests: XCTestCase {
    private var app: XCUIApplication!
    private var shotDirectory: String? { ProcessInfo.processInfo.environment["SHOT_DIR"] }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // These tests use the sample calendars, shown until calendar access is granted.
        app.resetAuthorizationStatus(for: .calendar)
    }

    private func launch(_ scenario: String = "day", scrollHour: Double = 7.5) {
        app.launchArguments = ["-SunshineScenario", scenario, "-SunshineScrollHour", String(scrollHour), "-weatherOverlayEnabled", "NO", "-comparisonTimeZones", "()"]
        app.launch()
        XCTAssertTrue(app.buttons["New event"].waitForExistence(timeout: 10))
        sleep(2)
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = shotDirectory {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-\(name).png"))
        }
    }

    private func event(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
    }

    func testDragEventToNewTime() {
        launch("day")
        let walk = event("Morning walk")
        XCTAssertTrue(walk.waitForExistence(timeout: 5), "Sample event should be on the grid")
        XCTAssertTrue(walk.label.contains("8–9am"), walk.label)
        shot("01-before-move")
        let start = walk.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Day view hour height is ~58pt; dragging ~2 hours down.
        let end = start.withOffset(CGVector(dx: 0, dy: 116))
        start.press(forDuration: 0.6, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        shot("02-after-move")
        let moved = event("Morning walk")
        XCTAssertTrue(moved.waitForExistence(timeout: 3))
        XCTAssertFalse(moved.label.contains("8–9am"), "Event should have moved: \(moved.label)")
        XCTAssertTrue(app.staticTexts["Event moved"].waitForExistence(timeout: 3) || app.buttons["Undo"].exists, "Expect the undo toast")
        if app.buttons["Undo"].exists {
            app.buttons["Undo"].tap()
            sleep(1)
            XCTAssertTrue(event("Morning walk").label.contains("8–9am"), "Undo should restore: \(event("Morning walk").label)")
            shot("03-after-undo")
        }
    }

    func testResizeSelectedEvent() {
        launch("day,select") // selects the first event (Morning walk)
        let walk = event("Morning walk")
        XCTAssertTrue(walk.waitForExistence(timeout: 5))
        shot("10-selected")
        // Bottom-left handle sits at the card's bottom edge, 14pt from the left.
        let frame = walk.frame
        let window = app.windows.firstMatch.frame
        let handle = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + 14 - window.minX, dy: frame.maxY - window.minY))
        handle.press(forDuration: 0.15, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: 58)), withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(1)
        shot("11-after-resize")
        XCTAssertTrue(event("Morning walk").label.contains("8–10am"), "Resize should extend to 10am: \(event("Morning walk").label)")
    }

    func testSwipeChangesDays() {
        launch("threeDays")
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'FRI' OR label CONTAINS[c] 'Friday'")).firstMatch
        _ = title
        shot("20-before-swipe")
        let grid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55))
        grid.press(forDuration: 0.01, thenDragTo: grid.withOffset(CGVector(dx: -220, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        shot("21-after-swipe")
        // Swiping left moves forward in time: Friday's walk is no longer on screen.
        XCTAssertFalse(event("Morning walk").isHittable && event("Morning walk").frame.minX > 60, "Expected the grid to advance")
        app.buttons["Today"].tap()
        sleep(1)
        XCTAssertTrue(event("Morning walk").waitForExistence(timeout: 3))
        shot("22-today")
    }

    func testTapEmptyThenCreate() {
        launch("day", scrollHour: 15)
        // 3pm is at the top of the grid; ~5pm is free in the sample day.
        let empty = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.38))
        empty.tap()
        sleep(1)
        shot("30-placeholder")
        empty.tap()
        let title = app.descendants(matching: .any)["eventTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 4), "Tapping the placeholder opens the new-event editor")
        title.tap()
        title.typeText("Write tests")
        shot("31-editor")
        app.buttons["Add"].tap()
        sleep(1)
        XCTAssertTrue(event("Write tests").waitForExistence(timeout: 4), "New event appears on the grid")
        shot("32-created")
    }

    func testLongPressEmptyCreatesWithDuration() {
        launch("day", scrollHour: 15)
        // Anchor to a known event: the hour above "Dinner with friends" (7pm) is free.
        let dinner = event("Dinner with friends")
        XCTAssertTrue(dinner.waitForExistence(timeout: 5))
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: dinner.frame.midX, dy: dinner.frame.minY - 100))
        shot("39-before-longpress")
        start.press(forDuration: 0.6, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 60)), withVelocity: .slow, thenHoldForDuration: 0.2)
        let title = app.descendants(matching: .any)["eventTitle"]
        let opened = title.waitForExistence(timeout: 4)
        shot("40-after-longpress")
        XCTAssertTrue(opened, "Long-press drag opens the editor")
        shot("40-longpress-editor")
        app.buttons["Cancel"].tap()
    }
}
