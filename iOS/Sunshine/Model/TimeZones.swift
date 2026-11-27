import Foundation

struct ZonePlace: Identifiable {
    let id: String
    let latitude: Double
    let longitude: Double
    var name: String { TimeZoneCatalog.name(id) }
}

// Ported from the Mac app's TimeZoneChooser.swift.
enum TimeZoneCatalog {
    static let favorites = ["America/New_York", "America/Los_Angeles", "America/Argentina/Buenos_Aires", "America/Denver", "America/Chicago"]
    static func name(_ id: String) -> String {
        switch id {
        case "America/New_York": return "Miami (ET)"
        case "America/Los_Angeles": return "San Francisco (PT)"
        case "America/Argentina/Buenos_Aires": return "Buenos Aires (AT)"
        case "America/Denver": return "Mountain Time (MT)"
        case "America/Chicago": return "Central Time (CT)"
        default: return id.split(separator: "/").last.map(String.init)?.replacingOccurrences(of: "_", with: " ") ?? id
        }
    }
    /// Short ribbon label, matching the Mac app's time column headings.
    static func shortLabel(_ zone: TimeZone) -> String {
        switch zone.identifier {
        case "America/New_York": return "Miami"
        case "America/Los_Angeles": return "SF"
        case "America/Argentina/Buenos_Aires", "America/Buenos_Aires": return "BA"
        case "America/Denver": return "MT"
        case "America/Chicago": return "CT"
        default:
            let city = zone.identifier.split(separator: "/").last.map(String.init)?.replacingOccurrences(of: "_", with: " ") ?? zone.identifier
            return city.count > 8 ? (zone.abbreviation() ?? String(city.prefix(6))) : city
        }
    }
    static func genericAbbreviation(_ zone: TimeZone, at date: Date = Date()) -> String {
        let abbreviation = zone.abbreviation(for: date) ?? zone.identifier
        let generic = ["PST": "PT", "PDT": "PT", "EST": "ET", "EDT": "ET", "CST": "CT", "CDT": "CT", "MST": "MT", "MDT": "MT"]
        return generic[abbreviation] ?? abbreviation
    }
    static func coordinate(_ string: String) -> (Double, Double)? {
        guard let split = string.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        func value(_ part: String, degrees: Int) -> Double? {
            guard let sign = part.first, sign == "+" || sign == "-" else { return nil }
            let digits = String(part.dropFirst())
            guard digits.count == degrees + 2 || digits.count == degrees + 4,
                  let d = Double(digits.prefix(degrees)), let m = Double(digits.dropFirst(degrees).prefix(2)), m < 60 else { return nil }
            let seconds = digits.count == degrees + 4 ? Double(digits.suffix(2)) : 0
            guard let seconds, seconds < 60 else { return nil }
            return (sign == "-" ? -1 : 1) * (d + m / 60 + seconds / 3600)
        }
        guard let lat = value(String(string[..<split]), degrees: 2), let lon = value(String(string[split...]), degrees: 3), abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return (lat, lon)
    }
    static let places: [ZonePlace] = {
        guard let url = Bundle.main.url(forResource: "zone", withExtension: "tab"), let source = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return source.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let fields = line.split(separator: "\t")
            guard fields.count >= 3, let (lat, lon) = coordinate(String(fields[1])) else { return nil }
            let id = String(fields[2])
            guard TimeZone(identifier: id) != nil else { return nil }
            return ZonePlace(id: id, latitude: id == "America/New_York" ? 25.7617 : lat, longitude: id == "America/New_York" ? -80.1918 : lon)
        }
    }()
    static func offsetLabel(_ zone: TimeZone, at date: Date = Date()) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let hours = seconds / 3600, minutes = abs(seconds % 3600) / 60
        return "GMT" + (seconds >= 0 ? "+" : "−") + "\(abs(hours))" + (minutes > 0 ? String(format: ":%02d", minutes) : "")
    }
}
