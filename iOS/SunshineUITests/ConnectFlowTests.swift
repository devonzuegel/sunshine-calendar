import XCTest

/// First run: sample calendars → Connect → grant access → edit a real event.
final class ConnectFlowTests: XCTestCase {
    func testConnectAtRuntimeThenMoveEvent() throws {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .calendar)
        app.launchArguments = ["-SunshineScenario", "day", "-SunshineScrollHour", "8", "-weatherOverlayEnabled", "NO", "-comparisonTimeZones", "()"]
        app.launch()
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10), "Sample mode offers Connect")
        connect.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Allow Full Access' OR label == 'OK' OR label == 'Allow'")).firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 8), "Calendar permission prompt")
        allow.tap()
        // Location is requested right after calendars connect; decline is fine for this test.
        let location = springboard.buttons["Allow While Using App"]
        if location.waitForExistence(timeout: 4) { location.tap() }
        let event = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Standup,'")).firstMatch
        guard event.waitForExistence(timeout: 8) else {
            throw XCTSkip("The simulator calendar has no seeded events; run LiveCalendarTests first.")
        }
        let before = event.label
        let start = event.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.6, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 29)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        let after = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Standup,'")).firstMatch.label
        XCTAssertNotEqual(before, after, "Moving an event works with access granted at runtime")
        if app.buttons["Undo"].exists { app.buttons["Undo"].tap() }
    }
}
