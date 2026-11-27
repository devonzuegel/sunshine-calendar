import XCTest

/// Exercises EventKit writes against the simulator's own calendar database.
/// Requires calendar access for the app in the simulator, e.g.
/// `xcrun simctl privacy booted grant calendar com.devon.calendarstudio.ios`.
final class LiveCalendarTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-SunshineSeedCalendar", "RESET", "-SunshineScenario", "day", "-SunshineScrollHour", "8", "-weatherOverlayEnabled", "NO", "-comparisonTimeZones", "()"]
        app.launch()
        XCTAssertTrue(app.buttons["New event"].waitForExistence(timeout: 10))
        sleep(2)
        if app.buttons["Connect"].exists {
            // Grant access through the real prompt, then relaunch so the seed runs.
            app.buttons["Connect"].tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let allow = springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Allow Full Access' OR label == 'OK' OR label == 'Allow'")).firstMatch
            if allow.waitForExistence(timeout: 6) { allow.tap() }
            let location = springboard.buttons["Allow While Using App"]
            if location.waitForExistence(timeout: 3) { location.tap() }
            app.terminate()
            app.launch()
            sleep(2)
        }
        try XCTSkipUnless(!app.buttons["Connect"].exists, "Calendar access isn't granted in this simulator")
    }

    private func event(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
    }
    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("live-\(name).png"))
    }

    func testMoveUndoEditDelete() throws {
        let standup = event("Standup")
        XCTAssertTrue(standup.waitForExistence(timeout: 6), "Seeded event should appear")
        XCTAssertTrue(standup.label.contains("9:30–10am"), standup.label)

        // Move one hour later.
        let start = standup.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.6, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 58)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        shot("1-moved")
        XCTAssertTrue(event("Standup").label.contains("10:30–11am"), "Moved in EventKit: \(event("Standup").label)")

        // Undo restores the original time in EventKit.
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 3))
        app.buttons["Undo"].tap()
        sleep(1)
        XCTAssertTrue(event("Standup").label.contains("9:30–10am"), "Undo restored: \(event("Standup").label)")

        // Edit the title through the editor.
        event("Design critique").tap()
        let title = app.descendants(matching: .any)["eventTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        title.typeText(" v2")
        shot("2-editing")
        app.buttons["Save"].tap()
        sleep(1)
        XCTAssertTrue(event("Design critique v2").waitForExistence(timeout: 4), "Renamed event saved")

        // Delete with the selection bar, then undo.
        let lunch = event("Lunch")
        XCTAssertTrue(lunch.waitForExistence(timeout: 3))
        let lunchPoint = lunch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        lunchPoint.press(forDuration: 0.6) // lifts and selects without moving
        sleep(1)
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 3))
        app.buttons["Delete"].tap()
        sleep(1)
        XCTAssertFalse(event("Lunch").exists, "Deleted from EventKit")
        shot("3-deleted")
        app.buttons["Undo"].tap()
        sleep(1)
        let restored = event("Lunch").waitForExistence(timeout: 3)
        shot("3b-after-undo")
        XCTAssertTrue(restored, "Undo recreated the event")
        shot("4-restored")
    }

    func testMoveToBankAndSchedule() throws {
        let focus = event("Focus block")
        XCTAssertTrue(focus.waitForExistence(timeout: 6))
        focus.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 0.6)
        sleep(1)
        XCTAssertTrue(app.buttons["To Bank"].waitForExistence(timeout: 3))
        app.buttons["To Bank"].tap()
        sleep(1)
        XCTAssertFalse(event("Focus block").exists, "Event left the calendar")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bank'")).firstMatch.tap()
        let schedule = app.buttons.matching(NSPredicate(format: "label == 'Schedule'")).firstMatch
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Focus block'")).firstMatch
        let inBank = row.waitForExistence(timeout: 4)
        shot("5-bank")
        XCTAssertTrue(inBank, "Task is in the bank")
        XCTAssertTrue(schedule.waitForExistence(timeout: 3))
        // Schedule the Focus block task (the Schedule button on its row).
        let rowSchedule = app.buttons.matching(NSPredicate(format: "label == 'Schedule'")).allElementsBoundByIndex.min { abs($0.frame.midY - row.frame.midY) < abs($1.frame.midY - row.frame.midY) }
        rowSchedule?.tap()
        let place = app.buttons["Place on Calendar"]
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        place.tap()
        sleep(1)
        XCTAssertTrue(event("Focus block").waitForExistence(timeout: 4), "Scheduled back onto the calendar")
        shot("6-scheduled")
    }
}
