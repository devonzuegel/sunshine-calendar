import Foundation

/// Compact NOAA solar position math for widgets (the app's full version lives in Daylight.swift).
enum SolarClock {
    static func elevation(at date: Date, latitude: Double, longitude: Double) -> Double {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = utc.dateComponents([.hour, .minute, .second], from: date)
        let hour = Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60 + Double(parts.second ?? 0) / 3600
        let ordinal = utc.ordinality(of: .day, in: .year, for: date) ?? 1
        let days = utc.range(of: .day, in: .year, for: date)?.count ?? 365
        let gamma = 2 * Double.pi / Double(days) * (Double(ordinal - 1) + (hour - 12) / 24)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(gamma) - 0.032077 * sin(gamma) - 0.014615 * cos(2 * gamma) - 0.040849 * sin(2 * gamma))
        let declination = 0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma) - 0.006758 * cos(2 * gamma) + 0.000907 * sin(2 * gamma) - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)
        let solarMinutes = hour * 60 + equation + 4 * longitude
        let angle = (solarMinutes / 4 - 180) * Double.pi / 180
        let lat = latitude * Double.pi / 180
        let height = sin(lat) * sin(declination) + cos(lat) * cos(declination) * cos(angle)
        return asin(max(-1, min(1, height))) * 180 / .pi
    }

    /// Apparent sunrise and sunset (−0.833°) on the given calendar day.
    static func sunTimes(on day: Date, latitude: Double, longitude: Double, calendar: Calendar) -> (sunrise: Date?, sunset: Date?) {
        let start = calendar.startOfDay(for: day)
        var sunrise: Date?, sunset: Date?
        var previous = elevation(at: start, latitude: latitude, longitude: longitude) + 0.833
        for minute in stride(from: 5, through: 1440, by: 5) {
            let date = start.addingTimeInterval(Double(minute) * 60)
            let current = elevation(at: date, latitude: latitude, longitude: longitude) + 0.833
            if (previous < 0) != (current < 0) {
                let fraction = -previous / (current - previous)
                let crossing = date.addingTimeInterval(-300 + 300 * fraction)
                if current >= 0 { if sunrise == nil { sunrise = crossing } } else { sunset = crossing }
            }
            previous = current
        }
        return (sunrise, sunset)
    }

    /// Darkness (0 = full daylight, 1 = night) sampled across the day for the daylight bar.
    static func darknessProfile(on day: Date, latitude: Double, longitude: Double, calendar: Calendar, samples: Int = 49) -> [Double] {
        let start = calendar.startOfDay(for: day)
        return (0..<samples).map { index in
            let date = start.addingTimeInterval(Double(index) / Double(samples - 1) * 86400)
            let elevation = elevation(at: date, latitude: latitude, longitude: longitude)
            return min(1, max(0, (-0.833 - elevation) / (18 - 0.833)))
        }
    }

    /// Reference cities for the app's favorite zones (Miami stands in for Eastern time).
    static func referenceCoordinate(for zone: String) -> (latitude: Double, longitude: Double)? {
        switch zone {
        case "America/New_York": return (25.7617, -80.1918)
        case "America/Los_Angeles": return (37.7749, -122.4194)
        case "America/Argentina/Buenos_Aires", "America/Buenos_Aires": return (-34.6037, -58.3816)
        case "America/Denver": return (39.7392, -104.9903)
        case "America/Chicago": return (41.8781, -87.6298)
        case "Europe/London": return (51.5072, -0.1276)
        case "Europe/Paris": return (48.8566, 2.3522)
        case "Europe/Berlin": return (52.52, 13.405)
        case "Asia/Tokyo": return (35.6762, 139.6503)
        case "Australia/Sydney": return (-33.8688, 151.2093)
        default: return nil
        }
    }
}
