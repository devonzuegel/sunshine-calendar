import EventKit
import Foundation

// Ported from the Mac app's CommandPaletteSupport.swift. Normalized search text is
// built once (off the main thread) for a broad date range; filtering is debounced.
struct PaletteEventIndex {
    private let values: [(CalendarEntry, String, String)]
    init(_ events: [CalendarEntry]) {
        values = events.map { ($0, PaletteTimeZones.normalized($0.title), PaletteTimeZones.normalized($0.title + " " + $0.location)) }
    }
    var isEmpty: Bool { values.isEmpty }
    var count: Int { values.count }

    /// Past event titles that complete `query` (title words only, never locations).
    /// Exact repeats of the query are omitted; results are de-duplicated, prefix
    /// matches first, then the closest in time to `reference`. At most four.
    func titleSuggestions(_ query: String, excluding id: String?, reference: Date) -> [String] {
        let key = PaletteTimeZones.normalized(query).trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = key.split(whereSeparator: \.isWhitespace)
        guard key.count >= 2, !terms.isEmpty else { return [] }
        let ranked = values.filter { $0.0.id != id && $0.1 != key && terms.allSatisfy($0.1.contains) }.sorted { a, b in
            let ap = a.1.hasPrefix(key), bp = b.1.hasPrefix(key)
            if ap != bp { return ap }
            return abs(a.0.start.timeIntervalSince(reference)) < abs(b.0.start.timeIntervalSince(reference))
        }
        var seen = Set<String>()
        return Array(ranked.filter { seen.insert($0.1).inserted }.prefix(4).map { $0.0.title })
    }

    /// Events whose title and location contain every typed word (accent- and
    /// case-insensitive). Exact titles rank first, then title prefixes, then the
    /// nearest dates, with past events slightly penalized.
    func matches(_ query: String, reference: Date, limit: Int = 8) -> [CalendarEntry] {
        var text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["find ", "search "] where text.lowercased().hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        let key = PaletteTimeZones.normalized(text)
        let terms = key.split(whereSeparator: \.isWhitespace).map(String.init)
        guard key.count >= 2, !terms.isEmpty else { return [] }
        return Array(values.filter { item in terms.allSatisfy { item.2.contains($0) } }.sorted { a, b in
            func rank(_ item: (CalendarEntry, String, String)) -> Int { item.1 == key ? 0 : (item.1.hasPrefix(key) ? 1 : 2) }
            let ar = rank(a), br = rank(b)
            if ar != br { return ar < br }
            let ad = abs(a.0.start.timeIntervalSince(reference)) + (a.0.end < reference ? 7 * 86400 : 0)
            let bd = abs(b.0.start.timeIntervalSince(reference)) + (b.0.end < reference ? 7 * 86400 : 0)
            return ad == bd ? a.0.id < b.0.id : ad < bd
        }.prefix(limit).map { $0.0 })
    }
}

/// Reusable title autocomplete for the event editor (the Mac editor's
/// "Suggested completions"). Load once per editor session:
///
///     let index = await PaletteEventSearchWorker.shared.index(for: store)
///     let titles = index.titleSuggestions(draft.title, excluding: draft.original?.id, reference: draft.start)
typealias TitleSuggestionIndex = PaletteEventIndex

/// Builds and caches the broad event index used by search and title suggestions.
/// Reads the visible calendars from roughly six months back to a year ahead.
@MainActor final class PaletteEventSearchWorker {
    static let shared = PaletteEventSearchWorker()
    private var cache: (key: String, created: Date, index: PaletteEventIndex)?
    private var inFlight: (key: String, task: Task<PaletteEventIndex, Never>)?
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.invalidate() }
        }
    }

    func invalidate() { cache = nil }

    func index(for store: CalendarStore, reference: Date = Date()) async -> PaletteEventIndex {
        let calendar = store.calendar
        let day = calendar.startOfDay(for: reference)
        let key = "\(store.live)|\(store.calendarsHidden)|\(store.visible.sorted().joined(separator: ","))|\(day.timeIntervalSince1970)"
        // Sample calendars change in memory without notifications; only cache live data.
        if store.live, let cache, cache.key == key, Date().timeIntervalSince(cache.created) < 60 { return cache.index }
        if let inFlight, inFlight.key == key { return await inFlight.task.value }
        let start = calendar.date(byAdding: .month, value: -6, to: day) ?? day
        let end = calendar.date(byAdding: .month, value: 12, to: day) ?? day
        let task = Task { @MainActor () -> PaletteEventIndex in
            let entries = await store.entriesInBackground(from: start, to: end)
            return await Task.detached(priority: .userInitiated) { PaletteEventIndex(entries) }.value
        }
        inFlight = (key, task)
        let index = await task.value
        if inFlight?.key == key { inFlight = nil }
        if store.live { cache = (key, Date(), index) }
        return index
    }
}
