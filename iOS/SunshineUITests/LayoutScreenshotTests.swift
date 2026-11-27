import XCTest

/// Captures layouts that are awkward to reach from the command line (rotation).
final class LayoutScreenshotTests: XCTestCase {
    private func save(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("layout-\(name).png"))
    }

    func testTimeZoneMapPicker() {
        let app = XCUIApplication()
        app.launchArguments = ["-SunshineScenario", "timezones", "-comparisonTimeZones", "()"]
        app.launch()
        let add = app.buttons["Add a comparison time zone"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let map = app.buttons["Map"]
        XCTAssertTrue(map.waitForExistence(timeout: 4))
        map.tap()
        sleep(4)
        save("timezone-map")
    }

    func testNotionSettingsAndQuickAdd() {
        let app = XCUIApplication()
        app.launchArguments = ["-SunshineScenario", "settings"]
        app.launch()
        let notion = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Notion'")).firstMatch
        XCTAssertTrue(notion.waitForExistence(timeout: 8))
        notion.tap()
        sleep(2)
        save("notion-settings")
        app.terminate()

        app.launchArguments = ["-SunshineScenario", "quickadd"]
        app.launch()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Lunch with Sam tomorrow 1pm")
        sleep(2)
        save("quickadd-results")
    }

    func testLandscapeWeek() {
        let app = XCUIApplication()
        app.launchArguments = ["-SunshineScenario", "week", "-SunshineScrollHour", "8", "-weatherOverlayEnabled", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["New event"].waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        save("landscape-week")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
    }
}
