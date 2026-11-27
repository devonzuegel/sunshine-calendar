import CoreLocation
import Foundation
import SwiftUI

// Ported from the Mac app (Daylight.swift). NOAA solar position equations run on-device.

struct SunCoordinate: Equatable, Codable {
    let latitude: Double
    let longitude: Double
}

enum TwilightMode: String, CaseIterable, Identifiable {
    case civil, astronomical
    var id: String { rawValue }
    var label: String { self == .civil ? "Civil twilight" : "Full astronomical twilight" }
    var darkestElevation: Double { self == .civil ? -6 : -18 }
}

enum DaylightMath {
    // NOAA General Solar Position Calculations, 90.833° apparent sunrise.
    // https://www.gml.noaa.gov/grad/solcalc/solareqns.PDF
    static func solarHeight(at date: Date, coordinate: SunCoordinate) -> Double {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = utc.dateComponents([.hour, .minute, .second], from: date)
        let hour = Double(parts.hour!) + Double(parts.minute!) / 60 + Double(parts.second!) / 3600
        let ordinal = utc.ordinality(of: .day, in: .year, for: date)!
        let days = utc.range(of: .day, in: .year, for: date)!.count
        let gamma = 2 * Double.pi / Double(days) * (Double(ordinal - 1) + (hour - 12) / 24)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(gamma) - 0.032077 * sin(gamma) - 0.014615 * cos(2 * gamma) - 0.040849 * sin(2 * gamma))
        let declination = 0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma) - 0.006758 * cos(2 * gamma) + 0.000907 * sin(2 * gamma) - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)
        let solarMinutes = hour * 60 + equation + 4 * coordinate.longitude
        let angle = (solarMinutes / 4 - 180) * Double.pi / 180
        let latitude = coordinate.latitude * Double.pi / 180
        return sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(angle)
    }
    static func solarElevation(at date: Date, coordinate: SunCoordinate) -> Double {
        asin(max(-1, min(1, solarHeight(at: date, coordinate: coordinate)))) * 180 / .pi
    }
    static func darkness(elevation: Double, mode: TwilightMode) -> Double {
        min(1, max(0, (-0.833 - elevation) / (-mode.darkestElevation - 0.833)))
    }
    static func peakMinute(profile: [Double]) -> Double? {
        guard profile.count > 1, let peak = profile.indices.max(by: { profile[$0] < profile[$1] }) else { return nil }
        let step = 1440 / Double(profile.count - 1)
        guard peak > 0, peak < profile.count - 1 else { return Double(peak) * step }
        let a = profile[peak - 1], b = profile[peak], c = profile[peak + 1]
        let denominator = a - 2 * b + c
        let adjustment = abs(denominator) > 0.0000001 ? max(-0.5, min(0.5, 0.5 * (a - c) / denominator)) : 0
        return (Double(peak) + adjustment) * step
    }
    static func elevationProfile(on day: Date, coordinate: SunCoordinate, calendar: Calendar = .current) -> [Double] {
        let start = calendar.startOfDay(for: day)
        return stride(from: 0, through: 1440, by: 5).map { minute in
            let instant = minute == 1440 ? calendar.date(byAdding: .day, value: 1, to: start)! : calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: start)!
            return solarElevation(at: instant, coordinate: coordinate)
        }
    }
    static func nightRanges(on day: Date, coordinate: SunCoordinate, calendar: Calendar = .current) -> [ClosedRange<Double>] {
        let start = calendar.startOfDay(for: day)
        let threshold = sin(-0.833 * Double.pi / 180)
        func height(_ minute: Int) -> Double {
            let date: Date
            if minute == 1440 { date = calendar.date(byAdding: .day, value: 1, to: start)! }
            else { date = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: start)! }
            return solarHeight(at: date, coordinate: coordinate) - threshold
        }
        var ranges: [ClosedRange<Double>] = []
        var previous = height(0)
        var nightStart: Double? = previous < 0 ? 0 : nil
        for minute in stride(from: 5, through: 1440, by: 5) {
            let current = height(minute)
            if (previous < 0) != (current < 0) {
                let crossing = Double(minute - 5) + 5 * (-previous) / (current - previous)
                if current < 0 { nightStart = crossing }
                else if let from = nightStart { ranges.append(from...crossing); nightStart = nil }
            }
            previous = current
        }
        if let from = nightStart { ranges.append(from...1440) }
        return ranges
    }
    static func sunTransitions(on day: Date, coordinate: SunCoordinate, calendar: Calendar = .current) -> [(minute: Double, sunrise: Bool)] {
        var result: [(Double, Bool)] = []
        for range in nightRanges(on: day, coordinate: coordinate, calendar: calendar) {
            if range.lowerBound > 0 { result.append((range.lowerBound, false)) }
            if range.upperBound < 1440 { result.append((range.upperBound, true)) }
        }
        return result.sorted { $0.0 < $1.0 }
    }
}

@MainActor final class DaylightLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var twilightMode = TwilightMode(rawValue: UserDefaults.standard.string(forKey: "twilightMode") ?? "") ?? .astronomical {
        didSet { UserDefaults.standard.set(twilightMode.rawValue, forKey: "twilightMode"); elevationCache = [:]; revision += 1 }
    }
    @Published private(set) var coordinate: SunCoordinate?
    @Published private(set) var status = "Daylight uses your location"
    @Published private(set) var revision = 0
    @Published var enabled = UserDefaults.standard.object(forKey: "daylightShading") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "daylightShading"); revision += 1; if enabled { refresh() } }
    }
    private let manager = CLLocationManager()
    private var requesting = false
    private var elevationCache: [String: [Double]] = [:]
    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.distanceFilter = 5000
        if let data = UserDefaults.standard.data(forKey: "lastSunCoordinate"),
           let saved = try? JSONDecoder().decode(SunCoordinate.self, from: data) { coordinate = saved }
    }
    var authorizationUndetermined: Bool { manager.authorizationStatus == .notDetermined }
    func refresh() {
        switch manager.authorizationStatus {
        case .notDetermined:
            status = "Allow location access to show daylight"
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            guard !requesting else { return }
            requesting = true; status = "Finding your location…"
            manager.requestLocation()
        case .denied, .restricted:
            status = coordinate == nil ? "Location access is off · choose a weather city or enable it in Settings" : "Using your last known location"
        @unknown default: status = "Location unavailable"
        }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let status = self.manager.authorizationStatus
            if status == .authorizedWhenInUse || status == .authorizedAlways { self.refresh() }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let value = SunCoordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        let fresh = location.horizontalAccuracy >= 0 && abs(location.timestamp.timeIntervalSinceNow) < 900
        Task { @MainActor in
            self.requesting = false
            guard fresh else { self.status = "Location unavailable · try refreshing"; return }
            // Small moves don't change sunrise meaningfully; avoid needless redraws.
            if let old = self.coordinate, abs(old.latitude - value.latitude) < 0.05, abs(old.longitude - value.longitude) < 0.05 {
                self.status = "Daylight for your location"; return
            }
            self.coordinate = value
            if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "lastSunCoordinate") }
            WidgetSync.publish(latitude: value.latitude, longitude: value.longitude)
            self.elevationCache = [:]; self.revision += 1
            self.status = "Daylight for your location"
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.requesting = false
            self.status = self.coordinate == nil ? "Location unavailable · try refreshing" : "Using last location"
        }
    }
    nonisolated static func ribbonCoordinate(for identifier: String) -> SunCoordinate? {
        switch identifier {
        case "America/New_York": return SunCoordinate(latitude: 25.7617, longitude: -80.1918) // Miami
        case "America/Los_Angeles": return SunCoordinate(latitude: 37.7749, longitude: -122.4194)
        case "America/Argentina/Buenos_Aires", "America/Buenos_Aires": return SunCoordinate(latitude: -34.6037, longitude: -58.3816)
        case "America/Denver": return SunCoordinate(latitude: 39.7392, longitude: -104.9903)
        case "America/Chicago": return SunCoordinate(latitude: 41.8781, longitude: -87.6298)
        default:
            return TimeZoneCatalog.places.first(where: { $0.id == identifier }).map { SunCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
        }
    }
    /// The coordinate whose sunlight a ribbon shows. The primary ribbon follows the
    /// phone when it is in the primary zone; other ribbons use the zone's reference city.
    func coordinate(forZone zone: TimeZone, isPrimary: Bool) -> SunCoordinate? {
        if isPrimary, let coordinate, zone.identifier == TimeZone.current.identifier { return coordinate }
        return Self.ribbonCoordinate(for: zone.identifier) ?? (isPrimary ? coordinate : nil)
    }
    func elevationProfile(on day: Date, calendar: Calendar, coordinate location: SunCoordinate?) -> [Double]? {
        guard enabled, let location else { return nil }
        let key = "\(calendar.startOfDay(for: day).timeIntervalSince1970)-\(calendar.timeZone.identifier)-\(location.latitude)-\(location.longitude)"
        if let cached = elevationCache[key] { return cached }
        let values = DaylightMath.elevationProfile(on: day, coordinate: location, calendar: calendar)
        if elevationCache.count > 120 { elevationCache = [:] }
        elevationCache[key] = values
        return values
    }
}
