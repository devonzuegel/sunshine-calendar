import SwiftUI
import UIKit

// Ported from the Mac app's DateJumpSession (DateJumpPicker.swift) and the
// PaletteAction / PaletteItem types in CommandPaletteSupport.swift.

enum PaletteAction {
    case jump(Date)
    case openDay(Date)
    case openEvent(CalendarEntry)
    case create(PaletteEventProposal)
    case timeZone(PaletteTimeZoneOperation, String)
    case replaceTimeZone(String, Int)
    case chooseReplacement(String)
    case tips
}

struct PaletteItem: Identifiable {
    enum Kind { case create, date, zone, event, help }
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let symbol: String
    let date: Date?
    let color: UIColor
    let action: PaletteAction
    /// For event creation: the calendar the draft will use.
    var calendarTitle: String? = nil
}

@MainActor final class QuickAddSession: ObservableObject {
    @Published var query = "" {
        didSet { if query != oldValue { rebuild(resetSelection: true); searchEvents() } }
    }
    @Published private(set) var result: Date?
    @Published private(set) var items: [PaletteItem] = []
    @Published private(set) var isSearching = false
    @Published private(set) var searchError: String?
    @Published private(set) var choosingReplacement = false
    @Published private(set) var generation = UUID()
    private(set) var calendar = Calendar.current
    private(set) var reference = Date()
    private var sources: [String: CalendarSource] = [:]
    private var primary = ""
    private var comparisons: [String] = []
    private var viewMode: CalendarViewMode = .day
    private var creationCalendar: CalendarSource?
    private var seed = PaletteEventIndex([])
    private var broad: PaletteEventIndex?
    private var matches: [CalendarEntry] = []
    private var loadingIndex = false
    private var searchTask: Task<Void, Never>?
    private var searchToken = UUID()

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var topItem: PaletteItem? { items.first }

    var emptyMessage: String {
        guard let command = PaletteTimeZones.command(trimmedQuery) else { return "No matching events or commands" }
        guard !PaletteTimeZones.matches(command.query).isEmpty else { return "No matching time zone. Try Tokyo, London or Europe/London." }
        if command.operation == .primary { return "That is already your primary time zone." }
        if command.operation == .remove { return "That isn’t a comparison time zone in your ribbon." }
        return "That time zone is already in your ribbon."
    }

    var footerHint: String {
        let text = trimmedQuery
        if text.isEmpty { return "Search events, jump to a date, or describe a new event" }
        if choosingReplacement { return "Your ribbon shows two comparison zones · choose one to replace" }
        if items.contains(where: { $0.kind == .create }) { return "Opens an editable draft · nothing is saved yet" }
        if result != nil { return "Month/day dates · year \(calendar.component(.year, from: reference)) unless you type one" }
        if PaletteTimeZones.command(text) != nil { return "Time-zone ribbon" }
        return "Events from the past 6 months through next year"
    }

    func reset(calendar: Calendar, reference: Date = Date(), events: [CalendarEntry] = [], sources: [CalendarSource] = [], primary: String? = nil, comparisons: [String] = [], viewMode: CalendarViewMode = .day, creationCalendar: CalendarSource? = nil) {
        searchTask?.cancel(); searchToken = UUID()
        self.calendar = calendar; self.reference = reference
        self.sources = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.primary = primary ?? calendar.timeZone.identifier
        self.comparisons = comparisons
        self.viewMode = viewMode
        self.creationCalendar = creationCalendar
        seed = PaletteEventIndex(events); broad = nil; matches = []
        loadingIndex = false; isSearching = false; searchError = nil; choosingReplacement = false
        query = ""; result = nil; items = []
        generation = UUID()
    }

    func beginIndexLoad() { loadingIndex = true; if trimmedQuery.count >= 2 { isSearching = true } }
    func receiveIndex(_ index: PaletteEventIndex, error: String? = nil) {
        broad = index; loadingIndex = false; searchError = error
        searchEvents()
    }

    // MARK: - Building results

    private func dayLabel(_ date: Date) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: reference)
        let delta = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: reference)
        let full = CalendarDateFormatting.string(date, timeZone: calendar.timeZone, format: sameYear ? "EEE, MMM d" : "EEE, MMM d, yyyy", localized: true)
        switch delta {
        case 0: return "Today · " + full
        case 1: return "Tomorrow · " + full
        case -1: return "Yesterday · " + full
        default: return full
        }
    }

    private func rebuild(resetSelection: Bool) {
        let text = trimmedQuery
        choosingReplacement = false
        if resetSelection { matches = seed.matches(text, reference: reference, limit: 10) }
        result = DateJumpParser.parse(text, reference: reference, calendar: calendar)
        guard !text.isEmpty else { items = []; return }
        var values: [PaletteItem] = []
        let zone = PaletteTimeZones.command(text)
        let zones = zone.map { PaletteTimeZones.matches($0.query) } ?? []
        if zone == nil || zones.isEmpty, let proposal = PaletteEventParser.parse(text, reference: reference, calendar: calendar) {
            let time = proposal.allDay ? "All day" : EventTimeLabel.string(start: proposal.start, end: proposal.end, calendar: calendar)
            values.append(PaletteItem(id: "create", kind: .create, title: proposal.title, subtitle: dayLabel(proposal.start) + " · " + time + (proposal.location.isEmpty ? "" : " · " + proposal.location), symbol: "plus", date: proposal.start, color: creationCalendar?.color ?? SunshinePalette.sun, action: .create(proposal), calendarTitle: creationCalendar?.title))
        }
        if let date = result {
            let label = CalendarDateFormatting.string(date, timeZone: calendar.timeZone, format: "EEEE, MMMM d, yyyy", localized: true)
            let view = viewMode == .year ? "month" : viewMode.label.lowercased()
            values.append(PaletteItem(id: "date", kind: .date, title: label, subtitle: "Go to this date · \(view) view", symbol: "calendar", date: date, color: SunshinePalette.sun, action: .jump(date)))
            if viewMode != .day {
                values.append(PaletteItem(id: "date-day", kind: .date, title: "Open in Day view", subtitle: CalendarDateFormatting.string(date, timeZone: calendar.timeZone, format: "EEEE, MMMM d", localized: true), symbol: "1.square", date: nil, color: SunshinePalette.sun, action: .openDay(date)))
            }
        }
        if let zone, !zones.isEmpty {
            for id in zones {
                if zone.operation == .add && (id == primary || comparisons.contains(id)) { continue }
                if zone.operation == .primary && id == primary { continue }
                if zone.operation == .remove && !comparisons.contains(id) { continue }
                guard let timeZone = TimeZone(identifier: id) else { continue }
                let verb = zone.operation == .primary ? "Make primary: " : (zone.operation == .remove ? "Remove: " : "Add: ")
                let action: PaletteAction = zone.operation == .add && comparisons.count >= 2 ? .chooseReplacement(id) : .timeZone(zone.operation, id)
                let detail = (timeZone.localizedName(for: .generic, locale: .current) ?? id) + " · " + CalendarDateFormatting.clock(reference, timeZone: timeZone) + " now"
                let needsChoice: Bool = { if case .chooseReplacement = action { return true }; return false }()
                values.append(PaletteItem(id: "zone-" + id, kind: .zone, title: verb + TimeZoneCatalog.name(id), subtitle: needsChoice ? "Choose which comparison time zone to replace" : detail, symbol: "globe", date: nil, color: .systemTeal, action: action))
            }
        }
        if zone == nil || zones.isEmpty {
            for event in matches {
                let clock = event.allDay ? "All day" : EventTimeLabel.string(start: event.start, end: event.end, calendar: calendar, includeDuration: false)
                let calendarName = sources[event.calendarID]?.title ?? "Calendar"
                values.append(PaletteItem(id: "event-" + event.id, kind: .event, title: event.displayTitle, subtitle: dayLabel(event.start) + " · " + clock + " · " + calendarName + (event.location.isEmpty ? "" : " · " + event.location.replacingOccurrences(of: "\n", with: ", ")), symbol: "calendar", date: event.start, color: event.color, action: .openEvent(event)))
            }
        }
        let helpWords = ["help", "tips", "gesture", "gestures", "shortcut", "shortcuts", "commands", "hotkeys"]
        let lower = text.lowercased()
        let words = Set(lower.split(whereSeparator: \.isWhitespace).map(String.init))
        if helpWords.contains(where: { (lower.count >= 3 && $0.hasPrefix(lower)) || words.contains($0) }) {
            values.append(PaletteItem(id: "tips", kind: .help, title: "Show gestures & tips", subtitle: "Create, move, resize and navigate with touch", symbol: "hand.tap", date: nil, color: .secondaryLabel, action: .tips))
        }
        items = values
    }

    private func searchEvents() {
        searchTask?.cancel(); searchToken = UUID()
        let text = trimmedQuery
        // Search events unless the text is a time-zone command that names real zones
        // ("show London"); "Show at the Fillmore" still searches events.
        let zoneCommand = PaletteTimeZones.command(text).map { !PaletteTimeZones.matches($0.query).isEmpty } ?? false
        guard text.count >= 2, !zoneCommand else { isSearching = false; return }
        guard let index = broad else { isSearching = loadingIndex; return }
        let token = searchToken, generation = self.generation, reference = self.reference
        isSearching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            let events = await Task.detached(priority: .userInitiated) { index.matches(text, reference: reference, limit: 10) }.value
            guard let self, !Task.isCancelled, self.searchToken == token, self.generation == generation else { return }
            self.matches = events
            self.isSearching = false
            self.rebuild(resetSelection: false)
        }
    }

    func cancelReplacement() { rebuild(resetSelection: false) }

    func showReplacementChoices(for id: String) {
        choosingReplacement = true
        items = comparisons.enumerated().map { slot, old in
            PaletteItem(id: "replace-\(slot)", kind: .zone, title: "Replace " + TimeZoneCatalog.name(old), subtitle: "Show " + TimeZoneCatalog.name(id) + " in its place", symbol: "arrow.left.arrow.right", date: nil, color: .systemTeal, action: .replaceTimeZone(id, slot))
        }
    }
}
