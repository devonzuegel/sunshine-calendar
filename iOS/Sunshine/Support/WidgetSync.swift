import Foundation
import WidgetKit

/// Shares the calendar choices widgets need through the App Group and asks
/// WidgetKit to refresh after changes (debounced, and only when something changed).
@MainActor enum WidgetSync {
    private static var pending: DispatchWorkItem?

    static func publish(visible: Set<String>, hidden: Bool, zoneID: String, live: Bool) {
        guard let defaults = SharedSettings.defaults else { return }
        var changed = false
        if live {
            let ids = Array(visible).sorted()
            if defaults.stringArray(forKey: SharedSettings.visibleCalendarsKey) != ids { defaults.set(ids, forKey: SharedSettings.visibleCalendarsKey); changed = true }
        }
        if defaults.bool(forKey: SharedSettings.calendarsHiddenKey) != hidden { defaults.set(hidden, forKey: SharedSettings.calendarsHiddenKey); changed = true }
        if defaults.string(forKey: SharedSettings.timeZoneKey) != zoneID { defaults.set(zoneID, forKey: SharedSettings.timeZoneKey); changed = true }
        if changed { scheduleReload() }
    }

    static func publish(latitude: Double, longitude: Double) {
        guard let defaults = SharedSettings.defaults else { return }
        defaults.set(latitude, forKey: SharedSettings.latitudeKey)
        defaults.set(longitude, forKey: SharedSettings.longitudeKey)
        scheduleReload()
    }

    /// Events changed: widgets re-read EventKit on their next timeline.
    static func scheduleReload() {
        pending?.cancel()
        let work = DispatchWorkItem { WidgetCenter.shared.reloadAllTimelines() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }
}
