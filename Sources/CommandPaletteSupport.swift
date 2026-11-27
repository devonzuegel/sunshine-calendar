import Foundation
import AppKit
import EventKit

// Parsing is deterministic and local: nothing typed into the palette is sent
// to an outside service, and creation always produces an editable draft.
enum PaletteDateExpressions {
    private static let relative = try! NSRegularExpression(pattern:#"^in\s+(\d+|a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s*(day|week|month|year)s?$"#)
    private static let weekdays = try! NSRegularExpression(pattern:#"^(?:(next|this|last)\s*)?(sunday|sun|monday|mon|tuesday|tue|tues|wednesday|wed|thursday|thu|thurs|friday|fri|saturday|sat)$"#)
    private static let holiday = try! NSRegularExpression(pattern:#"^(christmas(?: day)?|new year's day|new years day|new year)(?:\s+(\d{4}))?$"#)
    static func captures(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        guard let match = regex.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at:$0),in:text).map { String(text[$0]) } ?? "" }
    }
    static func parse(_ text: String, reference: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for:reference)
        let compact = text.replacingOccurrences(of:" ",with:"")
        for (unit,component) in [("week",Calendar.Component.weekOfYear),("month",.month),("year",.year)] {
            if compact == "next"+unit { return calendar.dateInterval(of:component,for:today)?.end }
            if compact == "last"+unit, let start = calendar.dateInterval(of:component,for:today)?.start { return calendar.date(byAdding:component,value:-1,to:start) }
        }
        if let parts = captures(relative,text) {
            let words = ["a":1,"an":1,"one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,"ten":10,"eleven":11,"twelve":12]
            guard let count = Int(parts[1]) ?? words[parts[1]], (0...1000).contains(count) else { return nil }
            switch parts[2] {
            case "day": return calendar.date(byAdding:.day,value:count,to:today)
            case "week": return calendar.date(byAdding:.day,value:count*7,to:today)
            case "month": return calendar.date(byAdding:.month,value:count,to:today)
            default: return calendar.date(byAdding:.year,value:count,to:today)
            }
        }
        if let parts = captures(weekdays,text) {
            let days = ["sun":1,"mon":2,"tue":3,"wed":4,"thu":5,"fri":6,"sat":7]
            guard let target = days[String(parts[2].prefix(3))] else { return nil }
            let current = calendar.component(.weekday,from:today)
            var delta = (target-current+7)%7
            if parts[1] == "next", delta == 0 { delta = 7 }
            if parts[1] == "last" { delta = -((current-target+7)%7); if delta == 0 { delta = -7 } }
            if parts[1] == "this", let start = calendar.dateInterval(of:.weekOfYear,for:today)?.start {
                return calendar.date(byAdding:.day,value:(target-calendar.component(.weekday,from:start)+7)%7,to:start)
            }
            return calendar.date(byAdding:.day,value:delta,to:today)
        }
        if let parts = captures(holiday,text) {
            let christmas = parts[1].hasPrefix("christmas")
            let year = parts[2].isEmpty ? calendar.component(.year,from:today) : (Int(parts[2]) ?? 0)
            guard (1...9999).contains(year) else { return nil }
            return calendar.date(from:DateComponents(year:year,month:christmas ? 12 : 1,day:christmas ? 25 : 1))
        }
        return nil
    }
}

struct PaletteEventProposal {
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let location: String
    var minutes: Int { max(1,Int(end.timeIntervalSince(start)/60)) }
}
enum PaletteEventParser {
    private static let prefix = try! NSRegularExpression(pattern:#"^(?:new|create|schedule|add)(?:\s+event)?\s+"#,options:.caseInsensitive)
    private static let duration = try! NSRegularExpression(pattern:#"\s+for\s+((?:\d+(?:\.\d+)?\s*(?:hours?|hrs?|h|minutes?|mins?|m)\s*)+)$"#,options:.caseInsensitive)
    private static let durationPart = try! NSRegularExpression(pattern:#"(\d+(?:\.\d+)?)\s*(hours?|hrs?|h|minutes?|mins?|m)"#,options:.caseInsensitive)
    private static let allDay = try! NSRegularExpression(pattern:#"\ball[ -]day\b"#,options:.caseInsensitive)
    private static let clock = try! NSRegularExpression(pattern:#"^(.*?)\s+(?:at\s+)?(noon|midnight|\d{1,2}(?::\d{2})?\s*[ap]m|\d{1,2}:\d{2})(?:\s+(?:at|in)\s+(.+))?$"#,options:.caseInsensitive)
    static func durationMinutes(_ text: String) -> Int? {
        let range = NSRange(text.startIndex...,in:text)
        let matches = durationPart.matches(in:text,range:range)
        guard !matches.isEmpty else { return nil }
        let remainder = durationPart.stringByReplacingMatches(in:text,range:range,withTemplate:"").trimmingCharacters(in:.whitespaces)
        guard remainder.isEmpty else { return nil }
        var total = 0.0
        for match in matches {
            let ns = text as NSString
            guard let number = Double(ns.substring(with:match.range(at:1))) else { return nil }
            total += number * (ns.substring(with:match.range(at:2)).lowercased().hasPrefix("h") ? 60 : 1)
        }
        guard total.isFinite, total >= 1, total <= 10080 else { return nil }
        return Int(total.rounded())
    }
    static func parse(_ input: String, reference: Date, calendar: Calendar) -> PaletteEventProposal? {
        guard !input.isEmpty, input.utf16.count <= 512 else { return nil }
        var text = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.lowercased().hasPrefix("find "), !text.lowercased().hasPrefix("search ") else { return nil }
        let explicit = prefix.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) != nil
        text = prefix.stringByReplacingMatches(in:text,range:NSRange(text.startIndex...,in:text),withTemplate:"")
        var minutes = 60
        if let match = duration.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) {
            guard let value = durationMinutes((text as NSString).substring(with:match.range(at:1))) else { return nil }
            minutes = value; text = (text as NSString).substring(to:match.range.location)
        }
        let isAllDay = allDay.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) != nil
        text = allDay.stringByReplacingMatches(in:text,range:NSRange(text.startIndex...,in:text),withTemplate:"").trimmingCharacters(in:.whitespaces)
        var hour = 13, minute = 0, hasClock = false, location = ""
        if let parts = PaletteDateExpressions.captures(clock,text) {
            hasClock = true; text = parts[1]; location = parts[3]
            let time = parts[2].lowercased().replacingOccurrences(of:" ",with:"")
            if time == "noon" { hour = 12 }
            else if time == "midnight" { hour = 0 }
            else {
                let suffix = time.hasSuffix("am") || time.hasSuffix("pm")
                let digits = suffix ? String(time.dropLast(2)) : time
                let fields = digits.split(separator:":")
                guard let h = Int(fields[0]), fields.count <= 2 else { return nil }
                minute = fields.count == 2 ? Int(fields[1]) ?? -1 : 0
                guard (0...59).contains(minute) else { return nil }
                if suffix { guard (1...12).contains(h) else { return nil }; hour = h%12+(time.hasSuffix("pm") ? 12 : 0) }
                else { guard (0...23).contains(h) else { return nil }; hour = h }
            }
        }
        guard explicit || hasClock || isAllDay else { return nil }
        guard !(isAllDay && hasClock) else { return nil }
        let words = text.split(whereSeparator:\.isWhitespace).map(String.init)
        var day = calendar.startOfDay(for:reference), title = text
        for count in stride(from:min(7,words.count),through:1,by:-1) {
            let suffix = words.suffix(count).joined(separator:" ")
            if let parsed = DateJumpParser.parse(suffix,reference:reference,calendar:calendar) {
                day = parsed; title = words.dropLast(count).joined(separator:" "); break
            }
        }
        title = title.trimmingCharacters(in:.whitespacesAndNewlines)
        if title.isEmpty { guard explicit else { return nil }; title = "New event" }
        if isAllDay { return PaletteEventProposal(title:title,start:day,end:calendar.date(byAdding:.day,value:1,to:day)!,allDay:true,location:location) }
        var components = calendar.dateComponents([.year,.month,.day],from:day)
        components.hour = hour; components.minute = minute
        guard let start = calendar.date(from:components), calendar.isDate(start,inSameDayAs:day), calendar.component(.hour,from:start) == hour, calendar.component(.minute,from:start) == minute else { return nil }
        return PaletteEventProposal(title:title,start:start,end:start.addingTimeInterval(Double(minutes)*60),allDay:false,location:location)
    }
}

enum PaletteTimeZoneOperation { case add, primary, remove }
struct PaletteTimeZoneCommand {
    let operation: PaletteTimeZoneOperation
    let query: String
}
enum PaletteTimeZones {
    private static let primary = try! NSRegularExpression(pattern:#"^(?:make|set)\s+(.+?)\s+(?:the\s+)?primary(?:\s+time\s*zone)?$"#,options:.caseInsensitive)
    private static let leadingPrimary = try! NSRegularExpression(pattern:#"^(?:primary timezone|primary)\s+(.+)$"#,options:.caseInsensitive)
    private static let ordinary = try! NSRegularExpression(pattern:#"^(add|show|remove|hide|timezone|time zone)\s+(.+?)(?:\s+time\s*zone)?$"#,options:.caseInsensitive)
    static func command(_ input: String) -> PaletteTimeZoneCommand? {
        let text = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if let p = PaletteDateExpressions.captures(primary,text) ?? PaletteDateExpressions.captures(leadingPrimary,text) { return PaletteTimeZoneCommand(operation:.primary,query:p[1]) }
        if let p = PaletteDateExpressions.captures(ordinary,text) { return PaletteTimeZoneCommand(operation:["remove","hide"].contains(p[1].lowercased()) ? .remove : .add,query:p[2]) }
        return nil
    }
    static func normalized(_ text: String) -> String { text.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX")).replacingOccurrences(of:"_",with:" ").trimmingCharacters(in:.whitespaces) }
    private static let candidates: [(String,String,String)] = TimeZone.knownTimeZoneIdentifiers.sorted().map { id in
        (id,normalized(String(id.split(separator:"/").last ?? "")),normalized(id+" "+TimeZoneCatalog.name(id)))
    }
    static func matches(_ query: String) -> [String] {
        let key = normalized(query)
        guard key.count >= 2 else { return [] }
        let aliases = ["sf":"America/Los_Angeles","san francisco":"America/Los_Angeles","la":"America/Los_Angeles","nyc":"America/New_York","new york":"America/New_York","miami":"America/New_York","ba":"America/Argentina/Buenos_Aires","buenos aires":"America/Argentina/Buenos_Aires","london":"Europe/London"]
        if let exact = aliases[key] { return [exact] }
        if let exact = candidates.first(where:{ normalized($0.0) == key || $0.1 == key }) { return [exact.0] }
        return Array(candidates.filter { $0.2.contains(key) }.prefix(5).map(\.0))
    }
}

// Immutable normalized search text is built once in the background for the
// broad calendar range. Filtering is debounced and never blocks the UI.
struct PaletteEventIndex {
    private let values: [(CalendarEntry,String,String)]
    init(_ events: [CalendarEntry]) {
        values = events.map { ($0,PaletteTimeZones.normalized($0.title),PaletteTimeZones.normalized($0.title+" "+$0.location)) }
    }
    func titleSuggestions(_ query: String, excluding id: String?, reference: Date) -> [String] {
        let key = PaletteTimeZones.normalized(query).trimmingCharacters(in:.whitespacesAndNewlines)
        let terms = key.split(whereSeparator:\.isWhitespace)
        guard key.count >= 2, !terms.isEmpty else { return [] }
        let ranked = values.filter { $0.0.id != id && $0.1 != key && terms.allSatisfy($0.1.contains) }.sorted { a,b in
            let ap = a.1.hasPrefix(key), bp = b.1.hasPrefix(key)
            if ap != bp { return ap }
            return abs(a.0.start.timeIntervalSince(reference)) < abs(b.0.start.timeIntervalSince(reference))
        }
        var seen = Set<String>()
        return Array(ranked.filter { seen.insert($0.1).inserted }.prefix(4).map { $0.0.title })
    }
    func matches(_ query: String, reference: Date, limit: Int = 8) -> [CalendarEntry] {
        var text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        for prefix in ["find ","search "] where text.lowercased().hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        let key = PaletteTimeZones.normalized(text)
        let terms = key.split(whereSeparator:\.isWhitespace).map(String.init)
        guard key.count >= 2, !terms.isEmpty else { return [] }
        return Array(values.filter { item in terms.allSatisfy { item.2.contains($0) } }.sorted { a,b in
            func rank(_ item: (CalendarEntry,String,String)) -> Int { item.1 == key ? 0 : (item.1.hasPrefix(key) ? 1 : 2) }
            let ar = rank(a), br = rank(b)
            if ar != br { return ar < br }
            let ad = abs(a.0.start.timeIntervalSince(reference))+(a.0.end < reference ? 7*86400 : 0)
            let bd = abs(b.0.start.timeIntervalSince(reference))+(b.0.end < reference ? 7*86400 : 0)
            return ad == bd ? a.0.id < b.0.id : ad < bd
        }.prefix(limit).map { $0.0 })
    }
}

final class PaletteEventSearchWorker {
    static let shared = PaletteEventSearchWorker()
    private let queue = DispatchQueue(label:"sunshine.palette.event-search",qos:.userInitiated)
    private var store: EKEventStore?
    private var cache: (String,Date,PaletteEventIndex)?
    private var observer: NSObjectProtocol?
    init() {
        observer = NotificationCenter.default.addObserver(forName:.EKEventStoreChanged,object:nil,queue:nil) { [weak self] _ in
            self?.queue.async { [weak self] in self?.cache = nil }
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    func load(calendarIDs: Set<String>, reference: Date, calendar: Calendar, completion: @escaping (PaletteEventIndex,String?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { DispatchQueue.main.async { completion(PaletteEventIndex([]),"Calendar access unavailable") }; return }
            let day = calendar.startOfDay(for:reference)
            let key = calendarIDs.sorted().joined(separator:"|")+"|"+String(day.timeIntervalSince1970)
            if let cache = self.cache, cache.0 == key, Date().timeIntervalSince(cache.1) < 60 { DispatchQueue.main.async { completion(cache.2,nil) }; return }
            let store = self.store ?? EKEventStore(); self.store = store
            store.reset()
            let calendars = store.calendars(for:.event).filter { calendarIDs.contains($0.calendarIdentifier) && !$0.title.hasPrefix("- ") }
            let start = calendar.date(byAdding:.year,value:-1,to:day)!, end = calendar.date(byAdding:.year,value:2,to:day)!
            let events = calendars.isEmpty ? [] : store.events(matching:store.predicateForEvents(withStart:start,end:end,calendars:calendars))
            let entries = events.map { event in
                CalendarEntry(id:"\(event.calendarItemIdentifier)|\(event.startDate.timeIntervalSince1970)",title:event.title ?? "Untitled",start:event.startDate,end:event.endDate,calendarID:event.calendar.calendarIdentifier,color:NSColor(cgColor:event.calendar.cgColor) ?? .systemBlue,allDay:event.isAllDay,writable:event.calendar.allowsContentModifications,recurring:event.hasRecurrenceRules || event.isDetached,hasGuests:!(event.attendees ?? []).isEmpty,location:event.location ?? "",url:event.url?.absoluteString ?? "")
            }
            let index = PaletteEventIndex(entries); self.cache = (key,Date(),index)
            DispatchQueue.main.async { completion(index,nil) }
        }
    }
}

enum PaletteAction {
    case shortcuts
    case jump(Date), openEvent(CalendarEntry), create(PaletteEventProposal)
    case timeZone(PaletteTimeZoneOperation,String), replaceTimeZone(String,Int), chooseReplacement(String)
}
struct PaletteItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let date: Date?
    let color: NSColor
    let action: PaletteAction
}
