import XCTest

/// The custom-drawn grid exposes each event to VoiceOver as a button with its time.
final class AccessibilityTests: XCTestCase {
    func testEventsAreExposedToVoiceOver() {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .calendar) // sample calendars
        app.launchArguments = ["-SunshineScenario", "day", "-SunshineScrollHour", "7.5", "-weatherOverlayEnabled", "NO"]
        app.launch()
        let walk = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Morning walk,'")).firstMatch
        XCTAssertTrue(walk.waitForExistence(timeout: 8))
        XCTAssertTrue(walk.label.contains("8–9am"), walk.label)
        XCTAssertGreaterThan(walk.frame.height, 20)
        // Tab bar items have readable labels.
        for title in ["Calendars", "Bank", "Weather", "More"] {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch.exists, title)
        }
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? app.debugDescription.write(to: URL(fileURLWithPath: dir).appendingPathComponent("tree.txt"), atomically: true, encoding: .utf8)
        }
    }
}
