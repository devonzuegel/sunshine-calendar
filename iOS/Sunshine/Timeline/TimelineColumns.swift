import UIKit

/// Positioned cards for one day, shared by drawing and hit testing.
struct DayLayoutItem {
    let entry: CalendarEntry
    let rect: CGRect
    let availability: Bool
}

enum DayEventLayout {
    static func items(events: [CalendarEntry], day: Date, calendar: Calendar, metrics: TimelineMetrics, width: CGFloat, availabilityIDs: Set<String>, minuteOfDay: (Date) -> Double) -> [DayLayoutItem] {
        let start = calendar.startOfDay(for: day), end = calendar.startOfNextDay(day)
        let timed = events.filter { !$0.allDay && $0.start < end && $0.end > start }
        let placements = OverlapLayout.columns(timed.filter { !availabilityIDs.contains($0.calendarID) }.map { TimedInterval(id: $0.id, start: max(start, $0.start), end: min(end, $0.end)) })
        let availableWidth = max(10, width - metrics.weatherRailWidth)
        var result: [DayLayoutItem] = []
        for item in timed.sorted(by: { $0.start == $1.start ? ($0.end == $1.end ? $0.id < $1.id : $0.end > $1.end) : $0.start < $1.start }) {
            let availability = availabilityIDs.contains(item.calendarID)
            guard let placement = availability ? EventColumn(column: 0, count: 1) : placements[item.id] else { continue }
            let begin = max(start, item.start), finish = min(end, item.end)
            let top = metrics.y(minute: minuteOfDay(begin))
            let bottomMinute = finish >= end ? 1440 : minuteOfDay(finish)
            let height = max(12, metrics.y(minute: bottomMinute) - top - 1)
            let inset = min(CGFloat(placement.depth) * 8, (availableWidth - 4) / CGFloat(placement.count) * 0.18)
            let gap: CGFloat = 2
            let cardWidth = max(8, (availableWidth - 4 - inset - gap * CGFloat(placement.count - 1)) / CGFloat(placement.count))
            let rect = CGRect(x: 2 + inset + CGFloat(placement.column) * (cardWidth + gap), y: top + 0.5, width: cardWidth, height: height)
            result.append(DayLayoutItem(entry: item, rect: rect, availability: availability))
        }
        return result
    }
}

/// One day of the time grid: hour lines, weather, events and the current-time line.
final class DayColumnView: UIView {
    var day = Date.distantPast
    var calendar = Calendar.current
    var metrics = TimelineMetrics(hourHeight: 58, zoneCount: 1)
    var events: [CalendarEntry] = []
    var availabilityIDs: Set<String> = []
    var selectedID: String?
    var hiddenID: String?
    var weatherHours: [WeatherHour] = []
    var weatherLayers = (sky: true, rain: true, wind: true, temperature: true)
    var weatherEnabled = false
    var minuteOfDay: (Date) -> Double = { _ in 0 }
    var onActivate: ((CalendarEntry) -> Void)?
    private(set) var layoutItems: [DayLayoutItem] = []
    private var layoutWidth: CGFloat = 0
    private var cachedElements: [EventAccessibilityElement] = []
    override var accessibilityElements: [Any]? { get { cachedElements } set {} }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: DayColumnView, _) in view.setNeedsDisplay() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func relayout() {
        layoutWidth = bounds.width
        layoutItems = DayEventLayout.items(events: events, day: day, calendar: calendar, metrics: metrics, width: bounds.width, availabilityIDs: availabilityIDs, minuteOfDay: minuteOfDay)
        // Elements are retained here and anchored to this column, so their screen
        // frames follow scrolling and panning automatically.
        let dayLabel = CalendarDateFormatting.string(day, timeZone: calendar.timeZone, format: "EEEE MMMM d", localized: true)
        cachedElements = layoutItems.map { item in
            let element = EventAccessibilityElement(accessibilityContainer: self)
            element.accessibilityLabel = item.entry.displayTitle + ", " + dayLabel + ", " + EventTimeLabel.string(start: item.entry.start, end: item.entry.end, calendar: calendar)
            element.accessibilityHint = item.entry.writable ? "Double-tap to open. Touch and hold to move." : "Read-only. Double-tap to open."
            element.accessibilityTraits = item.entry.id == selectedID ? [.button, .selected] : .button
            element.accessibilityFrameInContainerSpace = item.rect
            let entry = item.entry
            element.onActivate = { [weak self] in self?.onActivate?(entry) }
            return element
        }
    }

    func item(at point: CGPoint) -> DayLayoutItem? {
        if layoutWidth != bounds.width { relayout() }
        // Prefer the top-most card; expand short cards to a comfortable touch target.
        for candidate in layoutItems.reversed() where !candidate.availability {
            let target = candidate.rect.height < 28 ? candidate.rect.insetBy(dx: 0, dy: -(28 - candidate.rect.height) / 2) : candidate.rect
            if target.contains(point) { return candidate }
        }
        return layoutItems.reversed().first { $0.availability && $0.rect.contains(point) }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if layoutWidth != bounds.width { relayout() }
        let dark = traitCollection.userInterfaceStyle == .dark
        let scale = window?.screen.scale ?? 3
        let hairline = 1 / scale
        let weekend = calendar.isDateInWeekend(day)
        if weekend {
            SunshinePalette.weekendTint.resolvedColor(with: traitCollection).setFill()
            context.fill(CGRect(x: 0, y: metrics.topPadding, width: bounds.width, height: 24 * metrics.hourHeight))
        }
        if weatherEnabled { drawWeather(dark: dark) }
        // Hour and half-hour lines.
        let lines = UIBezierPath(); lines.lineWidth = hairline
        let halves = UIBezierPath(); halves.lineWidth = hairline
        for hour in 0...24 {
            let y = (metrics.y(minute: Double(hour * 60)) * scale).rounded() / scale + hairline / 2
            lines.move(to: CGPoint(x: 0, y: y)); lines.addLine(to: CGPoint(x: bounds.width, y: y))
            if hour < 24 && metrics.hourHeight >= 44 {
                let half = (metrics.y(minute: Double(hour * 60 + 30)) * scale).rounded() / scale + hairline / 2
                halves.move(to: CGPoint(x: 0, y: half)); halves.addLine(to: CGPoint(x: bounds.width, y: half))
            }
        }
        SunshinePalette.halfHourLine.resolvedColor(with: traitCollection).setStroke(); halves.stroke()
        SunshinePalette.gridLine.resolvedColor(with: traitCollection).setStroke(); lines.stroke()
        let divider = UIBezierPath(); divider.lineWidth = hairline
        divider.move(to: CGPoint(x: hairline / 2, y: 0)); divider.addLine(to: CGPoint(x: hairline / 2, y: bounds.height))
        SunshinePalette.gridLine.resolvedColor(with: traitCollection).setStroke(); divider.stroke()

        // Availability backdrops first so real events stay on top.
        for item in layoutItems where item.availability && item.entry.id != hiddenID {
            EventCardRenderer.drawAvailability(item.entry, in: item.rect, dark: dark, selected: item.entry.id == selectedID)
        }
        let cards = layoutItems.filter { !$0.availability }
        let style = EventCardRenderer.Style(dark: dark, calendar: calendar)
        for (index, item) in cards.enumerated() where item.entry.id != hiddenID {
            let overlaps = cards[..<index].map { item.rect.intersection($0.rect) }.filter { !$0.isNull && !$0.isEmpty }
            var cardStyle = style
            cardStyle.selected = item.entry.id == selectedID
            EventCardRenderer.draw(item.entry, in: item.rect, style: cardStyle, overlapRects: overlaps)
        }
        // Resize handles on the selected, editable card.
        if let selected = cards.first(where: { $0.entry.id == selectedID && $0.entry.id != hiddenID }), selected.entry.writable {
            drawHandles(for: selected)
        }
        drawNowLine()
    }

    private func drawHandles(for item: DayLayoutItem) {
        let color = item.entry.color
        let background = SunshinePalette.background.resolvedColor(with: traitCollection)
        let start = calendar.startOfDay(for: day), end = calendar.startOfNextDay(day)
        var points: [CGPoint] = []
        if item.entry.start >= start { points.append(CGPoint(x: item.rect.maxX - 14, y: item.rect.minY)) }
        if item.entry.end <= end { points.append(CGPoint(x: item.rect.minX + 14, y: item.rect.maxY)) }
        for point in points {
            let circle = UIBezierPath(ovalIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
            background.setFill(); circle.fill()
            color.setStroke(); circle.lineWidth = 2; circle.stroke()
        }
    }

    private func drawNowLine() {
        let now = Date()
        let start = calendar.startOfDay(for: day)
        let end = calendar.startOfNextDay(day)
        let y = metrics.y(minute: minuteOfDay(now))
        if now >= start && now < end {
            UIColor.systemRed.setStroke()
            let line = UIBezierPath(); line.lineWidth = 1.5
            line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: bounds.width, y: y)); line.stroke()
            UIColor.systemRed.setFill()
            UIBezierPath(ovalIn: CGRect(x: -3.5, y: y - 3.5, width: 7, height: 7)).fill()
        } else {
            UIColor.systemRed.withAlphaComponent(0.18).setStroke()
            let line = UIBezierPath(); line.lineWidth = 0.75
            line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: bounds.width, y: y)); line.stroke()
        }
    }

    private func drawWeather(dark: Bool) {
        guard !weatherHours.isEmpty else { return }
        let rail = metrics.weatherRailWidth
        let railX = bounds.width - rail
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 10, weight: .regular)
        for hour in weatherHours {
            let y = metrics.y(minute: minuteOfDay(hour.date))
            let band = CGRect(x: 0, y: y, width: bounds.width, height: metrics.hourHeight)
            if weatherLayers.sky, let cloud = hour.cloudCover.map({ $0 / 100 }) {
                (hour.isDay && cloud < 0.3 ? UIColor.systemYellow : UIColor.systemGray).withAlphaComponent(dark ? 0.03 + cloud * 0.04 : 0.025 + cloud * 0.035).setFill()
                UIRectFill(band)
            }
            if weatherLayers.rain, let rain = hour.precipitation, rain > 0.05 {
                UIColor.systemBlue.withAlphaComponent(min(0.18, 0.03 + rain * 0.03)).setFill()
                UIRectFill(band)
            }
            WeatherTopBand.uiColor(WeatherTopBand.tone(isDay: hour.isDay, uv: hour.uvIndex)).withAlphaComponent(hour.isDay ? 0.55 : 0.7).setFill()
            UIRectFill(CGRect(x: bounds.width - 3, y: y, width: 3, height: metrics.hourHeight + 0.5))
            if weatherLayers.wind, let wind = hour.windSpeed, wind > 4 {
                UIColor.systemTeal.withAlphaComponent(min(0.6, wind / 45)).setFill()
                UIRectFill(CGRect(x: bounds.width - 6, y: y, width: 2.5, height: metrics.hourHeight))
            }
            let hourValue = calendar.component(.hour, from: hour.date)
            let every = metrics.hourHeight >= 70 ? 1 : (metrics.hourHeight >= 45 ? 2 : 3)
            guard rail > 0, hourValue % every == 0 else { continue }
            let tint: UIColor = hour.symbol.hasPrefix("sun.") ? .systemOrange : .secondaryLabel
            if let symbol = UIImage(systemName: hour.symbol, withConfiguration: symbolConfig)?.withTintColor(tint, renderingMode: .alwaysOriginal) {
                symbol.draw(in: CGRect(x: railX + 2, y: y + 3, width: 12, height: 11))
            }
            if weatherLayers.temperature, let temp = hour.temperature, metrics.hourHeight >= 40 {
                let value = WeatherTemperature(fahrenheit: temp)
                (value.shortCelsius as NSString).draw(at: CGPoint(x: railX + 1, y: y + 15), withAttributes: [.font: UIFont.systemFont(ofSize: 8, weight: .medium), .foregroundColor: UIColor.secondaryLabel])
                if metrics.hourHeight >= 56 {
                    (value.shortFahrenheit as NSString).draw(at: CGPoint(x: railX + 1, y: y + 25), withAttributes: [.font: UIFont.systemFont(ofSize: 7), .foregroundColor: UIColor.tertiaryLabel])
                }
            }
        }
    }
}

/// The fixed time gutter: one ribbon per time zone, with daylight shading.
final class GutterView: UIView {
    var metrics = TimelineMetrics(hourHeight: 58, zoneCount: 1)
    var zones: [TimeZone] = [.current]
    var calendar = Calendar.current
    var referenceDay = Date()
    var daylight: DaylightLocation?
    var minuteOfDay: (Date) -> Double = { _ in 0 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GutterView, _) in view.setNeedsDisplay() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        let gridTop = metrics.topPadding, gridHeight = 24 * metrics.hourHeight
        var sunMarkers: [Int: CGFloat] = [:]
        for (index, zone) in zones.enumerated() {
            let primary = index == zones.count - 1
            let column = CGRect(x: metrics.columnX(index), y: gridTop, width: metrics.columnWidth(index), height: gridHeight)
            guard let daylight, let profile = daylight.elevationProfile(on: referenceDay, calendar: calendar, coordinate: daylight.coordinate(forZone: zone, isPrimary: primary)) else { continue }
            SunshinePalette.daylightWarm.resolvedColor(with: traitCollection).setFill()
            context.fill(column)
            let night = dark ? UIColor.black : SunshinePalette.nightLight
            let maximumAlpha: CGFloat = dark ? 0.42 : 0.16
            let colors = profile.map { night.withAlphaComponent(maximumAlpha * CGFloat(DaylightMath.darkness(elevation: $0, mode: daylight.twilightMode))).cgColor }
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
                context.saveGState()
                context.clip(to: column)
                context.drawLinearGradient(gradient, start: CGPoint(x: column.midX, y: column.minY), end: CGPoint(x: column.midX, y: column.maxY), options: [])
                context.restoreGState()
            }
            if let minute = DaylightMath.peakMinute(profile: profile),
               let sun = UIImage(systemName: "sun.max.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9))?.withTintColor(SunshinePalette.sunInk.resolvedColor(with: traitCollection), renderingMode: .alwaysOriginal) {
                let y = metrics.y(minute: minute)
                sun.draw(in: CGRect(x: column.minX + 2, y: y - 5, width: 10, height: 10))
                sunMarkers[index] = y
            }
        }
        // Hour labels per zone, using the primary zone's day as reference.
        let labelDay = calendar.startOfDay(for: referenceDay)
        let every = metrics.hourHeight < 40 ? 2 : 1
        for hour in stride(from: 0, through: 24, by: 1) {
            let y = metrics.y(minute: Double(hour * 60))
            let instant = hour == 24 ? calendar.startOfNextDay(labelDay) : calendar.date(bySettingHour: hour, minute: 0, second: 0, of: labelDay)!
            for (index, zone) in zones.enumerated() {
                let primary = index == zones.count - 1
                guard hour % every == 0, hour > 0 || !primary || true else { continue }
                if hour == 24 && primary { continue }
                var clock = calendar; clock.timeZone = zone
                let parts = clock.dateComponents([.hour, .minute], from: instant)
                var label = CalendarDateFormatting.string(instant, timeZone: zone, format: parts.minute == 0 ? "ha" : "h:mm", locale: Locale(identifier: "en_US_POSIX")).lowercased()
                if parts.hour == 12 && parts.minute == 0 { label = primary ? "noon" : "12pm" }
                let font = UIFont.systemFont(ofSize: (primary ? 10 : 9) * AppTextSize.points(1), weight: primary ? .medium : .regular)
                let color: UIColor = primary ? .secondaryLabel : .tertiaryLabel
                let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .right
                let width = metrics.columnWidth(index) - 5
                // The solar-noon sun marks its own time; don't let a label collide with it.
                if let sunY = sunMarkers[index], abs(sunY - y) < 9,
                   (label as NSString).size(withAttributes: [.font: font]).width + 13 > width { continue }
                (label as NSString).draw(in: CGRect(x: metrics.columnX(index), y: y - font.lineHeight / 2, width: width, height: font.lineHeight), withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
                if !primary {
                    let local = clock.dateComponents([.year, .month, .day], from: instant)
                    let reference = calendar.dateComponents([.year, .month, .day], from: hour == 24 ? labelDay.addingTimeInterval(1) : instant)
                    if local != reference, hour % 3 == 0 {
                        var neutral = Calendar(identifier: .gregorian); neutral.timeZone = TimeZone(secondsFromGMT: 0)!
                        if let a = neutral.date(from: reference), let b = neutral.date(from: local) {
                            let delta = neutral.dateComponents([.day], from: a, to: b).day ?? 0
                            ((delta > 0 ? "+1d" : "−1d") as NSString).draw(in: CGRect(x: metrics.columnX(index), y: y + font.lineHeight / 2, width: width, height: 9), withAttributes: [.font: UIFont.systemFont(ofSize: 6.5), .foregroundColor: UIColor.tertiaryLabel, .paragraphStyle: paragraph])
                        }
                    }
                }
            }
        }
        // Ribbon separators.
        let scale = window?.screen.scale ?? 3
        let separators = UIBezierPath(); separators.lineWidth = 1 / scale
        for index in 1..<max(1, zones.count) {
            let x = metrics.columnX(index)
            separators.move(to: CGPoint(x: x, y: gridTop)); separators.addLine(to: CGPoint(x: x, y: gridTop + gridHeight))
        }
        SunshinePalette.gridLine.resolvedColor(with: traitCollection).setStroke(); separators.stroke()
        drawNowBadge()
    }

    private func drawNowBadge() {
        let now = Date()
        let y = metrics.y(minute: minuteOfDay(now))
        let label = CalendarDateFormatting.string(now, timeZone: calendar.timeZone, format: "h:mm", locale: Locale(identifier: "en_US_POSIX"))
        let font = UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let width = (label as NSString).size(withAttributes: [.font: font]).width + 9
        let primaryIndex = zones.count - 1
        let x = metrics.columnX(primaryIndex) + metrics.columnWidth(primaryIndex) - width - 1
        let badge = CGRect(x: x, y: y - 7.5, width: width, height: 15)
        UIColor.systemRed.setFill()
        UIBezierPath(roundedRect: badge, cornerRadius: 7.5).fill()
        (label as NSString).draw(at: CGPoint(x: badge.minX + 4.5, y: badge.midY - font.lineHeight / 2), withAttributes: [.font: font, .foregroundColor: UIColor.white])
    }
}

/// Day headings that slide with the grid: weekday, date and optional weather.
final class DayHeaderStripView: UIView {
    var firstDay = Date()
    var dayCount = 3
    var dayWidth: CGFloat = 100
    var calendar = Calendar.current
    var weather: WeatherOverlay?
    var showWeather = false
    var dayRange: Int { dayCount + 2 } // one extra day on each side

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: DayHeaderStripView, _) in view.setNeedsDisplay() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func day(atX x: CGFloat) -> Date { calendar.addingDays(Int(floor(x / dayWidth)), to: firstDay) }

    override func draw(_ rect: CGRect) {
        let scale = AppTextSize.points(1)
        let narrow = dayWidth < 46
        for index in 0..<dayRange {
            let date = calendar.addingDays(index, to: firstDay)
            let x = CGFloat(index) * dayWidth
            let today = calendar.isDateInToday(date)
            let weekend = calendar.isDateInWeekend(date)
            let weekdayFormat = narrow ? "EEEEE" : (dayWidth > 160 ? "EEEE" : "EEE")
            let weekday = CalendarDateFormatting.string(date, timeZone: calendar.timeZone, format: weekdayFormat, localized: true).uppercased()
            let weekdayFont = UIFont.systemFont(ofSize: 10 * scale, weight: .semibold)
            let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
            (weekday as NSString).draw(in: CGRect(x: x, y: 3, width: dayWidth, height: weekdayFont.lineHeight),
                                       withAttributes: [.font: weekdayFont, .kern: 0.4, .foregroundColor: today ? UIColor.systemRed : (weekend ? UIColor.tertiaryLabel : UIColor.secondaryLabel), .paragraphStyle: paragraph])
            let number = CalendarDateFormatting.string(date, timeZone: calendar.timeZone, format: "d", locale: Locale(identifier: "en_US_POSIX"))
            let numberFont = UIFont.systemFont(ofSize: 17 * scale, weight: today ? .bold : .medium)
            let numberY: CGFloat = 4 + weekdayFont.lineHeight
            if today {
                let diameter = numberFont.lineHeight + 4
                UIColor.systemRed.setFill()
                UIBezierPath(ovalIn: CGRect(x: x + dayWidth / 2 - diameter / 2, y: numberY - 2, width: diameter, height: diameter)).fill()
            }
            (number as NSString).draw(in: CGRect(x: x, y: numberY, width: dayWidth, height: numberFont.lineHeight),
                                      withAttributes: [.font: numberFont, .foregroundColor: today ? UIColor.white : (weekend ? UIColor.secondaryLabel : UIColor.label), .paragraphStyle: paragraph])
            if showWeather, let weather, let summary = weather.summary(on: date, calendar: calendar) {
                let y = numberY + numberFont.lineHeight + 5
                let tint: UIColor = summary.symbol.hasPrefix("sun.") ? .systemOrange : .secondaryLabel
                let font = UIFont.systemFont(ofSize: 9.5 * scale, weight: .medium)
                var text = ""
                if let high = summary.high, let low = summary.low {
                    let h = WeatherTemperature(fahrenheit: high), l = WeatherTemperature(fahrenheit: low)
                    text = dayWidth > 90 ? "\(h.shortCelsius)/\(l.shortCelsius)" : h.shortCelsius
                }
                let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
                let total = 13 + 2 + textWidth
                let startX = x + (dayWidth - total) / 2
                UIImage(systemName: summary.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10))?.withTintColor(tint, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: startX, y: y, width: 13, height: 12))
                (text as NSString).draw(at: CGPoint(x: startX + 15, y: y), withAttributes: [.font: font, .foregroundColor: UIColor.secondaryLabel])
            }
        }
    }
}

/// All-day events as continuous bars across the visible days.
final class AllDayStripView: UIView {
    static let rowHeight: CGFloat = 20
    static let rowGap: CGFloat = 2
    var firstDay = Date()
    var dayCount = 3
    var dayWidth: CGFloat = 100
    var calendar = Calendar.current
    var events: [CalendarEntry] = []
    var expanded = false
    var selectedID: String?
    private(set) var spans: [(entry: CalendarEntry, rect: CGRect)] = []
    private(set) var rowCount = 0
    var dayRange: Int { dayCount + 2 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: AllDayStripView, _) in view.setNeedsDisplay() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func relayout() {
        let laid = AllDayLayout.spans(events.map { entry in
            let span = entry.displayInterval(in: calendar)
            return TimedInterval(id: entry.id, start: span.start, end: span.end)
        }, weekStart: firstDay, calendar: calendar, dayCount: dayRange)
        rowCount = (laid.map(\.row).max() ?? -1) + 1
        let visibleRows = expanded ? rowCount : min(rowCount, 2)
        spans = laid.compactMap { span in
            guard span.row < visibleRows, let entry = events.first(where: { $0.id == span.id }) else { return nil }
            let rect = CGRect(x: CGFloat(span.firstDay) * dayWidth + 2, y: 3 + CGFloat(span.row) * (Self.rowHeight + Self.rowGap), width: CGFloat(span.endDay - span.firstDay) * dayWidth - 4, height: Self.rowHeight)
            return (entry, rect)
        }
    }
    var hiddenCount: Int { expanded ? 0 : max(0, events.count - spans.count) }
    static func height(rows: Int, expanded: Bool) -> CGFloat {
        guard rows > 0 else { return 0 }
        let visible = expanded ? rows : min(rows, 2)
        return 6 + CGFloat(visible) * (rowHeight + rowGap) + (rows > 2 && !expanded ? 0 : 0)
    }
    func entry(at point: CGPoint) -> CalendarEntry? { spans.last { $0.rect.contains(point) }?.entry }

    override func draw(_ rect: CGRect) {
        let dark = traitCollection.userInterfaceStyle == .dark
        for span in spans {
            var style = EventCardRenderer.Style(dark: dark, calendar: calendar)
            style.selected = span.entry.id == selectedID
            EventCardRenderer.draw(span.entry, in: span.rect, style: style)
        }
    }
}
