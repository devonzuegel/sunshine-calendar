import Foundation

/// Settings the app shares with its widget extension through the App Group,
/// so widgets match the calendars, time zone and location chosen in the app.
enum SharedSettings {
    /// Derived from the bundle ID so a custom SUNSHINE_BUNDLE_ID keeps working.
    static var groupID: String {
        let bundle = Bundle.main.bundleIdentifier ?? "com.devon.calendarstudio.ios"
        let base = bundle.hasSuffix(".widget") ? String(bundle.dropLast(".widget".count)) : bundle
        return "group." + base
    }
    static var defaults: UserDefaults? { UserDefaults(suiteName: groupID) }
    static let visibleCalendarsKey = "shared.visibleCalendarIDs"
    static let calendarsHiddenKey = "shared.calendarsHidden"
    static let timeZoneKey = "shared.primaryTimeZone"
    static let latitudeKey = "shared.latitude"
    static let longitudeKey = "shared.longitude"

    static var timeZone: TimeZone {
        defaults?.string(forKey: timeZoneKey).flatMap(TimeZone.init(identifier:)) ?? .current
    }
    static var coordinate: (latitude: Double, longitude: Double)? {
        guard let defaults, defaults.object(forKey: latitudeKey) != nil else { return SolarClock.referenceCoordinate(for: timeZone.identifier) }
        return (defaults.double(forKey: latitudeKey), defaults.double(forKey: longitudeKey))
    }
}
