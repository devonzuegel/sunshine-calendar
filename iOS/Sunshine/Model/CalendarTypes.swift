import EventKit
import SwiftUI
import UIKit

// Ported from the Mac app's CalendarModel.swift with UIKit colors.

enum InvitationStatus: String {
    case none, unanswered, accepted, maybe, declined, delegated
    init(participant: EKParticipantStatus) {
        switch participant {
        case .pending: self = .unanswered
        case .accepted: self = .accepted
        case .tentative: self = .maybe
        case .declined: self = .declined
        case .delegated: self = .delegated
        default: self = .none
        }
    }
    var label: String {
        switch self {
        case .none: return ""
        case .unanswered: return "Unanswered"
        case .accepted: return "Accepted"
        case .maybe: return "Maybe"
        case .declined: return "Declined"
        case .delegated: return "Delegated"
        }
    }
}

struct CalendarEntry: Identifiable, Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var calendarID: String
    var color: UIColor
    var allDay = false
    var writable = true
    var recurring = false
    var hasGuests = false
    var invitationStatus: InvitationStatus = .none
    var notes = ""
    var location = ""
    var url = ""
    var declinedGuests: [DeclinedGuest] = []
    var guestResponses = GuestResponseSummary()
    var originalTimeZoneID: String? = nil
    var displayTitle: String {
        let prefix = [.maybe, .declined, .delegated].contains(invitationStatus) ? invitationStatus.label + " · " : ""
        return prefix + title
    }
    var durationMinutes: Int { max(0, Int((end.timeIntervalSince(start) / 60).rounded())) }
    static func == (a: CalendarEntry, b: CalendarEntry) -> Bool {
        a.id == b.id && a.title == b.title && a.start == b.start && a.end == b.end && a.calendarID == b.calendarID
            && a.allDay == b.allDay && a.writable == b.writable && a.notes == b.notes && a.location == b.location
            && a.url == b.url && a.invitationStatus == b.invitationStatus && a.color == b.color
            && a.guestResponses == b.guestResponses && a.recurring == b.recurring && a.hasGuests == b.hasGuests
    }
}

enum CalendarReadOnlyReason: Equatable {
    case subscription
    case birthdays
    case accountAccess(String)
    case unspecified
    static func resolve(type: EKCalendarType, subscribed: Bool, account: String) -> Self {
        if type == .birthday { return .birthdays }
        if subscribed || type == .subscription { return .subscription }
        if type == .calDAV || type == .exchange { return .accountAccess(account) }
        return .unspecified
    }
    var explanation: String {
        switch self {
        case .subscription:
            return "This is a subscribed calendar: its events come from an external feed. Changes must be made at the source that publishes the feed."
        case .birthdays:
            return "These events are generated from birthdays in Contacts. To change one, edit that person’s birthday in Contacts."
        case .accountAccess(let account):
            let name = account.isEmpty ? "This account" : "The “" + account + "” account"
            return name + " gives Sunshine read-only access to this calendar. If it’s shared, check your editing permissions with the calendar’s owner."
        case .unspecified:
            return "iOS marks this calendar as read-only but doesn’t provide a more specific reason. Check its account and sharing settings."
        }
    }
}

struct CalendarSource: Identifiable, Equatable {
    var id: String
    var title: String
    var account: String
    var color: UIColor
    var writable: Bool
    var readOnlyReason: CalendarReadOnlyReason? = nil
    var isMeetingAvailability: Bool {
        let base = title.components(separatedBy: "[").first ?? title
        return base.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() == "meeting availability"
    }
    var isArchived: Bool { title.hasPrefix("- ") }
    var swiftUIColor: Color { Color(uiColor: color) }
}

enum EventRepeat: String, CaseIterable, Identifiable {
    case unchanged, never, daily, weekdays, weekly, biweekly, monthly, yearly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .unchanged: return "Keep existing schedule"
        case .never: return "Never"
        case .daily: return "Every day"
        case .weekdays: return "Every weekday"
        case .weekly: return "Every week"
        case .biweekly: return "Every 2 weeks"
        case .monthly: return "Every month"
        case .yearly: return "Every year"
        }
    }
    var rule: EKRecurrenceRule? {
        switch self {
        case .unchanged, .never: return nil
        case .weekdays:
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, daysOfTheWeek: [.monday, .tuesday, .wednesday, .thursday, .friday].map { EKRecurrenceDayOfWeek($0) }, daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil)
        default:
            let frequency: EKRecurrenceFrequency = self == .daily ? .daily : (self == .monthly ? .monthly : (self == .yearly ? .yearly : .weekly))
            return EKRecurrenceRule(recurrenceWith: frequency, interval: self == .biweekly ? 2 : 1, end: nil)
        }
    }
}

struct EventAttendee: Identifiable, Equatable {
    let id: String
    let name: String
    let email: String?
    let response: InvitationStatus
    let isOrganizer: Bool
    let isCurrentUser: Bool
    static func email(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        return String(url.absoluteString.dropFirst(7)).components(separatedBy: "?").first?.removingPercentEncoding
    }
    var responseLabel: String { isOrganizer ? "Organizer" : (response == .none ? "Unknown" : response.label) }
    var responseIcon: String {
        if isOrganizer { return "person.crop.circle" }
        switch response {
        case .accepted: return "checkmark.circle"
        case .declined: return "xmark.circle"
        case .maybe: return "questionmark.circle"
        case .unanswered: return "clock"
        default: return "person.crop.circle"
        }
    }
}

struct DeclinedGuest: Equatable {
    let id: String
    let name: String
    var initials: String {
        let display = name.split(separator: "@", maxSplits: 1).first.map(String.init) ?? name
        let parts = display.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "_" })
        guard let first = parts.first?.first else { return "?" }
        if parts.count > 1, let last = parts.last?.first { return (String(first) + String(last)).uppercased() }
        return String(first).uppercased()
    }
    static func from(_ attendees: [EventAttendee]) -> [Self] {
        var seen = Set<String>()
        return attendees.filter { !$0.isOrganizer && !$0.isCurrentUser && $0.response == .declined && seen.insert($0.id).inserted }
            .map { Self(id: $0.id, name: $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct GuestResponseSummary: Equatable {
    enum Kind: String, CaseIterable {
        case yes, pending, declined
        var title: String { switch self { case .yes: return "Yes"; case .pending: return "No reply"; case .declined: return "Declined" } }
        var symbol: String { switch self { case .yes: return "checkmark.circle.fill"; case .pending: return "clock"; case .declined: return "xmark.circle" } }
    }
    struct Group: Equatable {
        let kind: Kind
        let names: [String]
    }
    var groups: [Group] = []
    static func from(_ attendees: [EventAttendee]) -> Self {
        var seen = Set<String>(), names: [Kind: [String]] = [:]
        for attendee in attendees where !attendee.isOrganizer && seen.insert(attendee.id).inserted {
            let kind: Kind
            switch attendee.response { case .accepted: kind = .yes; case .unanswered: kind = .pending; case .declined: kind = .declined; default: continue }
            names[kind, default: []].append(attendee.name)
        }
        return Self(groups: Kind.allCases.compactMap { kind in
            guard let values = names[kind], !values.isEmpty else { return nil }
            return Group(kind: kind, names: values.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        })
    }
    var compactLabel: String? {
        guard !groups.isEmpty else { return nil }
        return groups.map { "\($0.names.count)" + ($0.kind == .yes ? "✓" : ($0.kind == .declined ? "✕" : "?")) }.joined(separator: " ")
    }
}

struct EventDraft: Identifiable, Equatable {
    var id = UUID()
    var original: CalendarEntry?
    var title: String = ""
    var start = Date()
    var end = Date().addingTimeInterval(3600)
    var calendarID = ""
    var allDay = false
    var location = ""
    var notes = ""
    var url = ""
    var timeZoneID = TimeZone.current.identifier
    var repeatSchedule: EventRepeat = .never
    /// Notes as loaded, so unchanged HTML notes are written back verbatim.
    var originalNotes: String? = nil
    /// Alerts as minutes before the start (negative = after, e.g. 9am on an all-day event).
    var alerts: [Int] = []
    /// False keeps the event's existing alarms untouched when saving.
    var alertsChanged = false
    /// The event has alarms at fixed dates, which the pickers don't represent.
    var hasCustomAlerts = false
    // EventKit stores all-day ends exclusively; the editor presents the last included date.
    func displayedEndDate(calendar: Calendar) -> Date {
        allDay ? calendar.startOfDay(for: end.addingTimeInterval(-1)) : end
    }
    mutating func setDisplayedEndDate(_ date: Date, calendar: Calendar) {
        end = allDay ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))! : date
    }
    func hasSameContent(as other: EventDraft) -> Bool {
        title == other.title && start == other.start && end == other.end && calendarID == other.calendarID && allDay == other.allDay && location == other.location && notes == other.notes && url == other.url && timeZoneID == other.timeZoneID && repeatSchedule == other.repeatSchedule && alerts == other.alerts
    }
    var eventURL: URL? { Self.parseURL(url) }
    static func parseURL(_ value: String) -> URL? {
        let trimmed = value.trimmed
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let candidate = trimmed.contains(":") ? trimmed : "https://" + trimmed
        guard let parsed = URL(string: candidate), let scheme = parsed.scheme else { return nil }
        if ["http", "https"].contains(scheme.lowercased()), parsed.host?.isEmpty != false { return nil }
        return parsed
    }
}

/// Alert choices, as minutes before the event (all-day alerts are relative to midnight).
enum EventAlertOptions {
    static let timed = [0, 5, 10, 15, 30, 60, 120, 1440, 2880, 10080]
    static let allDay = [-540, 900, 2340, 9540] // 9am on the day, 9am 1/2/7 days before
    static func label(_ minutes: Int, allDay: Bool) -> String {
        if allDay {
            switch minutes {
            case -540: return "On day of event (9am)"
            case 900: return "1 day before (9am)"
            case 2340: return "2 days before (9am)"
            case 9540: return "1 week before"
            default: break
            }
        }
        switch minutes {
        case 0: return "At time of event"
        case ..<0: return "\(EventTimeLabel.duration(minutes: -minutes)) after"
        case 1440: return "1 day before"
        case 2880: return "2 days before"
        case 10080: return "1 week before"
        default: return EventTimeLabel.duration(minutes: minutes) + " before"
        }
    }
    static var lastChoice: [Int] {
        get { UserDefaults.standard.array(forKey: "lastEventAlerts") as? [Int] ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "lastEventAlerts") }
    }
}

struct EventChange {
    var entry: CalendarEntry
    var start: Date
    var end: Date
    var allDay: Bool? = nil
}

enum CalendarNotePreview {
    private static let cache = NSCache<NSString, NSString>()
    static func containsHTML(_ notes: String) -> Bool {
        notes.range(of: "</?[a-z][^>]*>", options: [.regularExpression, .caseInsensitive]) != nil
    }
    static func plainText(_ notes: String) -> String {
        if let saved = cache.object(forKey: notes as NSString) { return saved as String }
        var text = notes.replacingOccurrences(of: #"(?is)<!--.*?-->"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?is)<!DOCTYPE\b(?:[^>"'\[]|"[^"]*"|'[^']*'|\[[\s\S]*?\])*>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?is)<head\b[^>]*>.*?</head\s*>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?is)<\?.*?\?>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?is)<(script|style)\\b[^>]*>.*?</\\1\\s*>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>|</(?:p|div|li|h[1-6]|tr|blockquote)\\s*>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<li\\b[^>]*>", with: "• ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</?[a-z][a-z0-9]*(?:\\s+[^<>]*|\\s*/?)>", with: "", options: .regularExpression)
        let entities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”", "bull": "•"]
        let pattern = try! NSRegularExpression(pattern: "&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);")
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text), let keyRange = Range(match.range(at: 1), in: text) else { continue }
            let key = String(text[keyRange])
            var replacement = entities[key]
            if key.hasPrefix("#") {
                let hex = key.hasPrefix("#x")
                if let value = UInt32(key.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), let scalar = UnicodeScalar(value) { replacement = String(scalar) }
            }
            if let replacement { text.replaceSubrange(range, with: replacement) }
        }
        text = text.replacingOccurrences(of: "\n[ \t]*\n(?:[ \t]*\n)+", with: "\n\n", options: .regularExpression).trimmed
        if !containsHTML(notes),
           let markdown = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            text = String(markdown.characters)
        }
        cache.countLimit = 500
        cache.setObject(text as NSString, forKey: notes as NSString)
        return text
    }
}

enum EventTimeLabel {
    static func originalZoneLabel(for event: CalendarEntry, viewTimeZone: TimeZone) -> String? {
        guard !event.allDay, let identifier = event.originalTimeZoneID,
              let zone = TimeZone(identifier: identifier), zone != viewTimeZone else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let range = string(start: event.start, end: event.end, calendar: calendar, includeDuration: false)
        let abbreviation = zone.abbreviation(for: event.start) ?? zone.identifier
        let generic = ["EST": "ET", "EDT": "ET", "PST": "PT", "PDT": "PT", "CST": "CT", "CDT": "CT", "MST": "MT", "MDT": "MT"]
        let endAbbreviation = zone.abbreviation(for: event.end) ?? abbreviation
        let label = endAbbreviation == abbreviation ? (generic[abbreviation] ?? abbreviation) : abbreviation + "/" + endAbbreviation
        return range + " " + label
    }
    static func string(start: Date, end: Date, calendar: Calendar, includeDuration: Bool = true) -> String {
        var first = CalendarDateFormatting.clock(start, timeZone: calendar.timeZone)
        let last = CalendarDateFormatting.clock(end, timeZone: calendar.timeZone)
        if (first.hasSuffix("am") && last.hasSuffix("am")) || (first.hasSuffix("pm") && last.hasSuffix("pm")) { first.removeLast(2) }
        let range = first + "–" + last
        guard includeDuration else { return range }
        return range + " · " + duration(minutes: max(0, Int((end.timeIntervalSince(start) / 60).rounded())))
    }
    static func duration(minutes total: Int) -> String {
        let hours = total / 60, minutes = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours)h") }
        if minutes > 0 { parts.append("\(minutes)m") }
        return parts.isEmpty ? "<1m" : parts.joined(separator: " ")
    }
}

// MARK: - Layout math shared with the Mac app

struct TimedInterval {
    var id: String
    var start: Date
    var end: Date
}

struct EventColumn {
    var column: Int
    var count: Int
    var span: Int = 1
    var depth: Int = 0
}

enum OverlapLayout {
    // Equal starts share columns; staggered starts overlay with a small inset.
    static func columns(_ items: [TimedInterval]) -> [String: EventColumn] {
        let sorted = items.sorted {
            $0.start == $1.start ? ($0.end == $1.end ? $0.id < $1.id : $0.end > $1.end) : $0.start < $1.start
        }
        var result: [String: EventColumn] = [:]
        var active: [(end: Date, depth: Int)] = []
        var index = 0
        while index < sorted.count {
            let start = sorted[index].start
            var endIndex = index + 1
            while endIndex < sorted.count && sorted[endIndex].start == start { endIndex += 1 }
            active.removeAll { $0.end <= start }
            let occupied = Set(active.map(\.depth))
            var depth = 0
            while occupied.contains(depth) { depth += 1 }
            let band = Array(sorted[index..<endIndex])
            for (column, item) in band.enumerated() {
                result[item.id] = EventColumn(column: column, count: band.count, depth: depth)
            }
            active.append((band.map(\.end).max()!, depth))
            index = endIndex
        }
        return result
    }
}

extension CalendarEntry {
    /// EventKit reports all-day events as midnights in the device's time zone. When the
    /// grid uses a different primary zone, show them on the same calendar dates there.
    func displayInterval(in calendar: Calendar) -> (start: Date, end: Date) {
        guard allDay, calendar.timeZone.identifier != TimeZone.current.identifier else { return (start, end) }
        let device = Calendar.current
        let first = device.dateComponents([.year, .month, .day], from: start)
        let last = device.dateComponents([.year, .month, .day], from: max(start, end.addingTimeInterval(-1)))
        guard let day = calendar.date(from: first), let lastDay = calendar.date(from: last),
              let finish = calendar.date(byAdding: .day, value: 1, to: lastDay) else { return (start, end) }
        return (day, finish)
    }
}

struct AllDaySpan {
    let id: String
    let firstDay: Int
    let endDay: Int
    let row: Int
}

enum AllDayLayout {
    static func spans(_ items: [TimedInterval], weekStart: Date, calendar: Calendar = .current, dayCount: Int = 7) -> [AllDaySpan] {
        let end = calendar.date(byAdding: .day, value: dayCount, to: weekStart)!
        let sorted = items.filter { $0.end > $0.start && $0.start < end && $0.end > weekStart }.sorted {
            $0.start == $1.start ? ($0.end == $1.end ? $0.id < $1.id : $0.end > $1.end) : $0.start < $1.start
        }
        var rowEnds: [Int] = []
        return sorted.map { item in
            let start = max(0, calendar.dateComponents([.day], from: weekStart, to: calendar.startOfDay(for: item.start)).day!)
            let endDay = calendar.startOfDay(for: item.end)
            let rawFinish = calendar.dateComponents([.day], from: weekStart, to: endDay).day! + (item.end > endDay ? 1 : 0)
            let finish = min(dayCount, max(start + 1, rawFinish))
            let row = rowEnds.firstIndex(where: { $0 <= start }) ?? rowEnds.count
            if row == rowEnds.count { rowEnds.append(finish) } else { rowEnds[row] = finish }
            return AllDaySpan(id: item.id, firstDay: start, endDay: finish, row: row)
        }
    }
}

enum CalendarSourceOrder {
    static var names: [String] { UserDefaults.standard.stringArray(forKey: "SunshineCalendarOrder") ?? [] }
    static func rank(_ title: String) -> Int {
        let title = title.trimmed
        return names.firstIndex { name in title == name || title.hasPrefix(name + " ") } ?? names.count
    }
    private static func rainbowKey(_ color: UIColor) -> (Int, CGFloat, CGFloat) {
        let (hue, saturation, brightness) = color.hueKey
        let neutral = saturation < 0.13 || brightness < 0.08
        return (neutral ? 1 : 0, neutral ? 0 : (hue >= 0.97 ? 0 : hue), -brightness)
    }
    static func precedes(_ lhs: CalendarSource, _ rhs: CalendarSource) -> Bool {
        let left = rank(lhs.title), right = rank(rhs.title)
        if left != right { return left < right }
        if lhs.account.caseInsensitiveCompare(rhs.account) == .orderedSame {
            let a = rainbowKey(lhs.color), b = rainbowKey(rhs.color)
            if a != b { return a < b }
        }
        let order = lhs.title.localizedStandardCompare(rhs.title)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }
    static func sorted(_ sources: [CalendarSource]) -> [CalendarSource] {
        sources.sorted {
            if $0.account != $1.account { return $0.account.localizedStandardCompare($1.account) == .orderedAscending }
            return precedes($0, $1)
        }
    }
}

enum CalendarViewMode: String, CaseIterable, Identifiable {
    case day, twoDays, threeDays, fourDays, fiveDays, sixDays, week, month, year
    var id: String { rawValue }
    var dayCount: Int {
        switch self { case .day: return 1; case .twoDays: return 2; case .threeDays: return 3; case .fourDays: return 4; case .fiveDays: return 5; case .sixDays: return 6; default: return 7 }
    }
    var isTimeline: Bool { ![.month, .year].contains(self) }
    var label: String {
        switch self {
        case .day: return "Day"
        case .twoDays: return "2 Days"
        case .threeDays: return "3 Days"
        case .fourDays: return "4 Days"
        case .fiveDays: return "5 Days"
        case .sixDays: return "6 Days"
        case .week: return "Week"
        case .month: return "Month"
        case .year: return "Year"
        }
    }
    var symbol: String {
        switch self {
        case .day: return "1.square"
        case .twoDays: return "2.square"
        case .threeDays: return "3.square"
        case .fourDays: return "4.square"
        case .fiveDays: return "5.square"
        case .sixDays: return "6.square"
        case .week: return "7.square"
        case .month: return "calendar"
        case .year: return "square.grid.3x3"
        }
    }
    static func timeline(days: Int) -> CalendarViewMode {
        switch days { case 1: return .day; case 2: return .twoDays; case 3: return .threeDays; case 4: return .fourDays; case 5: return .fiveDays; case 6: return .sixDays; default: return .week }
    }
}

enum CalendarViewDates {
    static func monthStart(_ date: Date, calendar: Calendar) -> Date { calendar.dateInterval(of: .month, for: date)!.start }
    static func monthGridStart(_ date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: monthStart(date, calendar: calendar))!.start
    }
    static func events(_ entries: [CalendarEntry], on date: Date, calendar: Calendar) -> [CalendarEntry] {
        let start = calendar.startOfDay(for: date), end = calendar.date(byAdding: .day, value: 1, to: start)!
        return entries.filter { let span = $0.displayInterval(in: calendar); return span.start < end && span.end > start }.sorted {
            if $0.allDay != $1.allDay { return $0.allDay }
            return $0.start == $1.start ? $0.title < $1.title : $0.start < $1.start
        }
    }
}
