import EventKit
import SwiftUI

/// A calendar event as shown in widgets.
struct AgendaEvent: Identifiable, Hashable {
    let id: String          // matches the app's entry IDs: "calendarItemIdentifier|startEpoch"
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let location: String
    let red: Double
    let green: Double
    let blue: Double
    var color: Color { Color(red: red, green: green, blue: blue) }
    var deepLink: URL? {
        var parts = URLComponents()
        parts.scheme = "sunshine"; parts.host = "event"
        parts.queryItems = [URLQueryItem(name: "id", value: id)]
        return parts.url
    }
}

struct AgendaSnapshot {
    var date: Date
    var authorized: Bool
    var calendar: Calendar
    var events: [AgendaEvent] // the next three days, sorted
    var sunrise: Date?
    var sunset: Date?
    var darkness: [Double]

    /// Timed events still to come today (including ones in progress), then all-day ones.
    var remainingToday: [AgendaEvent] {
        let end = calendar.startOfNextDayShared(date)
        let timed = events.filter { !$0.allDay && $0.end > date && $0.start < end }
        return timed
    }
    var allDayToday: [AgendaEvent] {
        let start = calendar.startOfDay(for: date), end = calendar.startOfNextDayShared(date)
        return events.filter { $0.allDay && $0.start < end && $0.end > start }
    }
    var tomorrow: [AgendaEvent] {
        let start = calendar.startOfNextDayShared(date), end = calendar.date(byAdding: .day, value: 1, to: start)!
        return events.filter { $0.start < end && $0.end > start }
    }
    var next: AgendaEvent? { remainingToday.first ?? tomorrow.first(where: { !$0.allDay }) }
    var dayFraction: Double {
        let start = calendar.startOfDay(for: date)
        return min(1, max(0, date.timeIntervalSince(start) / 86400))
    }
}

extension Calendar {
    func startOfNextDayShared(_ date: Date) -> Date { self.date(byAdding: .day, value: 1, to: startOfDay(for: date))! }
}

enum AgendaLoader {
    /// Reads events with EventKit, honoring the app's visible calendars.
    static func events(from start: Date, days: Int, calendar: Calendar) -> (authorized: Bool, events: [AgendaEvent]) {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return (false, []) }
        let defaults = SharedSettings.defaults
        if defaults?.bool(forKey: SharedSettings.calendarsHiddenKey) == true { return (true, []) }
        let visible = defaults?.stringArray(forKey: SharedSettings.visibleCalendarsKey).map(Set.init)
        let store = EKEventStore()
        let calendars = store.calendars(for: .event).filter { !$0.title.hasPrefix("- ") && (visible?.contains($0.calendarIdentifier) ?? true) }
        guard !calendars.isEmpty else { return (true, []) }
        let end = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: start))!
        let events = store.events(matching: store.predicateForEvents(withStart: calendar.startOfDay(for: start), end: end, calendars: calendars))
        let converted: [AgendaEvent] = events.map(agendaEvent)
        return (true, converted.sorted(by: precedes))
    }

    private static func agendaEvent(_ event: EKEvent) -> AgendaEvent {
        var red: CGFloat = 0.95, green: CGFloat = 0.58, blue: CGFloat = 0.04
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        if let components = event.calendar.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil)?.components, components.count >= 3 {
            red = components[0]; green = components[1]; blue = components[2]
        }
        let id = "\(event.calendarItemIdentifier)|\(event.startDate.timeIntervalSince1970)"
        return AgendaEvent(id: id, title: event.title ?? "Untitled", start: event.startDate, end: event.endDate, allDay: event.isAllDay, location: event.location ?? "", red: Double(red), green: Double(green), blue: Double(blue))
    }

    private static func precedes(_ a: AgendaEvent, _ b: AgendaEvent) -> Bool {
        if a.allDay != b.allDay { return a.allDay }
        if a.start == b.start { return a.title < b.title }
        return a.start < b.start
    }

    static func snapshot(at date: Date, events: [AgendaEvent], authorized: Bool) -> AgendaSnapshot {
        var calendar = Calendar.current
        calendar.timeZone = SharedSettings.timeZone
        var sunrise: Date?, sunset: Date?, darkness: [Double] = []
        if let coordinate = SharedSettings.coordinate {
            (sunrise, sunset) = SolarClock.sunTimes(on: date, latitude: coordinate.latitude, longitude: coordinate.longitude, calendar: calendar)
            darkness = SolarClock.darknessProfile(on: date, latitude: coordinate.latitude, longitude: coordinate.longitude, calendar: calendar)
        }
        return AgendaSnapshot(date: date, authorized: authorized, calendar: calendar, events: events, sunrise: sunrise, sunset: sunset, darkness: darkness)
    }

    static func sample(at date: Date = Date()) -> AgendaSnapshot {
        var calendar = Calendar.current
        calendar.timeZone = SharedSettings.timeZone
        let base = calendar.startOfDay(for: date)
        func at(_ hours: Double) -> Date { base.addingTimeInterval(hours * 3600) }
        let events = [
            AgendaEvent(id: "a", title: "Morning walk", start: at(8), end: at(9), allDay: false, location: "Golden Gate Park", red: 0.2, green: 0.7, blue: 0.35),
            AgendaEvent(id: "b", title: "Project time", start: at(10), end: at(12), allDay: false, location: "", red: 0.0, green: 0.48, blue: 1.0),
            AgendaEvent(id: "c", title: "Lunch with Sam", start: at(12.5), end: at(13.5), allDay: false, location: "Tartine", red: 0.69, green: 0.32, blue: 0.87),
            AgendaEvent(id: "d", title: "Planning", start: at(14), end: at(15), allDay: false, location: "", red: 0.0, green: 0.48, blue: 1.0),
            AgendaEvent(id: "e", title: "Dinner with friends", start: at(19), end: at(21), allDay: false, location: "", red: 0.69, green: 0.32, blue: 0.87)
        ]
        var snapshot = snapshot(at: date, events: events, authorized: true)
        if snapshot.darkness.isEmpty {
            snapshot.darkness = SolarClock.darknessProfile(on: date, latitude: 37.77, longitude: -122.42, calendar: calendar)
        }
        return snapshot
    }
}

enum AgendaFormat {
    static func time(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.component(.minute, from: date) == 0 ? "ha" : "h:mma"
        return formatter.string(from: date).lowercased()
    }
    static func range(_ event: AgendaEvent, calendar: Calendar) -> String {
        if event.allDay { return "All day" }
        var first = time(event.start, calendar: calendar)
        let last = time(event.end, calendar: calendar)
        if (first.hasSuffix("am") && last.hasSuffix("am")) || (first.hasSuffix("pm") && last.hasSuffix("pm")) { first.removeLast(2) }
        return first + "–" + last
    }
    static func compactTime(_ date: Date, calendar: Calendar) -> String {
        time(date, calendar: calendar).replacingOccurrences(of: "am", with: "a").replacingOccurrences(of: "pm", with: "p")
    }
    static func weekday(_ date: Date, calendar: Calendar, full: Bool = false) -> String {
        let formatter = DateFormatter(); formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(full ? "EEEE" : "EEE")
        return formatter.string(from: date).uppercased()
    }
    static func dayNumber(_ date: Date, calendar: Calendar) -> String { String(calendar.component(.day, from: date)) }
    static func relative(until date: Date, from now: Date) -> String {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "now" }
        if minutes < 60 { return "in \(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 || hours >= 3 ? "in \(hours)h" : "in \(hours)h \(rest)m"
    }
}
