import SwiftUI
import UIKit

// MARK: - Colors

extension UIColor {
    /// Mirrors AppKit's `NSColor.blended(withFraction:of:)` in sRGB.
    func blended(withFraction fraction: CGFloat, of other: UIColor) -> UIColor {
        guard let a = rgba, let b = other.rgba else { return self }
        let t = min(1, max(0, fraction))
        return UIColor(red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t, alpha: a.3 + (b.3 - a.3) * t)
    }
    /// sRGB components, converting from other color spaces (e.g. Display P3 calendar colors).
    var rgba: (CGFloat, CGFloat, CGFloat, CGFloat)? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if getRed(&r, green: &g, blue: &b, alpha: &a) { return (r, g, b, a) }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
              let c = converted.components, c.count >= 3 else { return nil }
        return (c[0], c[1], c[2], c.count >= 4 ? c[3] : 1)
    }
    var hueKey: (hue: CGFloat, saturation: CGFloat, brightness: CGFloat) {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        if !getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha), let c = rgba {
            UIColor(red: c.0, green: c.1, blue: c.2, alpha: c.3).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        }
        return (hue, saturation, brightness)
    }
    /// Event card fill: the page background tinted with the calendar color.
    func cardFill(dark: Bool, selected: Bool = false) -> UIColor {
        let base: UIColor = dark ? UIColor(white: 0.11, alpha: 1) : .white
        return base.blended(withFraction: selected ? 0.30 : (dark ? 0.24 : 0.15), of: self)
    }
    /// Event card text: the calendar color darkened (light mode) or lightened (dark mode).
    func cardInk(dark: Bool) -> UIColor {
        blended(withFraction: dark ? 0.35 : 0.48, of: dark ? .white : .black)
    }
    static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}

enum SunshinePalette {
    static let sun = UIColor(red: 0.95, green: 0.58, blue: 0.04, alpha: 1)
    static let sunInk = UIColor.dynamic(light: UIColor(red: 0.72, green: 0.45, blue: 0.06, alpha: 0.95),
                                        dark: UIColor.systemYellow.withAlphaComponent(0.9))
    static let gridLine = UIColor.dynamic(light: UIColor(white: 0.87, alpha: 1), dark: UIColor(white: 0.27, alpha: 1))
    static let halfHourLine = UIColor.dynamic(light: UIColor(white: 0.93, alpha: 1), dark: UIColor(white: 0.19, alpha: 1))
    static let background = UIColor.dynamic(light: .white, dark: UIColor(white: 0.11, alpha: 1))
    static let chrome = UIColor.dynamic(light: UIColor(red: 0.985, green: 0.978, blue: 0.965, alpha: 1), dark: UIColor(white: 0.13, alpha: 1))
    static let daylightWarm = UIColor.dynamic(light: UIColor(red: 1, green: 0.91, blue: 0.62, alpha: 0.16),
                                              dark: UIColor(red: 0.95, green: 0.82, blue: 0.5, alpha: 0.06))
    static let nightLight = UIColor(red: 0.35, green: 0.39, blue: 0.49, alpha: 1)
    static let weekendTint = UIColor.dynamic(light: UIColor(red: 0.98, green: 0.975, blue: 0.96, alpha: 1), dark: UIColor(white: 0.10, alpha: 1))
}

extension Color {
    static let sunshine = Color(uiColor: SunshinePalette.sun)
    static let sunshineChrome = Color(uiColor: SunshinePalette.chrome)
    static let sunshineBackground = Color(uiColor: SunshinePalette.background)
}

// MARK: - Text size

/// Matches the Mac app's adjustable text scale (80%–160%).
@MainActor final class AppTextSize: ObservableObject {
    static let shared = AppTextSize()
    static let minimum: CGFloat = 0.8
    static let maximum: CGFloat = 1.6
    @Published var scale: CGFloat {
        didSet { UserDefaults.standard.set(Double(scale), forKey: "textScale") }
    }
    private init() {
        let saved = UserDefaults.standard.double(forKey: "textScale")
        scale = saved == 0 ? 1 : min(Self.maximum, max(Self.minimum, CGFloat(saved)))
    }
    nonisolated static func points(_ value: CGFloat) -> CGFloat {
        let saved = UserDefaults.standard.double(forKey: "textScale")
        return value * (saved == 0 ? 1 : CGFloat(saved))
    }
}

// MARK: - Date formatting

// Formatters are shared only for identical locale/zone/format settings.
enum CalendarDateFormatting {
    private static let lock = NSLock()
    private static var formatters: [String: DateFormatter] = [:]
    static func string(_ date: Date, timeZone: TimeZone, format: String, locale: Locale = .current, localized: Bool = false) -> String {
        let key = "\(locale.identifier)|\(timeZone.identifier)|\(localized)|\(format)"
        lock.lock(); defer { lock.unlock() }
        let formatter: DateFormatter
        if let existing = formatters[key] { formatter = existing }
        else {
            formatter = DateFormatter(); formatter.locale = locale; formatter.timeZone = timeZone
            if localized { formatter.setLocalizedDateFormatFromTemplate(format) } else { formatter.dateFormat = format }
            if formatters.count > 128 { formatters.removeAll() }
            formatters[key] = formatter
        }
        return formatter.string(from: date)
    }
    static func clock(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let minute = calendar.component(.minute, from: date)
        return string(date, timeZone: timeZone, format: minute == 0 ? "ha" : "h:mma", locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }
}

// MARK: - Haptics

@MainActor enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let impact = UIImpactFeedbackGenerator(style: .medium)
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let notification = UINotificationFeedbackGenerator()
    static func tick() { selection.selectionChanged() }
    static func lift() { impact.impactOccurred() }
    static func tap() { light.impactOccurred(intensity: 0.7) }
    static func success() { notification.notificationOccurred(.success) }
    static func warning() { notification.notificationOccurred(.warning) }
}

// MARK: - Small helpers

extension Calendar {
    func startOfNextDay(_ date: Date) -> Date { self.date(byAdding: .day, value: 1, to: startOfDay(for: date))! }
    func addingDays(_ days: Int, to date: Date) -> Date { self.date(byAdding: .day, value: days, to: date)! }
    /// The next wall-clock time on a `step`-minute boundary (e.g. quarter hour).
    func roundedUp(_ date: Date, minutes step: Int) -> Date {
        let parts = dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let floor = self.date(from: parts), let minute = parts.minute else { return date }
        var add = (step - minute % step) % step
        if add == 0 && floor < date { add = step }
        return self.date(byAdding: .minute, value: add, to: floor) ?? date
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A list-row button that keeps its label's own colors instead of the accent tint.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}
extension ButtonStyle where Self == RowButtonStyle {
    static var row: RowButtonStyle { RowButtonStyle() }
}

extension View {
    @ViewBuilder func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition { transform(self) } else { self }
    }
}
