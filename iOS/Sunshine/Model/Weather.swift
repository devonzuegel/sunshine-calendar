import CoreLocation
import Foundation
import SwiftUI

// Ported from the Mac app's WeatherOverlay.swift / WeatherWeekStrip.swift.
// Forecast values stay in Fahrenheit for scales; convert only for display.

struct WeatherTemperature {
    let fahrenheit: Double
    var celsius: Double { (fahrenheit - 32) * 5 / 9 }
    var celsiusLabel: String { "\(Int(celsius.rounded()))°C" }
    var fahrenheitLabel: String { "\(Int(fahrenheit.rounded()))°F" }
    var pairedLabel: String { celsiusLabel + " / " + fahrenheitLabel }
    var shortCelsius: String { "\(Int(celsius.rounded()))°" }
    var shortFahrenheit: String { "\(Int(fahrenheit.rounded()))°" }
}

struct WeatherTemperatureText: View {
    let fahrenheit: Double
    var color: Color = .primary
    var body: some View {
        let value = WeatherTemperature(fahrenheit: fahrenheit)
        (Text(value.celsiusLabel).foregroundColor(color) + Text(" / " + value.fahrenheitLabel).foregroundColor(color.opacity(0.55)))
            .lineLimit(1).minimumScaleFactor(0.65)
            .accessibilityLabel(value.pairedLabel)
    }
}

struct WeatherHour: Identifiable {
    var id: Date { date }
    let date: Date
    let temperature: Double?
    let precipitation: Double?
    let cloudCover: Double?
    let code: Int?
    let windSpeed: Double?
    let windDirection: Double?
    let isDay: Bool
    var apparentTemperature: Double? = nil
    var humidity: Double? = nil
    var precipitationProbability: Double? = nil
    var windGusts: Double? = nil
    var uvIndex: Double? = nil
    var symbol: String { WeatherHour.symbol(code: code, isDay: isDay) }
    static func symbol(code: Int?, isDay: Bool) -> String {
        switch code ?? -1 {
        case 0: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        case 51...67, 80...82: return "cloud.rain.fill"
        default: return "questionmark.circle"
        }
    }
    var condition: String {
        switch code ?? -1 {
        case 0: return isDay ? "Clear sky" : "Clear night"
        case 1, 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Fog"
        case 51...57: return "Drizzle"
        case 61...67, 80...82: return "Rain"
        case 71...77, 85, 86: return "Snow"
        case 95...99: return "Thunderstorms"
        default: return "Conditions unavailable"
        }
    }
    static func compass(_ degrees: Double) -> String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return names[Int(((degrees.truncatingRemainder(dividingBy: 360) + 360) / 45).rounded()) % 8]
    }
}

struct WeatherResponse: Decodable {
    struct Hourly: Decodable {
        let time: [Double]
        let temperature_2m: [Double?]
        let precipitation: [Double?]
        let cloud_cover: [Double?]
        let weather_code: [Int?]
        let wind_speed_10m: [Double?]
        let wind_direction_10m: [Double?]
        let is_day: [Int?]
        let apparent_temperature: [Double?]?
        let relative_humidity_2m: [Double?]?
        let precipitation_probability: [Double?]?
        let wind_gusts_10m: [Double?]?
        let uv_index: [Double?]?
    }
    let hourly: Hourly
    func hours() -> [WeatherHour] {
        let h = hourly
        return h.time.indices.map { index in
            func value<T>(_ items: [T?]) -> T? { items.indices.contains(index) ? items[index] : nil }
            return WeatherHour(date: Date(timeIntervalSince1970: h.time[index]), temperature: value(h.temperature_2m), precipitation: value(h.precipitation), cloudCover: value(h.cloud_cover), code: value(h.weather_code), windSpeed: value(h.wind_speed_10m), windDirection: value(h.wind_direction_10m), isDay: value(h.is_day) == 1, apparentTemperature: value(h.apparent_temperature ?? []), humidity: value(h.relative_humidity_2m ?? []), precipitationProbability: value(h.precipitation_probability ?? []), windGusts: value(h.wind_gusts_10m ?? []), uvIndex: value(h.uv_index ?? []))
        }
    }
}

struct WeatherPlace: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
    var timeZoneID: String? = nil
    static func timezone(_ id: String) -> WeatherPlace? {
        guard let coordinate = DaylightLocation.ribbonCoordinate(for: id) else { return nil }
        return WeatherPlace(id: id, name: TimeZoneCatalog.name(id), latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
    static func prioritized(_ ids: [String]) -> [WeatherPlace] {
        var seen = Set<String>()
        return (ids + TimeZoneCatalog.favorites).filter { seen.insert($0).inserted }.compactMap(timezone)
    }
}

struct WeatherDaySummary {
    let high: Double?
    let low: Double?
    let symbol: String
    let precipitation: Double
    let maxRainChance: Double?
    static func make(_ hours: [WeatherHour]) -> WeatherDaySummary? {
        guard !hours.isEmpty else { return nil }
        let temps = hours.compactMap(\.temperature)
        // Represent the day by its most severe daytime condition.
        let daytime = hours.filter(\.isDay)
        let pool = daytime.isEmpty ? hours : daytime
        func severity(_ code: Int?) -> Int {
            switch code ?? -1 { case 95...99: return 6; case 71...77, 85, 86: return 5; case 61...67, 80...82: return 4; case 51...57: return 3; case 45, 48: return 2; case 3: return 1; default: return 0 }
        }
        let codes = pool.compactMap(\.code)
        let rainy = codes.filter { severity($0) >= 3 }.count
        let code: Int?
        if rainy >= 2 { code = codes.max(by: { severity($0) < severity($1) }) }
        else {
            let cloud = pool.compactMap(\.cloudCover)
            let average = cloud.isEmpty ? 0 : cloud.reduce(0, +) / Double(cloud.count)
            code = average < 25 ? 0 : (average < 70 ? 2 : 3)
        }
        return WeatherDaySummary(high: temps.max(), low: temps.min(), symbol: WeatherHour.symbol(code: code, isDay: true),
                                 precipitation: hours.compactMap(\.precipitation).reduce(0, +),
                                 maxRainChance: hours.compactMap(\.precipitationProbability).max())
    }
}

enum WeatherFeel {
    static func temperature(_ fahrenheit: Double) -> String {
        switch fahrenheit {
        case ...32: return "Freezing"
        case ..<45: return "Very cold"
        case ..<55: return "Cold"
        case ..<65: return "Cool"
        case ..<73: return "Mild"
        case ..<77: return "Pleasantly warm"
        case ..<81: return "Ideal warmth"
        case ..<86: return "Warm"
        case ..<92: return "Quite hot"
        default: return "Very hot"
        }
    }
    static func wind(_ mph: Double, gust: Double?) -> String {
        let description: String
        switch mph {
        case ..<3: description = "Calm · great for volleyball"
        case ..<7: description = "Light breeze · little ball drift"
        case ..<12: description = "Breezy · noticeable ball drift"
        case ..<18: description = "Windy · harder volleyball"
        case ..<25: description = "Strong wind · difficult volleyball"
        default: description = "Very windy · challenging volleyball"
        }
        return description + ((gust ?? mph) >= max(15, mph + 6) ? " · gusty" : "")
    }
    static func humidity(_ percent: Double) -> String {
        switch percent { case ..<30: return "Dry"; case ..<60: return "Moderate"; case ..<80: return "Humid"; default: return "Very humid" }
    }
    static func uv(_ value: Double) -> String {
        switch value { case ..<3: return "Low"; case ..<6: return "Moderate"; case ..<8: return "High"; case ..<11: return "Very high"; default: return "Extreme" }
    }
}

enum WeatherTopBand {
    enum Tone: Equatable { case night, low, moderate, high }
    static func tone(isDay: Bool, uv: Double?) -> Tone {
        guard isDay else { return .night }
        guard let uv, uv.isFinite else { return .low }
        return uv < 3 ? .low : uv < 6 ? .moderate : .high
    }
    static func uiColor(_ tone: Tone) -> UIColor {
        switch tone {
        case .night: return UIColor(red: 0.53, green: 0.57, blue: 0.66, alpha: 1)
        case .low: return UIColor(red: 0.85, green: 0.78, blue: 0.60, alpha: 1)
        case .moderate: return UIColor(red: 0.80, green: 0.67, blue: 0.39, alpha: 1)
        case .high: return UIColor(red: 0.85, green: 0.56, blue: 0.32, alpha: 1)
        }
    }
}

enum WeatherStripPalette {
    static let actualTemperature = Color(red: 0.43, green: 0.29, blue: 0.71)
    static let feelsLikeTemperature = Color(red: 0.56, green: 0.43, blue: 0.77)
    static let humidity = Color(red: 0.35, green: 0.47, blue: 0.64)
    static let rain = Color(red: 0.29, green: 0.59, blue: 0.83)
    static let wind = Color(red: 0.10, green: 0.54, blue: 0.43)
}

enum WeatherUVStyle {
    static func color(_ index: Double) -> Color {
        switch index { case ..<3: return .green; case ..<6: return Color(red: 0.75, green: 0.57, blue: 0.08); case ..<8: return .orange; case ..<11: return .red; default: return .purple }
    }
}

struct OutdoorWeatherWindow {
    let start: Date
    let end: Date
    static func best(hours: [WeatherHour], now: Date) -> OutdoorWeatherWindow? {
        let upcoming = hours.filter { $0.date >= now && $0.date < now.addingTimeInterval(86400) }.sorted { $0.date < $1.date }
        func score(_ hour: WeatherHour) -> Double? {
            guard hour.isDay, let temp = hour.apparentTemperature ?? hour.temperature,
                  let rain = hour.precipitation, let chance = hour.precipitationProbability,
                  let wind = hour.windSpeed, let code = hour.code,
                  !(95...99).contains(code), !(71...77).contains(code), !(85...86).contains(code),
                  temp >= 45, temp <= 90, rain < 0.2, chance <= 35, wind <= 18,
                  (hour.windGusts ?? wind) <= 28, (hour.uvIndex ?? 0) < 8 else { return nil }
            return abs(temp - 68) * 0.7 + chance * 0.3 + wind * 0.5 + (hour.uvIndex ?? 0) * 2
        }
        var best: (OutdoorWeatherWindow, Double)?
        for (a, b) in zip(upcoming, upcoming.dropFirst()) {
            guard b.date.timeIntervalSince(a.date) == 3600, let first = score(a), let second = score(b) else { continue }
            let value = first + second
            if best == nil || value < best!.1 { best = (OutdoorWeatherWindow(start: a.date, end: b.date.addingTimeInterval(3600)), value) }
        }
        return best?.0
    }
}

final class WeatherHourIndex {
    private struct RangeKey: Hashable { let start: Date; let end: Date }
    private let values: [WeatherHour]
    private let sorted: Bool
    private var ranges: [RangeKey: [WeatherHour]] = [:]
    init(_ values: [WeatherHour]) {
        self.values = values
        sorted = zip(values, values.dropFirst()).allSatisfy { $0.date <= $1.date }
    }
    private func lowerBound(_ date: Date) -> Int {
        var low = 0, high = values.count
        while low < high {
            let middle = low + (high - low) / 2
            if values[middle].date < date { low = middle + 1 } else { high = middle }
        }
        return low
    }
    func hours(from start: Date, to end: Date) -> [WeatherHour] {
        guard start < end else { return [] }
        let key = RangeKey(start: start, end: end)
        if let cached = ranges[key] { return cached }
        let result = sorted ? Array(values[lowerBound(start)..<lowerBound(end)]) : values.filter { $0.date >= start && $0.date < end }
        if ranges.count >= 256 { ranges.removeAll(keepingCapacity: true) }
        ranges[key] = result
        return result
    }
    func hour(at date: Date) -> WeatherHour? {
        guard sorted else { return values.first { $0.date == date } }
        let index = lowerBound(date)
        return index < values.count && values[index].date == date ? values[index] : nil
    }
}

@MainActor final class WeatherOverlay: ObservableObject {
    @Published var enabled = UserDefaults.standard.object(forKey: "weatherOverlayEnabled") as? Bool ?? false {
        didSet { UserDefaults.standard.set(enabled, forKey: "weatherOverlayEnabled") }
    }
    @Published var showDailyStrip = UserDefaults.standard.object(forKey: "weatherDailyStrip") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showDailyStrip, forKey: "weatherDailyStrip") }
    }
    @Published var showSky = UserDefaults.standard.object(forKey: "weatherShowSky") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSky, forKey: "weatherShowSky") }
    }
    @Published var showRain = UserDefaults.standard.object(forKey: "weatherShowRain") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showRain, forKey: "weatherShowRain") }
    }
    @Published var showWind = UserDefaults.standard.object(forKey: "weatherShowWind") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showWind, forKey: "weatherShowWind") }
    }
    @Published var showTemperature = UserDefaults.standard.object(forKey: "weatherShowTemperature") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showTemperature, forKey: "weatherShowTemperature") }
    }
    var needsData: Bool { enabled || showDailyStrip }

    @Published private(set) var hours: [WeatherHour] = [] {
        didSet { hourIndex = WeatherHourIndex(hours) }
    }
    private var hourIndex = WeatherHourIndex([])
    @Published private(set) var status = "Weather is off"
    @Published private(set) var city = ""
    @Published private(set) var revision = 0
    @Published private(set) var isLoading = false
    @Published private(set) var selectedLocation: WeatherPlace?
    @Published private(set) var deviceCoordinate: SunCoordinate?
    /// The primary time zone's reference city, used until location is available.
    @Published var fallbackPlace: WeatherPlace? {
        didSet { if fallbackPlace != oldValue && selectedLocation == nil && deviceCoordinate == nil { load() } }
    }
    var locationName: String { selectedLocation?.name ?? (deviceCoordinate != nil ? "My location" : (fallbackPlace?.name ?? "My location")) }
    var locationKey: String {
        if let place = selectedLocation { return "\(place.id):\(place.latitude),\(place.longitude)" }
        if let coordinate = deviceCoordinate { return "device:\((coordinate.latitude * 20).rounded() / 20),\((coordinate.longitude * 20).rounded() / 20)" }
        return fallbackPlace.map { "zone:\($0.id)" } ?? "device:waiting"
    }
    func chooseLocation(_ place: WeatherPlace?) {
        selectedLocation = place
        if let place, let data = try? JSONEncoder().encode(place) { UserDefaults.standard.set(data, forKey: "weatherSelectedPlace") }
        else { UserDefaults.standard.removeObject(forKey: "weatherSelectedPlace") }
        load(force: true)
    }
    func updateDeviceLocation(_ coordinate: SunCoordinate?) {
        guard deviceCoordinate != coordinate else { return }
        deviceCoordinate = coordinate
        if selectedLocation == nil { load() }
    }
    private var loadedID: String?
    private var loadedAt: Date?
    private var request: Task<Void, Never>?
    private var requestID = UUID()
    private let session: URLSession
    init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        if let data = UserDefaults.standard.data(forKey: "weatherSelectedPlace") { selectedLocation = try? JSONDecoder().decode(WeatherPlace.self, from: data) }
    }
    static func url(latitude: Double, longitude: Double) -> URL {
        var parts = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.3f", latitude)), URLQueryItem(name: "longitude", value: String(format: "%.3f", longitude)),
            URLQueryItem(name: "hourly", value: "temperature_2m,precipitation,cloud_cover,weather_code,wind_speed_10m,wind_direction_10m,is_day,apparent_temperature,relative_humidity_2m,precipitation_probability,wind_gusts_10m,uv_index"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"), URLQueryItem(name: "wind_speed_unit", value: "mph"),
            URLQueryItem(name: "precipitation_unit", value: "mm"), URLQueryItem(name: "timezone", value: "GMT"), URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "past_days", value: "7"), URLQueryItem(name: "forecast_days", value: "16")
        ]
        return parts.url!
    }
    func load(force: Bool = false) {
        guard needsData else { request?.cancel(); isLoading = false; status = "Weather is off"; return }
        let locationID = locationKey
        if !force, loadedID == locationID, let loadedAt, Date().timeIntervalSince(loadedAt) < 1200 { return }
        let coordinate = selectedLocation.map { SunCoordinate(latitude: $0.latitude, longitude: $0.longitude) } ?? deviceCoordinate
            ?? fallbackPlace.map { SunCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
        guard let coordinate else {
            status = "Choose a weather city or allow location access"; city = locationName; revision += 1; return
        }
        request?.cancel()
        if loadedID != locationID { hours = []; revision += 1 }
        isLoading = true
        city = locationName; status = "Loading weather for \(city)…"
        let token = UUID(); requestID = token
        request = Task { [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await self.session.data(from: Self.url(latitude: coordinate.latitude, longitude: coordinate.longitude))
                guard !Task.isCancelled, self.requestID == token else { return }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let values = try JSONDecoder().decode(WeatherResponse.self, from: data).hours()
                guard !values.isEmpty else { throw URLError(.zeroByteResource) }
                self.hours = values; self.loadedID = locationID; self.loadedAt = Date()
                self.isLoading = false; self.revision += 1
                self.status = "Hourly weather · \(self.city)"
            } catch {
                guard !Task.isCancelled, self.requestID == token else { return }
                self.isLoading = false
                self.status = "Weather unavailable: " + error.localizedDescription; self.revision += 1
            }
        }
    }
    func hours(on day: Date, calendar: Calendar) -> [WeatherHour] {
        let start = calendar.startOfDay(for: day), end = calendar.date(byAdding: .day, value: 1, to: start)!
        return hours(from: start, to: end)
    }
    func hours(from start: Date, to end: Date) -> [WeatherHour] { hourIndex.hours(from: start, to: end) }
    func hour(at date: Date) -> WeatherHour? { hourIndex.hour(at: date) }
    func summary(on day: Date, calendar: Calendar) -> WeatherDaySummary? { WeatherDaySummary.make(hours(on: day, calendar: calendar)) }
}
