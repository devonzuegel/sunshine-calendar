import EventKit
import Foundation

// Ported from the Mac app's EventHistory.swift. Handles are shared by all actions
// affecting an event: restoring a deletion may assign a new EventKit identifier.
final class EventHandle {
    var id: String?
    init(_ id: String) { self.id = id }
}

struct EventRestoration {
    let handle: EventHandle
    let before: EventSnapshot?
    let after: EventSnapshot?
    let span: EKSpan
}

struct CalendarAction {
    let name: String
    let changes: [EventRestoration]
    var bankChanges: [BankRestoration] = []
}

struct EventSnapshot {
    let entry: CalendarEntry
    let draft: EventDraft?
    var location: String?
    var structuredLocation: EKStructuredLocation?
    var notes: String?
    var url: URL?
    var timeZone: TimeZone?
    var alarms: [EKAlarm]?
    var rules: [EKRecurrenceRule]?
    var availability: EKEventAvailability = .notSupported
    var capturesRecurrence = true
    init(entry: CalendarEntry, draft: EventDraft? = nil) {
        self.entry = entry; self.draft = draft
    }
    init(_ event: EKEvent, entry: CalendarEntry, occurrenceOnly: Bool = false) {
        self.entry = entry; self.draft = nil
        location = event.location; notes = event.notes; url = event.url; timeZone = event.timeZone
        structuredLocation = event.structuredLocation?.copy() as? EKStructuredLocation
        alarms = event.alarms?.compactMap { $0.copy() as? EKAlarm }
        capturesRecurrence = !occurrenceOnly
        rules = occurrenceOnly ? nil : event.recurrenceRules?.compactMap { $0.copy() as? EKRecurrenceRule }
        availability = event.availability
    }
    static func detachedLocation(_ source: EKStructuredLocation?) -> EKStructuredLocation? {
        guard let source else { return nil }
        let location = EKStructuredLocation(title: source.title ?? "")
        location.geoLocation = source.geoLocation; location.radius = source.radius
        return location
    }
    static func detachedAlarm(_ source: EKAlarm) -> EKAlarm {
        let alarm = source.absoluteDate.map { EKAlarm(absoluteDate: $0) } ?? EKAlarm(relativeOffset: source.relativeOffset)
        alarm.structuredLocation = detachedLocation(source.structuredLocation)
        alarm.proximity = source.proximity
        return alarm
    }
    func apply(to event: EKEvent, calendar: EKCalendar, detached: Bool = false) {
        event.calendar = calendar; event.title = entry.title
        event.startDate = entry.start; event.endDate = entry.end; event.isAllDay = entry.allDay
        event.timeZone = timeZone; event.location = location
        event.structuredLocation = detached ? Self.detachedLocation(structuredLocation) : structuredLocation?.copy() as? EKStructuredLocation
        event.notes = notes; event.url = url
        event.alarms = detached ? alarms?.map(Self.detachedAlarm) : alarms?.compactMap { $0.copy() as? EKAlarm }
        if capturesRecurrence { event.recurrenceRules = rules?.compactMap { $0.copy() as? EKRecurrenceRule } }
        if availability != .notSupported { event.availability = availability }
    }
    func matches(_ event: EKEvent) -> Bool {
        event.title == entry.title && event.startDate == entry.start && event.endDate == entry.end &&
            event.calendar.calendarIdentifier == entry.calendarID && event.isAllDay == entry.allDay &&
            event.location == location && event.notes == notes && event.url == url
    }
}

final class BankHistoryHandle {
    var current: BankTask?
    init(_ task: BankTask?) { current = task }
}

struct BankRestoration {
    let handle: BankHistoryHandle
    let before: BankTask?
    let after: BankTask?
}
