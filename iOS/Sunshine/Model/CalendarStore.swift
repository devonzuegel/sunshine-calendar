import EventKit
import SwiftUI
import UIKit

/// A confirmation the UI should present before a calendar change is saved
/// (repeating events, events with guests, deletions of connected events).
struct PendingConfirmation: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmTitle: String
    var destructive = false
    let action: () -> Void
}

struct StatusToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    var undoable = false
    static func == (a: StatusToast, b: StatusToast) -> Bool { a.id == b.id }
}

/// The iOS counterpart of the Mac app's CalendarModel.
@MainActor final class CalendarStore: ObservableObject {
    // MARK: View state
    @Published private(set) var viewMode: CalendarViewMode = .threeDays
    @Published private(set) var firstVisibleDay: Date
    @Published var anchor = Date()
    @Published private(set) var primaryTimeZoneID = TimeZone.current.identifier
    @Published private(set) var comparisonTimeZones: [String] = []
    @Published private(set) var hiddenComparisonTimeZones: Set<String> = []
    @Published var selectedEventID: String?
    @Published var allDayExpanded = false

    // MARK: Data
    @Published private(set) var sources: [CalendarSource] = []
    @Published private(set) var visible: Set<String> = []
    @Published private(set) var calendarsHidden = false
    @Published private(set) var live = false
    @Published private(set) var connecting = false
    @Published private(set) var revision = 0
    @Published private(set) var creationCalendarID: String?
    @Published private(set) var lastRefresh: Date?
    @Published var message: String?
    @Published var toast: StatusToast?
    @Published var pendingConfirmation: PendingConfirmation?
    @Published private(set) var undoHistory: [CalendarAction] = []
    @Published private(set) var redoHistory: [CalendarAction] = []

    let daylight = DaylightLocation()
    let weather = WeatherOverlay()
    let bank: EventBankStore
    let store = EKEventStore()
    private var readStore = EKEventStore()
    private var observer: NSObjectProtocol?
    private var sampleEntries: [CalendarEntry] = []
    private var sampleDetails: [String: EventDraft] = [:]
    private var loadedRange: DateInterval?
    private var loadedEntries: [CalendarEntry] = []
    private var ekIdentifiers: [String: String] = [:]
    private var knownSources: Set<String> = []
    private var restoredVisibility = false
    private var historyHandles: [String: EventHandle] = [:]
    private var bankHistoryHandles: [UUID: BankHistoryHandle] = [:]
    private var reloadScheduled = false
    private let persist: Bool

    var calendar: Calendar { var result = Calendar.current; result.timeZone = primaryTimeZone; return result }
    var primaryTimeZone: TimeZone { TimeZone(identifier: primaryTimeZoneID) ?? .current }
    var visibleDayCount: Int { viewMode.dayCount }
    var visibleComparisonTimeZones: [String] { comparisonTimeZones.filter { !hiddenComparisonTimeZones.contains($0) } }
    /// Ribbon zones left to right; the primary zone is last, next to the grid.
    var clockZones: [TimeZone] { visibleComparisonTimeZones.compactMap(TimeZone.init(identifier:)) + [primaryTimeZone] }
    var canUndo: Bool { !undoHistory.isEmpty }
    var canRedo: Bool { !redoHistory.isEmpty }
    var undoTitle: String { undoHistory.last.map { "Undo " + $0.name } ?? "Undo" }

    init(bank: EventBankStore? = nil, persist: Bool = true) {
        self.bank = bank ?? EventBankStore()
        self.persist = persist
        let defaults = UserDefaults.standard
        var initialMode: CalendarViewMode = UIDevice.current.userInterfaceIdiom == .pad ? .week : .threeDays
        var zoneID = TimeZone.current.identifier
        if persist {
            if let saved = defaults.string(forKey: "calendarViewMode"), let mode = CalendarViewMode(rawValue: saved) { initialMode = mode }
            if let saved = defaults.string(forKey: "primaryTimeZone"), TimeZone(identifier: saved) != nil { zoneID = saved }
            calendarsHidden = defaults.bool(forKey: "allCalendarsHidden")
            lastRefresh = defaults.object(forKey: "lastSuccessfulCalendarRefresh") as? Date
        }
        viewMode = initialMode
        primaryTimeZoneID = zoneID
        var zoned = Calendar.current; zoned.timeZone = TimeZone(identifier: zoneID) ?? .current
        firstVisibleDay = zoned.startOfDay(for: Date())
        if persist {
            comparisonTimeZones = Array((defaults.stringArray(forKey: "comparisonTimeZones") ?? []).filter { TimeZone(identifier: $0) != nil && $0 != zoneID }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.prefix(2))
            hiddenComparisonTimeZones = Set(defaults.stringArray(forKey: "hiddenComparisonTimeZones") ?? []).intersection(comparisonTimeZones)
        }
        firstVisibleDay = alignedStart(for: Date(), mode: initialMode)
        installSamples()
        self.bank.onHistoryChange = { [weak self] name, before, after in self?.recordBank(name, before: before, after: after) }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleReload() }
        }
        if persist && EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            live = true; knownSources = []; visible = []
            reload(rebuild: true)
        } else {
            reload()
        }
    }

    // MARK: - Sample calendars

    private func installSamples() {
        sources = [
            CalendarSource(id: "work", title: "Work", account: "Preview", color: .systemBlue, writable: true),
            CalendarSource(id: "personal", title: "Personal", account: "Preview", color: .systemPurple, writable: true),
            CalendarSource(id: "health", title: "Health", account: "Preview", color: .systemGreen, writable: true),
            CalendarSource(id: "shared", title: "Subscribed calendar", account: "Preview", color: .systemOrange, writable: false, readOnlyReason: .subscription)
        ]
        visible = Set(sources.map(\.id)); knownSources = visible
        let cal = calendar
        let today = cal.startOfDay(for: Date())
        func date(_ day: Int, _ hour: Double) -> Date {
            cal.date(byAdding: .minute, value: Int(hour * 60), to: cal.date(byAdding: .day, value: day, to: today)!)!
        }
        func event(_ id: String, _ title: String, _ day: Int, _ from: Double, _ to: Double, _ calendarID: String, location: String = "", notes: String = "", invitation: InvitationStatus = .none, guests: GuestResponseSummary = GuestResponseSummary()) -> CalendarEntry {
            let source = sources.first { $0.id == calendarID }!
            return CalendarEntry(id: id, title: title, start: date(day, from), end: date(day, to), calendarID: calendarID, color: source.color, writable: source.writable, hasGuests: !guests.groups.isEmpty, invitationStatus: invitation, notes: notes, location: location, guestResponses: guests)
        }
        let team = GuestResponseSummary(groups: [.init(kind: .yes, names: ["Alex", "Priya"]), .init(kind: .pending, names: ["Jordan"])])
        sampleEntries = [
            event("s-walk", "Morning walk", 0, 8, 9, "health", location: "Golden Gate Park"),
            event("s-project", "Project time", 0, 10, 12, "work", notes: "Draft the launch checklist and review open questions."),
            event("s-lunch", "Lunch with Sam", 0, 12.5, 13.5, "personal", location: "Tartine Manufactory"),
            event("s-planning", "Planning", 0, 14, 15, "work", guests: team),
            event("s-review", "Design review", 0, 14.5, 15.5, "work", invitation: .unanswered),
            event("s-dinner", "Dinner with friends", 0, 19, 21, "personal"),
            event("s-yoga", "Yoga", 1, 7.5, 8.5, "health"),
            event("s-standup", "Team sync", 1, 9.5, 10, "work", guests: team),
            event("s-focus", "Deep work", 1, 10, 12.5, "work"),
            event("s-call", "Call Mom", 1, 18, 18.5, "personal"),
            event("s-market", "Farmers market", 2, 9, 11, "shared", location: "Ferry Building"),
            event("s-run", "Long run", 2, 7, 8, "health"),
            event("s-read", "Reading", 2, 20, 21, "personal"),
            event("s-interview", "Interview loop", 3, 13, 16, "work", invitation: .maybe),
            event("s-community", "Community event", -1, 11, 12, "shared"),
            event("s-retro", "Retro", -1, 15, 16, "work")
        ]
        let conference = sources.first { $0.id == "work" }!
        sampleEntries.append(CalendarEntry(id: "s-offsite", title: "Team offsite", start: date(4, 0), end: date(6, 0), calendarID: conference.id, color: conference.color, allDay: true))
        let personal = sources.first { $0.id == "personal" }!
        sampleEntries.append(CalendarEntry(id: "s-birthday", title: "Maya’s birthday 🎂", start: date(1, 0), end: date(2, 0), calendarID: personal.id, color: personal.color, allDay: true))
    }

    // MARK: - View navigation

    private func alignedStart(for date: Date, mode: CalendarViewMode) -> Date {
        let cal = calendar
        if mode == .week, let week = cal.dateInterval(of: .weekOfYear, for: date) { return week.start }
        return cal.startOfDay(for: date)
    }
    func setView(_ mode: CalendarViewMode) {
        guard mode != viewMode else { return }
        let focus = viewMode.isTimeline ? (calendar.isDate(Date(), inSameDayAs: firstVisibleDay) || !(firstVisibleDay...calendar.addingDays(visibleDayCount, to: firstVisibleDay)).contains(anchor) ? firstVisibleDay : anchor) : anchor
        viewMode = mode
        if persist { UserDefaults.standard.set(mode.rawValue, forKey: "calendarViewMode") }
        if mode.isTimeline {
            let today = calendar.startOfDay(for: Date())
            let reference = calendar.isDate(focus, equalTo: Date(), toGranularity: .month) && !viewMode.isTimeline ? today : focus
            firstVisibleDay = alignedStart(for: reference, mode: mode)
        }
        selectedEventID = nil
        revision += 1
    }
    func jump(to date: Date) {
        anchor = date
        if viewMode.isTimeline { firstVisibleDay = alignedStart(for: date, mode: viewMode) }
        selectedEventID = nil
        revision += 1
    }
    func today() { jump(to: Date()) }
    func navigate(_ steps: Int) {
        if viewMode.isTimeline { scrollDays(steps * visibleDayCount) }
        else { jump(to: calendar.date(byAdding: viewMode == .year ? .year : .month, value: steps, to: anchor)!) }
    }
    /// Continuous horizontal panning settles here, one day at a time.
    func scrollDays(_ days: Int) {
        guard days != 0 else { return }
        firstVisibleDay = calendar.addingDays(days, to: firstVisibleDay)
        anchor = firstVisibleDay
        revision += 1
    }
    func openDay(_ date: Date) {
        anchor = date
        if viewMode.isTimeline { firstVisibleDay = alignedStart(for: date, mode: viewMode); revision += 1 }
        else { setView(.day); firstVisibleDay = calendar.startOfDay(for: date); revision += 1 }
    }
    var titleDate: Date {
        guard viewMode.isTimeline else { return anchor }
        // Name the month that holds most of the visible days.
        return calendar.addingDays(max(0, (visibleDayCount - 1) / 2), to: firstVisibleDay)
    }

    // MARK: - Time zones

    func setPrimaryTimeZone(_ identifier: String) {
        guard TimeZone(identifier: identifier) != nil, identifier != primaryTimeZoneID else { return }
        let old = primaryTimeZoneID
        let visibleDate = calendar.dateComponents([.year, .month, .day], from: firstVisibleDay)
        if let index = comparisonTimeZones.firstIndex(of: identifier) { comparisonTimeZones[index] = old }
        primaryTimeZoneID = identifier
        comparisonTimeZones.removeAll { $0 == identifier }
        saveZones()
        firstVisibleDay = calendar.date(from: visibleDate)!
        loadedRange = nil
        reload()
    }
    func setComparisonZone(_ identifier: String?, at slot: Int) {
        guard (0..<2).contains(slot) else { return }
        if let identifier {
            guard TimeZone(identifier: identifier) != nil, identifier != primaryTimeZoneID else { return }
            if let existing = comparisonTimeZones.firstIndex(of: identifier) {
                if existing != slot, slot < comparisonTimeZones.count { comparisonTimeZones.swapAt(existing, slot) }
            } else if slot < comparisonTimeZones.count { comparisonTimeZones[slot] = identifier }
            else { comparisonTimeZones.append(identifier) }
        } else if slot < comparisonTimeZones.count { comparisonTimeZones.remove(at: slot) }
        hiddenComparisonTimeZones.formIntersection(comparisonTimeZones)
        saveZones(); revision += 1
    }
    func toggleComparisonVisibility(_ identifier: String) {
        guard comparisonTimeZones.contains(identifier) else { return }
        if hiddenComparisonTimeZones.contains(identifier) { hiddenComparisonTimeZones.remove(identifier) } else { hiddenComparisonTimeZones.insert(identifier) }
        saveZones(); revision += 1
    }
    private func saveZones() {
        guard persist else { return }
        UserDefaults.standard.set(primaryTimeZoneID, forKey: "primaryTimeZone")
        UserDefaults.standard.set(comparisonTimeZones, forKey: "comparisonTimeZones")
        UserDefaults.standard.set(Array(hiddenComparisonTimeZones).sorted(), forKey: "hiddenComparisonTimeZones")
    }
    func minuteOfDay(_ date: Date) -> Double {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Double(parts.hour! * 60 + parts.minute!) + Double(parts.second!) / 60
    }
    func dateAtMinute(_ minute: Int, on day: Date) -> Date {
        let cal = calendar
        if minute >= 1440 { return cal.startOfNextDay(day) }
        return cal.date(bySettingHour: max(0, minute) / 60, minute: max(0, minute) % 60, second: 0, of: cal.startOfDay(for: day))!
    }
    func dateLabel(_ date: Date, template: String) -> String {
        CalendarDateFormatting.string(date, timeZone: primaryTimeZone, format: template, localized: true)
    }

    // MARK: - Connection

    func connect() {
        guard !connecting else { return }
        connecting = true
        Task {
            do {
                let allowed: Bool
                if EKEventStore.authorizationStatus(for: .event) == .fullAccess { allowed = true }
                else { allowed = try await store.requestFullAccessToEvents() }
                connecting = false
                guard allowed else {
                    message = "Calendar access wasn’t granted. You can allow full access for Sunshine in Settings → Privacy & Security → Calendars."
                    return
                }
                clearHistory()
                knownSources = []; visible = []; restoredVisibility = false
                live = true
                reload(rebuild: true)
                toast = StatusToast(message: "Connected to your calendars")
                if daylight.enabled || weather.needsData { daylight.refresh() }
            } catch { connecting = false; message = error.localizedDescription }
        }
    }
    var authorizationDenied: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .denied || status == .restricted
    }

    private func scheduleReload() {
        guard live, !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            self.reload(rebuild: true)
        }
    }

    /// Re-reads calendars and invalidates cached events. Event ranges load lazily.
    func reload(rebuild: Bool = false) {
        if live {
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
                live = false; installSamples(); loadedRange = nil; revision += 1; return
            }
            if rebuild { readStore = EKEventStore() }
            let calendars = readStore.calendars(for: .event).filter { !$0.title.hasPrefix("- ") }
            sources = CalendarSourceOrder.sorted(calendars.map {
                CalendarSource(id: $0.calendarIdentifier, title: $0.title, account: $0.source.title, color: UIColor(cgColor: $0.cgColor), writable: $0.allowsContentModifications,
                               readOnlyReason: $0.allowsContentModifications ? nil : CalendarReadOnlyReason.resolve(type: $0.type, subscribed: $0.isSubscribed, account: $0.source.title))
            })
            let ids = Set(sources.map(\.id))
            if !restoredVisibility {
                if let saved = UserDefaults.standard.stringArray(forKey: "visibleCalendarIDs") { visible = Set(saved).intersection(ids) }
                else { visible = defaultVisibleCalendarIDs.intersection(ids) }
                knownSources = ids
                restoredVisibility = true
            }
            let newIDs = ids.subtracting(knownSources)
            visible.formUnion(newIDs.intersection(defaultVisibleCalendarIDs))
            visible.formIntersection(ids); knownSources = ids
            if persist { UserDefaults.standard.set(Array(visible), forKey: "visibleCalendarIDs") }
            lastRefresh = Date()
            if persist { UserDefaults.standard.set(lastRefresh, forKey: "lastSuccessfulCalendarRefresh") }
        }
        loadedRange = nil
        loadedEntries = []
        if let selectedEventID, !entries(from: calendar.addingDays(-7, to: firstVisibleDay), to: calendar.addingDays(14, to: firstVisibleDay)).contains(where: { $0.id == selectedEventID }) {
            self.selectedEventID = nil
        }
        revision += 1
        if persist {
            WidgetSync.publish(visible: visible, hidden: calendarsHidden, zoneID: primaryTimeZoneID, live: live)
            if live { WidgetSync.scheduleReload() }
        }
    }

    // MARK: - Event access

    nonisolated static func key(_ event: EKEvent) -> String {
        "\(event.calendarItemIdentifier)|\(event.startDate.timeIntervalSince1970)"
    }
    nonisolated static func entry(_ event: EKEvent) -> CalendarEntry {
        let attendees = (event.attendees ?? []).map { participant in
            let id = participant.url.absoluteString.lowercased()
            let email = EventAttendee.email(from: participant.url)
            let name = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return EventAttendee(id: id, name: name?.isEmpty == false ? name! : (email ?? "Attendee"), email: email, response: InvitationStatus(participant: participant.participantStatus), isOrganizer: id == event.organizer?.url.absoluteString.lowercased(), isCurrentUser: participant.isCurrentUser)
        }
        let invitation: InvitationStatus = event.organizer?.isCurrentUser == true ? .none : event.attendees?.first(where: { $0.isCurrentUser }).map { InvitationStatus(participant: $0.participantStatus) } ?? .none
        return CalendarEntry(id: key(event), title: event.title ?? "Untitled", start: event.startDate, end: event.endDate, calendarID: event.calendar.calendarIdentifier, color: UIColor(cgColor: event.calendar.cgColor), allDay: event.isAllDay, writable: event.calendar.allowsContentModifications, recurring: event.hasRecurrenceRules || event.isDetached, hasGuests: !(event.attendees ?? []).isEmpty, invitationStatus: invitation, notes: event.notes ?? "", location: event.location ?? event.structuredLocation?.title ?? "", url: event.url?.absoluteString ?? "", declinedGuests: DeclinedGuest.from(attendees), guestResponses: GuestResponseSummary.from(attendees), originalTimeZoneID: event.timeZone?.identifier)
    }

    private func ensureLoaded(from start: Date, to end: Date) {
        if let loadedRange, loadedRange.start <= start, loadedRange.end >= end { return }
        let cal = calendar
        // Load generously so panning rarely needs another read.
        let padStart = cal.addingDays(-21, to: cal.startOfDay(for: start))
        let padEnd = cal.addingDays(28, to: cal.startOfDay(for: end))
        if live {
            let calendars = readStore.calendars(for: .event).filter { !$0.title.hasPrefix("- ") }
            let events = calendars.isEmpty ? [] : readStore.events(matching: readStore.predicateForEvents(withStart: padStart, end: padEnd, calendars: calendars))
            loadedEntries = events.map(Self.entry)
            for event in events { if let identifier = event.eventIdentifier { ekIdentifiers[Self.key(event)] = identifier } }
        } else {
            loadedEntries = sampleEntries.filter { $0.start < padEnd && $0.end > padStart }
        }
        loadedRange = DateInterval(start: padStart, end: padEnd)
    }
    var activeSourceIDs: Set<String> { Set(sources.filter { !$0.isArchived }.map(\.id)) }
    /// Visible events overlapping [start, end).
    func entries(from start: Date, to end: Date) -> [CalendarEntry] {
        guard !calendarsHidden else { return [] }
        ensureLoaded(from: start, to: end)
        let active = activeSourceIDs
        return loadedEntries.filter { $0.start < end && $0.end > start && visible.contains($0.calendarID) && active.contains($0.calendarID) }
    }
    func entry(id: String) -> CalendarEntry? {
        loadedEntries.first { $0.id == id } ?? (live ? nil : sampleEntries.first { $0.id == id })
    }
    func source(id: String) -> CalendarSource? { sources.first { $0.id == id } }

    /// Reads events across a long range off the main thread (year view, search).
    func entriesInBackground(from start: Date, to end: Date) async -> [CalendarEntry] {
        if !live { return sampleEntries.filter { $0.start < end && $0.end > start && visible.contains($0.calendarID) } }
        let visibleIDs = visible, hidden = calendarsHidden
        if hidden { return [] }
        return await Task.detached(priority: .userInitiated) {
            let reader = EKEventStore()
            let calendars = reader.calendars(for: .event).filter { !$0.title.hasPrefix("- ") && visibleIDs.contains($0.calendarIdentifier) }
            guard !calendars.isEmpty else { return [] }
            return reader.events(matching: reader.predicateForEvents(withStart: start, end: end, calendars: calendars)).map { CalendarStore.entry($0) }
        }.value
    }

    private func liveEvent(for item: CalendarEntry) -> EKEvent? {
        if let identifier = ekIdentifiers[item.id], let event = store.event(withIdentifier: identifier), Self.key(event) == item.id { return event }
        let predicate = store.predicateForEvents(withStart: item.start.addingTimeInterval(-1), end: item.end.addingTimeInterval(1), calendars: nil)
        return store.events(matching: predicate).first { Self.key($0) == item.id }
    }
    /// The EventKit event backing an entry, for system views such as invitations.
    func ekEvent(for item: CalendarEntry) -> EKEvent? { live ? liveEvent(for: item) : nil }

    func attendees(for item: CalendarEntry?) -> [EventAttendee] {
        guard let item, live, let event = liveEvent(for: item) else { return [] }
        let organizerURL = event.organizer?.url.absoluteString.lowercased()
        var participants = event.attendees ?? []
        if let organizer = event.organizer, !participants.contains(where: { $0.url.absoluteString.lowercased() == organizerURL }) { participants.insert(organizer, at: 0) }
        var seen: Set<String> = []
        return participants.compactMap { participant in
            let key = participant.url.absoluteString.lowercased()
            guard seen.insert(key).inserted else { return nil }
            let email = EventAttendee.email(from: participant.url)
            let name = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return EventAttendee(id: key, name: name?.isEmpty == false ? name! : (email ?? "Attendee"), email: email, response: InvitationStatus(participant: participant.participantStatus), isOrganizer: key == organizerURL, isCurrentUser: participant.isCurrentUser)
        }.sorted { a, b in a.isOrganizer != b.isOrganizer ? a.isOrganizer : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
    }

    // MARK: - Calendar visibility

    var defaultVisibleCalendarIDs: Set<String> {
        let available = activeSourceIDs
        guard live, let saved = UserDefaults.standard.stringArray(forKey: "defaultVisibleCalendarIDs.v1") else { return available }
        return Set(saved).intersection(available)
    }
    func saveCurrentVisibilityAsDefault() {
        UserDefaults.standard.set(Array(visible), forKey: "defaultVisibleCalendarIDs.v1")
        toast = StatusToast(message: "Saved \(visible.count) calendars as your default")
    }
    func resetVisibilityToDefault() {
        visible = defaultVisibleCalendarIDs
        calendarsHidden = false
        persistVisibility()
    }
    func toggle(_ id: String) {
        guard sources.contains(where: { $0.id == id && !$0.isArchived }) else { return }
        if visible.contains(id) { visible.remove(id) } else { visible.insert(id) }
        persistVisibility()
    }
    func calendarIDs(in account: String) -> Set<String> { Set(sources.filter { $0.account == account && !$0.isArchived }.map(\.id)) }
    func toggleGroup(_ account: String) {
        let ids = calendarIDs(in: account)
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: visible) { visible.subtract(ids) } else { visible.formUnion(ids) }
        persistVisibility()
    }
    func toggleAllHidden() {
        calendarsHidden.toggle()
        if persist {
            UserDefaults.standard.set(calendarsHidden, forKey: "allCalendarsHidden")
            WidgetSync.publish(visible: visible, hidden: calendarsHidden, zoneID: primaryTimeZoneID, live: live)
        }
        revision += 1
    }
    private func persistVisibility() {
        if live && persist { UserDefaults.standard.set(Array(visible), forKey: "visibleCalendarIDs") }
        if persist { WidgetSync.publish(visible: visible, hidden: calendarsHidden, zoneID: primaryTimeZoneID, live: live) }
        if let selectedEventID, let item = entry(id: selectedEventID), !visible.contains(item.calendarID) { self.selectedEventID = nil }
        revision += 1
    }
    var accounts: [String] { Array(Set(sources.filter { !$0.isArchived }.map(\.account))).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    var creationCalendar: CalendarSource? {
        let editable = sources.filter { $0.writable && !$0.isArchived }
        let remembered = creationCalendarID ?? UserDefaults.standard.string(forKey: "lastCreationCalendarID")
        return editable.first(where: { $0.id == remembered }) ?? editable.first(where: { visible.contains($0.id) }) ?? editable.first
    }
    func rememberCreationCalendar(_ id: String) {
        guard sources.contains(where: { $0.id == id && $0.writable }) else { return }
        creationCalendarID = id
        if persist { UserDefaults.standard.set(id, forKey: "lastCreationCalendarID") }
    }
    func select(_ id: String?) {
        selectedEventID = id
        if let id, let item = entry(id: id), item.writable { rememberCreationCalendar(item.calendarID) }
    }

    // MARK: - Drafts

    func newDraft(at date: Date? = nil, minutes: Int = 60, allDay: Bool = false) -> EventDraft? {
        guard let source = creationCalendar else { message = live ? "No editable calendars are available." : "Connect your calendars to create events, or try the sample calendars."; return nil }
        let cal = calendar
        if allDay {
            let local = Calendar.current
            let day = local.date(from: cal.dateComponents([.year, .month, .day], from: date ?? firstVisibleDay))!
            return EventDraft(start: day, end: local.date(byAdding: .day, value: 1, to: day)!, calendarID: source.id, allDay: true, timeZoneID: "")
        }
        let start: Date
        if let date { start = date }
        else {
            // Next quarter hour today, or 9am on another visible day.
            let visibleEnd = cal.addingDays(visibleDayCount, to: firstVisibleDay)
            let showingToday = !viewMode.isTimeline || (Date() >= firstVisibleDay && Date() < visibleEnd)
            start = showingToday ? cal.roundedUp(Date(), minutes: 15) : cal.date(bySettingHour: 9, minute: 0, second: 0, of: firstVisibleDay)!
        }
        // New events start with the alerts chosen most recently.
        let alerts = EventAlertOptions.lastChoice.filter { EventAlertOptions.timed.contains($0) }
        return EventDraft(start: start, end: start.addingTimeInterval(Double(minutes) * 60), calendarID: source.id, timeZoneID: primaryTimeZoneID, alerts: alerts, alertsChanged: !alerts.isEmpty)
    }
    func draft(for event: CalendarEntry) -> EventDraft {
        if !live, var saved = sampleDetails[event.id] { saved.original = event; saved.id = UUID(); return saved }
        let ek = live ? liveEvent(for: event) : nil
        let notes = ek?.notes ?? event.notes
        let alarms = ek?.alarms ?? []
        let alerts = alarms.compactMap { Self.isCustomAlarm($0) ? nil : Int((-$0.relativeOffset / 60).rounded()) }
        return EventDraft(original: event, title: event.title, start: event.start, end: event.end, calendarID: event.calendarID, allDay: event.allDay, location: ek?.location ?? event.location, notes: notes, url: ek?.url?.absoluteString ?? event.url, timeZoneID: ek?.timeZone?.identifier ?? (event.allDay ? "" : primaryTimeZoneID), repeatSchedule: event.recurring ? .unchanged : .never, originalNotes: notes, alerts: alerts, hasCustomAlerts: alarms.contains(where: Self.isCustomAlarm))
    }
    /// Alarms the pickers can't represent (fixed dates, arriving/leaving a place); always kept.
    nonisolated static func isCustomAlarm(_ alarm: EKAlarm) -> Bool { alarm.absoluteDate != nil || alarm.proximity != .none }

    // MARK: - Saving

    /// Saves a draft. For a repeating event, `span` chooses this occurrence or future ones.
    @discardableResult func save(_ draft: EventDraft, span requestedSpan: EKSpan = .thisEvent) -> Bool {
        guard draft.original?.writable != false else { return false }
        guard !draft.title.trimmed.isEmpty, draft.end > draft.start else { message = "Enter a title and an end time after the start time."; return false }
        guard draft.url.trimmed.isEmpty || draft.eventURL != nil else { message = "Enter a valid URL, such as https://example.com."; return false }
        // Making a one-off event repeat is a series change too, so undo can remove the rule.
        let makesRepeating = draft.original.map { !$0.recurring } == true && draft.repeatSchedule != .never && draft.repeatSchedule != .unchanged
        let changesSeries = (draft.original?.recurring == true && (draft.repeatSchedule != .unchanged || requestedSpan == .futureEvents)) || makesRepeating
        do {
            var before: [EventSnapshot] = []
            var after: [EventSnapshot] = []
            if live {
                guard let ekCalendar = store.calendar(withIdentifier: draft.calendarID), ekCalendar.allowsContentModifications else { message = "Choose an editable calendar."; return false }
                let event: EKEvent
                if let original = draft.original {
                    guard let existing = liveEvent(for: original), existing.refresh(), existing.startDate == original.start, existing.endDate == original.end else { message = "This event changed elsewhere. Close the editor and open it again."; return false }
                    event = existing
                } else { event = EKEvent(eventStore: store) }
                if draft.original != nil { before = [EventSnapshot(event, entry: Self.entry(event), occurrenceOnly: !changesSeries)] }
                event.title = draft.title.trimmed; event.calendar = ekCalendar; event.startDate = draft.start; event.endDate = draft.end; event.isAllDay = draft.allDay
                event.location = draft.location.trimmed.isEmpty ? nil : draft.location
                if draft.notes != (draft.originalNotes.map { CalendarNotePreview.containsHTML($0) ? CalendarNotePreview.plainText($0) : $0 } ?? "") || draft.originalNotes == nil {
                    event.notes = draft.notes.isEmpty ? nil : draft.notes
                }
                event.url = draft.eventURL
                event.timeZone = draft.allDay ? nil : TimeZone(identifier: draft.timeZoneID)
                if draft.alertsChanged {
                    let kept = (event.alarms ?? []).filter(Self.isCustomAlarm)
                    let alarms = kept + draft.alerts.map { EKAlarm(relativeOffset: TimeInterval(-$0 * 60)) }
                    event.alarms = alarms.isEmpty ? nil : alarms
                }
                if draft.repeatSchedule != .unchanged { event.recurrenceRules = draft.repeatSchedule.rule.map { [$0] } }
                try store.save(event, span: changesSeries ? .futureEvents : .thisEvent, commit: true)
                after = [EventSnapshot(event, entry: Self.entry(event), occurrenceOnly: draft.original != nil && !changesSeries)]
            } else {
                guard let source = sources.first(where: { $0.id == draft.calendarID }) else { return false }
                let item = CalendarEntry(id: draft.original?.id ?? UUID().uuidString, title: draft.title.trimmed, start: draft.start, end: draft.end, calendarID: draft.calendarID, color: source.color, allDay: draft.allDay, writable: source.writable, notes: draft.notes, location: draft.location, url: draft.url, originalTimeZoneID: draft.allDay ? nil : draft.timeZoneID)
                if let old = sampleEntries.first(where: { $0.id == item.id }) { before = [EventSnapshot(entry: old, draft: sampleDetails[old.id])] }
                sampleEntries.removeAll { $0.id == item.id }; sampleEntries.append(item)
                var stored = draft; stored.original = item
                sampleDetails[item.id] = stored
                after = [EventSnapshot(entry: item, draft: stored)]
            }
            let span: EKSpan = changesSeries || (draft.original == nil && draft.repeatSchedule != .never) ? .futureEvents : .thisEvent
            record(draft.original == nil ? "Add Event" : "Edit Event", before: before, after: after, span: span)
            if draft.alertsChanged && !draft.allDay && persist { EventAlertOptions.lastChoice = draft.alerts }
            rememberCreationCalendar(draft.calendarID)
            reload(rebuild: true)
            if let saved = after.last?.entry { selectedEventID = draft.original == nil ? nil : saved.id }
            toast = StatusToast(message: draft.original == nil ? "Event added" : "Event saved", undoable: true)
            return true
        } catch {
            store.reset(); reload(rebuild: true); message = error.localizedDescription; return false
        }
    }

    func needsConfirmation(_ items: [CalendarEntry]) -> Bool { live && items.contains { $0.recurring || $0.hasGuests } }

    /// Moves or resizes events, validating the whole group before committing.
    @discardableResult func apply(_ changes: [EventChange], actionName: String) -> Bool {
        var before: [EventSnapshot] = [], after: [EventSnapshot] = []
        do {
            if live {
                var resolved: [(EventChange, EKEvent)] = []
                for change in changes {
                    guard let event = liveEvent(for: change.entry), event.calendar.allowsContentModifications,
                          event.startDate == change.entry.start, event.endDate == change.entry.end else {
                        throw NSError(domain: "Sunshine", code: 1, userInfo: [NSLocalizedDescriptionKey: "An event changed or is no longer editable. Nothing was saved."])
                    }
                    resolved.append((change, event))
                }
                before = resolved.map { EventSnapshot($0.1, entry: Self.entry($0.1), occurrenceOnly: true) }
                for (change, event) in resolved {
                    if let allDay = change.allDay { event.isAllDay = allDay }
                    event.startDate = change.start; event.endDate = change.end
                    try store.save(event, span: .thisEvent, commit: false)
                }
                try store.commit()
                after = resolved.map { EventSnapshot($0.1, entry: Self.entry($0.1), occurrenceOnly: true) }
            } else {
                for change in changes {
                    guard let index = sampleEntries.firstIndex(where: { $0.id == change.entry.id }) else { continue }
                    before.append(EventSnapshot(entry: sampleEntries[index], draft: sampleDetails[change.entry.id]))
                    sampleEntries[index].start = change.start; sampleEntries[index].end = change.end
                    if let allDay = change.allDay { sampleEntries[index].allDay = allDay }
                    if var details = sampleDetails[change.entry.id] { details.start = change.start; details.end = change.end; sampleDetails[change.entry.id] = details }
                    after.append(EventSnapshot(entry: sampleEntries[index], draft: sampleDetails[change.entry.id]))
                }
            }
            record(actionName, before: before, after: after)
            reload(rebuild: true)
            if let last = after.last { selectedEventID = last.entry.id }
            toast = StatusToast(message: actionName == "Resize Event" ? "Event resized" : "Event moved", undoable: true)
            return true
        } catch {
            store.reset(); reload(rebuild: true)
            message = "Couldn’t save the change. \(error.localizedDescription)"
            return false
        }
    }
    /// Move a single event, asking first when it repeats or has guests.
    func move(_ item: CalendarEntry, to start: Date, end: Date, allDay: Bool? = nil, actionName: String = "Move Event") {
        guard item.writable else { message = "Read-only events can’t be changed."; return }
        guard start != item.start || end != item.end || (allDay != nil && allDay != item.allDay) else { return }
        let change = EventChange(entry: item, start: start, end: end, allDay: allDay)
        if needsConfirmation([item]) {
            pendingConfirmation = PendingConfirmation(title: actionName == "Resize Event" ? "Change this event’s duration?" : "Move this event?",
                message: (item.recurring ? "Only this occurrence of the repeating event will change. " : "") + (item.hasGuests ? "Guests may receive an update." : ""),
                confirmTitle: actionName == "Resize Event" ? "Save Change" : "Move Event") { [weak self] in
                _ = self?.apply([change], actionName: actionName)
            }
            revision += 1 // restore the original position until confirmed
        } else {
            apply([change], actionName: actionName)
        }
    }

    func delete(_ item: CalendarEntry, span: EKSpan = .thisEvent) {
        guard item.writable else { message = "Read-only calendar events can’t be deleted."; return }
        do {
            var deleted: [EventSnapshot] = []
            if live {
                guard let event = liveEvent(for: item), event.calendar.allowsContentModifications else {
                    throw NSError(domain: "Sunshine", code: 5, userInfo: [NSLocalizedDescriptionKey: "The event changed or is no longer editable."])
                }
                var snapshot = EventSnapshot(event, entry: Self.entry(event), occurrenceOnly: span == .thisEvent)
                if span == .futureEvents { snapshot.rules = remainingRules(for: event) }
                deleted = [snapshot]
                try store.remove(event, span: span, commit: true)
            } else {
                deleted = [EventSnapshot(entry: item, draft: sampleDetails[item.id])]
                sampleEntries.removeAll { $0.id == item.id }
            }
            record("Delete Event", before: deleted, after: [], span: span)
            selectedEventID = nil
            reload(rebuild: true)
            toast = StatusToast(message: "Event deleted", undoable: true)
        } catch {
            store.reset(); reload(rebuild: true)
            message = "Couldn’t delete the event. " + error.localizedDescription
        }
    }

    /// For undoing "delete future events": a count-limited rule ("10 times") would
    /// recreate too many occurrences from the middle of the series, so end it on the
    /// date of the series' last remaining occurrence instead.
    private func remainingRules(for event: EKEvent) -> [EKRecurrenceRule]? {
        guard let rules = event.recurrenceRules, !rules.isEmpty else { return nil }
        return rules.map { rule in
            guard let count = rule.recurrenceEnd?.occurrenceCount, count > 0 else { return rule.copy() as? EKRecurrenceRule ?? rule }
            let start: Date = event.startDate
            let horizon: Date = Calendar.current.date(byAdding: .year, value: 4, to: start) ?? start
            let occurrences = store.events(matching: store.predicateForEvents(withStart: start, end: horizon, calendars: [event.calendar]))
                .filter { $0.calendarItemIdentifier == event.calendarItemIdentifier }
            let last: Date = occurrences.compactMap { $0.startDate }.max() ?? start
            return EKRecurrenceRule(recurrenceWith: rule.frequency, interval: rule.interval, daysOfTheWeek: rule.daysOfTheWeek, daysOfTheMonth: rule.daysOfTheMonth, monthsOfTheYear: rule.monthsOfTheYear, weeksOfTheYear: rule.weeksOfTheYear, daysOfTheYear: rule.daysOfTheYear, setPositions: rule.setPositions, end: EKRecurrenceEnd(end: last))
        }
    }

    func duplicate(_ item: CalendarEntry) {
        var copy = draft(for: item)
        copy.original = nil; copy.id = UUID(); copy.repeatSchedule = .never
        copy.alertsChanged = !copy.alerts.isEmpty
        copy.originalNotes = nil // a new event: write the notes
        copy.hasCustomAlerts = false
        if !(sources.first(where: { $0.id == copy.calendarID })?.writable ?? false), let fallback = creationCalendar { copy.calendarID = fallback.id }
        let length = item.end.timeIntervalSince(item.start)
        if !item.allDay {
            copy.start = item.end
            copy.end = item.end.addingTimeInterval(length)
        }
        if save(copy) { toast = StatusToast(message: "Event duplicated", undoable: true) }
    }

    // MARK: - Undo / redo (ported from the Mac app)

    private func clearHistory() { undoHistory = []; redoHistory = []; historyHandles = [:]; bankHistoryHandles = [:] }
    private func handle(for id: String) -> EventHandle {
        if let existing = historyHandles[id] { return existing }
        let handle = EventHandle(id); historyHandles[id] = handle; return handle
    }
    private func record(_ name: String, before: [EventSnapshot], after: [EventSnapshot], span: EKSpan = .thisEvent) {
        let count = max(before.count, after.count)
        guard count > 0 else { return }
        let changes = (0..<count).map { index -> EventRestoration in
            let old = index < before.count ? before[index] : nil
            let new = index < after.count ? after[index] : nil
            let handle = self.handle(for: old?.entry.id ?? new!.entry.id)
            handle.id = new?.entry.id
            if let new { historyHandles[new.entry.id] = handle }
            return EventRestoration(handle: handle, before: old, after: new, span: span)
        }
        undoHistory.append(CalendarAction(name: name, changes: changes))
        if undoHistory.count > 50 { undoHistory.removeFirst() }
        redoHistory = []
    }
    private func bankRestoration(before: BankTask?, after: BankTask?) -> BankRestoration {
        let id = before?.id ?? after!.id
        let handle = bankHistoryHandles[id] ?? BankHistoryHandle(after)
        handle.current = after
        bankHistoryHandles[id] = handle
        if let after { bankHistoryHandles[after.id] = handle }
        return BankRestoration(handle: handle, before: before, after: after)
    }
    private func recordBank(_ name: String, before: BankTask?, after: BankTask?) {
        undoHistory.append(CalendarAction(name: name, changes: [], bankChanges: [bankRestoration(before: before, after: after)]))
        redoHistory = []
    }
    func undo() {
        guard let action = undoHistory.last, restore(action, undo: true) else { return }
        undoHistory.removeLast(); redoHistory.append(action)
        toast = StatusToast(message: action.name + " undone")
        Haptics.tap()
    }
    func redo() {
        guard let action = redoHistory.last, restore(action, undo: false) else { return }
        redoHistory.removeLast(); undoHistory.append(action)
        toast = StatusToast(message: action.name + " restored")
    }
    private func restore(_ action: CalendarAction, undo: Bool) -> Bool {
        var restoredBank: [BankRestoration] = []
        do {
            for change in action.bankChanges { try bank.validateRestoration(change) }
            var staged: [(EventRestoration, EKEvent?)] = []
            for change in action.changes {
                let expected = undo ? change.after : change.before
                let desired = undo ? change.before : change.after
                if live {
                    var current: EKEvent?
                    if let expected {
                        let predicate = store.predicateForEvents(withStart: expected.entry.start.addingTimeInterval(-1), end: expected.entry.end.addingTimeInterval(1), calendars: nil)
                        current = store.events(matching: predicate).first { Self.key($0) == change.handle.id }
                        guard let current, expected.matches(current), current.calendar.allowsContentModifications else {
                            throw historyError("The event changed in another app or is no longer editable.")
                        }
                    }
                    if let desired {
                        guard let ekCalendar = store.calendar(withIdentifier: desired.entry.calendarID), ekCalendar.allowsContentModifications else {
                            throw historyError("The original calendar is unavailable or read-only.")
                        }
                        staged.append((change, current ?? EKEvent(eventStore: store)))
                    } else { staged.append((change, current)) }
                } else if let expected {
                    guard let current = sampleEntries.first(where: { $0.id == change.handle.id }),
                          current.start == expected.entry.start, current.end == expected.entry.end else {
                        throw historyError("The event changed. Refresh before trying again.")
                    }
                }
            }
            for change in action.bankChanges {
                try bank.restore(change, undo: undo); restoredBank.append(change)
                if let current = change.handle.current { bankHistoryHandles[current.id] = change.handle }
            }
            if live {
                for (change, event) in staged {
                    let desired = undo ? change.before : change.after
                    if let desired, let event {
                        // Recreated events get freshly built alarms/locations: copies can
                        // stay bound to the deleted original and make the save fail.
                        let recreated = event.eventIdentifier == nil || (undo ? change.after == nil : change.before == nil)
                        desired.apply(to: event, calendar: store.calendar(withIdentifier: desired.entry.calendarID)!, detached: recreated)
                        try store.save(event, span: recreated ? .thisEvent : change.span, commit: false)
                    } else if let event { try store.remove(event, span: change.span, commit: false) }
                }
                try store.commit()
                for (change, event) in staged {
                    let desired = undo ? change.before : change.after
                    change.handle.id = desired == nil ? nil : event.map(Self.key)
                    if let id = change.handle.id { historyHandles[id] = change.handle }
                }
            } else {
                for change in action.changes {
                    if let id = change.handle.id { sampleEntries.removeAll { $0.id == id }; sampleDetails.removeValue(forKey: id) }
                    if let desired = undo ? change.before : change.after {
                        sampleEntries.append(desired.entry); sampleDetails[desired.entry.id] = desired.draft
                        change.handle.id = desired.entry.id
                    } else { change.handle.id = nil }
                }
            }
            reload(rebuild: true)
            selectedEventID = action.changes.compactMap { $0.handle.id }.first
            return true
        } catch {
            if live { store.reset() }
            for change in restoredBank.reversed() { try? bank.restore(change, undo: !undo) }
            reload(rebuild: true)
            message = "Couldn’t " + (undo ? "undo" : "redo") + " this change. " + error.localizedDescription
            return false
        }
    }
    private func historyError(_ text: String) -> NSError { NSError(domain: "CalendarUndo", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }

    // MARK: - Event Bank

    func calendar(for task: BankTask) -> CalendarSource? {
        let available = sources.filter { $0.writable && !$0.isArchived }
        if let exact = available.first(where: { $0.id == task.calendarID }) { return exact }
        let matches = available.filter { $0.title == task.calendarTitle && $0.account == task.account }
        return matches.count == 1 ? matches[0] : nil
    }
    func canSchedule(_ task: BankTask) -> Bool { task.state == .pending && calendar(for: task) != nil }

    @discardableResult func scheduleBankTask(_ id: UUID, at date: Date) -> Bool {
        // Sample calendars never touch the (possibly shared) bank folder.
        guard live else { message = "Connect your calendars before scheduling tasks."; return false }
        guard let task = bank.records[id], task.state == .pending else { message = "This task is no longer in the bank."; return false }
        guard let source = calendar(for: task) else { message = "Choose an editable calendar for this task first."; return false }
        let previous = task
        if !live {
            // Preview mode: create a sample event and remove the task from the bank.
            let item = CalendarEntry(id: UUID().uuidString, title: task.title, start: date, end: date.addingTimeInterval(Double(task.minutes) * 60), calendarID: source.id, color: source.color, notes: task.notes, url: task.url ?? "")
            do {
                try bank.didSchedule(id, at: date, eventID: item.id)
                sampleEntries.append(item)
                record("Schedule Bank Task", before: [], after: [EventSnapshot(entry: item)])
                undoHistory[undoHistory.count - 1].bankChanges = [bankRestoration(before: previous, after: bank.records[id])]
                reload(); selectedEventID = item.id
                toast = StatusToast(message: "Scheduled “\(task.title)”", undoable: true)
                return true
            } catch { message = error.localizedDescription; return false }
        }
        var snapshot: EventSnapshot?
        do {
            try bank.schedule(id, at: date) { task in
                guard let ekCalendar = self.store.calendar(withIdentifier: source.id), ekCalendar.allowsContentModifications else {
                    throw NSError(domain: "EventBank", code: 2, userInfo: [NSLocalizedDescriptionKey: "Choose an available, editable calendar for this task."])
                }
                let event = EKEvent(eventStore: self.store)
                event.title = task.title
                event.startDate = date
                event.endDate = date.addingTimeInterval(Double(task.minutes) * 60)
                event.calendar = ekCalendar
                event.notes = task.notes.isEmpty ? nil : task.notes
                event.url = task.url.flatMap(URL.init(string:))
                try self.store.save(event, span: .thisEvent, commit: true)
                self.visible.insert(source.id)
                snapshot = EventSnapshot(event, entry: Self.entry(event))
                return event.eventIdentifier
            }
            if let snapshot {
                record("Schedule Bank Task", before: [], after: [snapshot])
                undoHistory[undoHistory.count - 1].bankChanges = [bankRestoration(before: previous, after: bank.records[id])]
                selectedEventID = snapshot.entry.id
            }
            reload(rebuild: true)
            toast = StatusToast(message: "Scheduled “\(task.title)”", undoable: true)
            return true
        } catch {
            if bank.records[id]?.state == .scheduled {
                reload(rebuild: true)
                message = "The event is on your calendar. Its removal from the bank will sync when the folder is available again."
                return true
            }
            store.reset()
            message = "Couldn’t schedule the task. It is still in the bank. \(error.localizedDescription)"
            return false
        }
    }

    /// Unschedules a timed event into the Event Bank, keeping its details.
    /// Repeating events and events with guests are confirmed first, as on the Mac.
    @discardableResult func moveToBank(_ item: CalendarEntry, categoryID: UUID? = nil, confirmed: Bool = false) -> Bool {
        guard live else { message = "Connect your calendars to use the Event Bank."; return false }
        guard item.writable, !item.allDay, bank.ready else { message = "Only editable timed events can move to the Event Bank."; return false }
        if needsConfirmation([item]) && !confirmed {
            pendingConfirmation = PendingConfirmation(
                title: "Move this event to the Event Bank?",
                message: (item.recurring ? "Only this occurrence of the repeating event is removed. " : "") + (item.hasGuests ? "Removing an event with guests may send them a cancellation. Undo restores the event’s details but can’t restore invitations or retract cancellations." : ""),
                confirmTitle: "Move to Bank", destructive: item.hasGuests) { [weak self] in
                self?.moveToBank(item, categoryID: categoryID, confirmed: true)
            }
            return false
        }
        guard let source = sources.first(where: { $0.id == item.calendarID && !$0.isArchived }) else { message = "The calendar is unavailable."; return false }
        let wasRecording = bank.recordingHistory
        bank.recordingHistory = false
        defer { bank.recordingHistory = wasRecording }
        var savedID: UUID?
        do {
            var event: EKEvent?
            if live {
                guard let resolved = liveEvent(for: item), resolved.refresh(), resolved.calendar.allowsContentModifications,
                      resolved.startDate == item.start, resolved.endDate == item.end else {
                    throw NSError(domain: "EventBank", code: 3, userInfo: [NSLocalizedDescriptionKey: "The event changed. Refresh and try again."])
                }
                event = resolved
            }
            var notes = live ? (event?.notes ?? "") : item.notes
            let location = live ? (event?.location ?? event?.structuredLocation?.title ?? "") : item.location
            if !location.isEmpty { notes += (notes.isEmpty ? "" : "\n\n") + "Location: " + location }
            var task = BankTask(title: item.title, minutes: max(1, Int(ceil(item.end.timeIntervalSince(item.start) / 60))), calendarID: source.id, calendarTitle: source.title, account: source.account, notes: notes, url: live ? event?.url?.absoluteString : (sampleDetails[item.id]?.url ?? (item.url.isEmpty ? nil : item.url)))
            let category = categoryID ?? BankCategory.uncategorizedID
            task.categoryID = category == BankCategory.uncategorizedID ? nil : category
            task.position = bank.appendPosition(in: category)
            try bank.save(task); savedID = task.id
            let removed: [EventSnapshot]
            if live, let event {
                removed = [EventSnapshot(event, entry: Self.entry(event), occurrenceOnly: true)]
                try store.remove(event, span: .thisEvent, commit: true)
            } else {
                removed = [EventSnapshot(entry: item, draft: sampleDetails[item.id])]
                sampleEntries.removeAll { $0.id == item.id }
            }
            record("Move to Event Bank", before: removed, after: [])
            undoHistory[undoHistory.count - 1].bankChanges = [bankRestoration(before: nil, after: bank.records[task.id])]
            selectedEventID = nil
            reload(rebuild: true)
            toast = StatusToast(message: "Moved to the Event Bank", undoable: true)
            return true
        } catch {
            store.reset()
            if let savedID { try? bank.remove(savedID) }
            reload(rebuild: true)
            message = "Couldn’t move to the bank. The event remains on your calendar. " + error.localizedDescription
            return false
        }
    }
}
