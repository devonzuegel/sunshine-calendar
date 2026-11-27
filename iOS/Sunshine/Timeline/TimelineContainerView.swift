import UIKit

/// Callbacks from the timeline to SwiftUI and the calendar store.
struct TimelineActions {
    var open: (CalendarEntry) -> Void = { _ in }
    var create: (Date, Int, Bool) -> Void = { _, _, _ in }
    var move: (CalendarEntry, Date, Date, Bool?, String) -> Void = { _, _, _, _, _ in }
    var select: (String?) -> Void = { _ in }
    var settle: (Date) -> Void = { _ in }
    var openDay: (Date) -> Void = { _ in }
    var openForecast: (Date) -> Void = { _ in }
    var toggleAllDay: () -> Void = {}
    var openTimeZones: () -> Void = {}
    var placementChanged: (Date) -> Void = { _ in }
    var zoomChanged: (CGFloat) -> Void = { _ in }
}

/// A task being placed from the Event Bank: a draggable ghost on the grid.
struct TimelinePlacement: Equatable {
    var id: UUID
    var title: String
    var minutes: Int
    var color: UIColor
    var start: Date
}

final class GhostCardView: UIView {
    var entry: CalendarEntry? { didSet { setNeedsDisplay() } }
    var calendar = Calendar.current
    var dashed = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; isOpaque = false; contentMode = .redraw; isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        guard let entry else { return }
        let card = bounds.insetBy(dx: 1, dy: 1)
        if dashed {
            let path = UIBezierPath(roundedRect: card, cornerRadius: 6)
            entry.color.withAlphaComponent(0.12).setFill(); path.fill()
            entry.color.setStroke(); path.lineWidth = 1.5; path.setLineDash([5, 3], count: 2, phase: 0); path.stroke()
            let font = UIFont.systemFont(ofSize: 11.5, weight: .semibold)
            let text = NSAttributedString(string: "＋ " + entry.title, attributes: [.font: font, .foregroundColor: entry.color.cardInk(dark: traitCollection.userInterfaceStyle == .dark)])
            text.draw(with: card.insetBy(dx: 7, dy: 4), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        } else {
            EventCardRenderer.draw(entry, in: card, style: EventCardRenderer.Style(dark: traitCollection.userInterfaceStyle == .dark, ghost: true, calendar: calendar))
        }
    }
}

final class BubbleLabel: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        textColor = .white
        backgroundColor = UIColor.label.withAlphaComponent(0.85)
        layer.cornerRadius = 9; layer.masksToBounds = true
        textAlignment = .center
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 16, height: max(18, size.height + 4))
    }
}

final class TimelineContainerView: UIView, UIGestureRecognizerDelegate, UIScrollViewDelegate {
    weak var store: CalendarStore?
    var actions = TimelineActions()

    private let zoneLabels = UIView()
    private let headerClip = UIView()
    private let headerStrip = DayHeaderStripView()
    private let allDayGutter = UIButton(type: .system)
    private let allDayClip = UIView()
    private let allDayStrip = AllDayStripView()
    private let hairline = UIView()
    let scrollView = UIScrollView()
    private let content = UIView()
    private let gutter = GutterView()
    private let daysClip = UIView()
    private var columns: [Date: DayColumnView] = [:]
    private var reusable: [DayColumnView] = []
    private let ghost = GhostCardView()
    private let hint = GhostCardView()
    private let bubble = BubbleLabel()

    private(set) var metrics = TimelineMetrics(hourHeight: TimelineMetrics.savedHourHeight, zoneCount: 1)
    private var render: TimelineRenderState?
    private var baseDay = Calendar.current.startOfDay(for: Date())
    private var dayCount = 3
    private var calendar = Calendar.current
    private var panOffset: CGFloat = 0
    private var panBaseOffset: CGFloat = 0
    private var animatingSettle = false
    private var didInitialScroll = false
    private var nowTimer: Timer?
    private var headerHeight: CGFloat = 44
    private var allDayHeight: CGFloat = 0

    private var dayWidth: CGFloat { max(1, (bounds.width - metrics.gutterWidth) / CGFloat(dayCount)) }

    // Gestures
    private let tap = UITapGestureRecognizer()
    private let longPress = UILongPressGestureRecognizer()
    private let selectionPan = UIPanGestureRecognizer()
    private let dayPan = UIPanGestureRecognizer()
    private let headerPan = UIPanGestureRecognizer()
    private let allDayPan = UIPanGestureRecognizer()
    /// The last day this view reported to the store after a swipe.
    private var reportedDay: Date?
    private var panning: Bool { [dayPan, headerPan, allDayPan].contains { $0.state == .began || $0.state == .changed } }
    private let pinch = UIPinchGestureRecognizer()
    private var touchDown: CGPoint = .zero

    // Dragging
    private struct DragSession {
        enum Kind { case move, resizeStart, resizeEnd, create, place }
        let kind: Kind
        var entry: CalendarEntry
        var grabOffset: TimeInterval = 0
        var anchor: Date = Date()
        var start: Date
        var end: Date
    }
    private var drag: DragSession?
    private var lastDragPoint: CGPoint = .zero // in self coordinates
    private var displayLink: CADisplayLink?
    private var edgeDwellStart: CFTimeInterval?
    private var placement: TimelinePlacement?
    private var pendingCreation: (start: Date, minutes: Int)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = SunshinePalette.background
        clipsToBounds = true
        headerClip.clipsToBounds = true
        allDayClip.clipsToBounds = true
        daysClip.clipsToBounds = true
        addSubview(zoneLabels)
        addSubview(headerClip); headerClip.addSubview(headerStrip)
        addSubview(allDayGutter)
        addSubview(allDayClip); allDayClip.addSubview(allDayStrip)
        addSubview(scrollView)
        addSubview(hairline)
        scrollView.addSubview(content)
        content.addSubview(gutter)
        content.addSubview(daysClip)
        daysClip.addSubview(hint)
        daysClip.addSubview(ghost)
        content.addSubview(bubble)
        hint.dashed = true
        hint.isHidden = true; ghost.isHidden = true; bubble.isHidden = true
        hairline.backgroundColor = SunshinePalette.gridLine
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.delegate = self
        scrollView.contentInsetAdjustmentBehavior = .never
        allDayGutter.titleLabel?.font = .systemFont(ofSize: 9, weight: .medium)
        allDayGutter.setTitleColor(.tertiaryLabel, for: .normal)
        allDayGutter.contentHorizontalAlignment = .right
        allDayGutter.contentVerticalAlignment = .top
        allDayGutter.contentEdgeInsets = UIEdgeInsets(top: 7, left: 0, bottom: 0, right: 5)
        allDayGutter.addAction(UIAction { [weak self] _ in self?.actions.toggleAllDay() }, for: .touchUpInside)

        tap.addTarget(self, action: #selector(handleTap(_:)))
        longPress.addTarget(self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.32
        longPress.delegate = self
        selectionPan.addTarget(self, action: #selector(handleSelectionPan(_:)))
        selectionPan.delegate = self
        selectionPan.maximumNumberOfTouches = 1
        dayPan.addTarget(self, action: #selector(handleDayPan(_:)))
        dayPan.delegate = self
        dayPan.maximumNumberOfTouches = 1
        pinch.addTarget(self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        tap.delegate = self
        for recognizer in [tap, longPress, selectionPan, dayPan, pinch] as [UIGestureRecognizer] { scrollView.addGestureRecognizer(recognizer) }
        scrollView.panGestureRecognizer.require(toFail: selectionPan)
        scrollView.panGestureRecognizer.require(toFail: dayPan)
        dayPan.require(toFail: selectionPan)

        let headerTap = UITapGestureRecognizer(target: self, action: #selector(handleHeaderTap(_:)))
        headerClip.addGestureRecognizer(headerTap)
        headerPan.addTarget(self, action: #selector(handleDayPan(_:)))
        headerPan.delegate = self
        headerPan.maximumNumberOfTouches = 1
        headerClip.addGestureRecognizer(headerPan)
        let allDayTap = UITapGestureRecognizer(target: self, action: #selector(handleAllDayTap(_:)))
        allDayClip.addGestureRecognizer(allDayTap)
        allDayPan.addTarget(self, action: #selector(handleDayPan(_:)))
        allDayPan.delegate = self
        allDayPan.maximumNumberOfTouches = 1
        allDayClip.addGestureRecognizer(allDayPan)
        let zoneTap = UITapGestureRecognizer(target: self, action: #selector(handleZoneTap))
        zoneLabels.addGestureRecognizer(zoneTap)

        nowTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshNow() }
        }
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { nowTimer?.invalidate() }

    // MARK: - Updates from the store

    func update(store: CalendarStore, placement newPlacement: TimelinePlacement?) {
        self.store = store
        let weather = store.weather
        let state = TimelineRenderState(baseDay: store.firstVisibleDay, dayCount: store.visibleDayCount, zoneIDs: store.clockZones.map(\.identifier), revision: store.revision, selectedID: store.selectedEventID, daylightRevision: store.daylight.revision, daylightEnabled: store.daylight.enabled, weatherRevision: weather.revision, weatherEnabled: weather.enabled, weatherStrip: weather.showDailyStrip, weatherLayers: [weather.showSky, weather.showRain, weather.showWind, weather.showTemperature], allDayExpanded: store.allDayExpanded, textScale: AppTextSize.points(1))
        let placementChanged = newPlacement != placement
        placement = newPlacement
        guard state != render || placementChanged else { return }
        let previous = render
        render = state
        calendar = store.calendar
        let countChanged = dayCount != state.dayCount
        dayCount = state.dayCount
        _ = recomputeGeometry()
        // While placing a bank task the grid still follows "Today" and date jumps.
        if (drag == nil || drag?.kind == .place) && !animatingSettle && !panning {
            if let previous, previous.baseDay != state.baseDay, !countChanged, previous.dayCount == state.dayCount,
               baseDay != state.baseDay, window != nil {
                animateExternalJump(to: state.baseDay)
            } else if baseDay != state.baseDay || countChanged {
                baseDay = state.baseDay
                panOffset = 0
            }
        }
        reloadAll()
        if let placement { showPlacement(placement) } else if drag?.kind == .place { endDrag(commit: false) } else if ghost.isHidden == false && drag == nil { hideGhost() }
        if previous == nil || countChanged { didInitialScroll = false; setNeedsLayout() }
    }

    /// Ribbons shown in the gutter. On a narrow phone grid (e.g. a 7-day week in
    /// portrait) only the primary ribbon is shown so the days keep usable width;
    /// the weather rail likewise appears only when columns are wide enough.
    private var zones: [TimeZone] = [.current]
    @discardableResult private func recomputeGeometry() -> Bool {
        guard let store else { return false }
        let all = store.clockZones
        let width = bounds.width > 0 ? bounds.width : (window?.bounds.width ?? 390)
        var candidate = metrics
        candidate.zoneCount = all.count
        var shown = all
        if all.count > 1 && (width - candidate.gutterWidth) / CGFloat(max(1, dayCount)) < 56 { shown = [all[all.count - 1]] }
        candidate.zoneCount = shown.count
        let columnWidth = (width - candidate.gutterWidth) / CGFloat(max(1, dayCount))
        candidate.weatherRailWidth = store.weather.enabled && columnWidth >= 80 ? 17 : 0
        let changed = candidate != metrics || shown.map(\.identifier) != zones.map(\.identifier)
        metrics = candidate
        zones = shown
        return changed
    }

    private func reloadAll() {
        guard let store else { return }
        gutter.metrics = metrics
        gutter.zones = zones
        gutter.calendar = calendar
        gutter.referenceDay = baseDay
        gutter.daylight = store.daylight
        gutter.minuteOfDay = { [weak store] in store?.minuteOfDay($0) ?? 0 }
        gutter.setNeedsDisplay()
        configureHeaderAndAllDay()
        for (day, view) in columns { configure(view, day: day) }
        setNeedsLayout()
        layoutColumns()
        updateZoneLabels()
    }

    private func configureHeaderAndAllDay() {
        guard let store else { return }
        let first = calendar.addingDays(-1, to: baseDay)
        headerStrip.firstDay = first
        headerStrip.dayCount = dayCount
        headerStrip.dayWidth = dayWidth
        headerStrip.calendar = calendar
        headerStrip.weather = store.weather
        headerStrip.showWeather = store.weather.showDailyStrip && !store.weather.hours.isEmpty
        headerStrip.setNeedsDisplay()
        allDayStrip.firstDay = first
        allDayStrip.dayCount = dayCount
        allDayStrip.dayWidth = dayWidth
        allDayStrip.calendar = calendar
        allDayStrip.expanded = store.allDayExpanded
        allDayStrip.selectedID = store.selectedEventID
        allDayStrip.events = store.entries(from: first, to: calendar.addingDays(dayCount + 2, to: first)).filter(\.allDay)
        allDayStrip.relayout()
        allDayStrip.setNeedsDisplay()
        let rows = allDayStrip.rowCount
        let hidden = rows > 2 && !store.allDayExpanded ? allDayStrip.events.count - allDayStrip.spans.count : 0
        allDayGutter.setTitle(rows == 0 ? nil : (hidden > 0 ? "+\(hidden) ▾" : (rows > 2 ? "all-day ▴" : "all-day")), for: .normal)
        headerHeight = (headerStrip.showWeather ? 60 : 44) * min(1.25, AppTextSize.points(1))
        allDayHeight = AllDayStripView.height(rows: rows, expanded: store.allDayExpanded)
    }

    private func configure(_ column: DayColumnView, day: Date) {
        guard let store else { return }
        column.day = day
        column.calendar = calendar
        column.metrics = metrics
        column.events = store.entries(from: day, to: calendar.startOfNextDay(day))
        column.availabilityIDs = Set(store.sources.filter(\.isMeetingAvailability).map(\.id))
        column.selectedID = store.selectedEventID
        column.hiddenID = drag.map { $0.kind == .move ? $0.entry.id : nil } ?? nil
        column.weatherEnabled = store.weather.enabled
        column.weatherHours = store.weather.enabled ? store.weather.hours(on: day, calendar: calendar) : []
        column.weatherLayers = (store.weather.showSky, store.weather.showRain, store.weather.showWind, store.weather.showTemperature)
        column.minuteOfDay = { [weak store] in store?.minuteOfDay($0) ?? 0 }
        column.onActivate = { [weak self] entry in self?.actions.open(entry) }
        column.relayout()
        column.setNeedsDisplay()
    }

    private func updateZoneLabels() {
        zoneLabels.subviews.forEach { $0.removeFromSuperview() }
        guard store != nil else { return }
        let zones = self.zones
        guard zones.count > 1 || zones.first?.identifier != TimeZone.current.identifier else {
            let label = UILabel()
            label.text = TimeZoneCatalog.genericAbbreviation(zones.first ?? .current)
            label.font = .systemFont(ofSize: 9, weight: .medium)
            label.textColor = .tertiaryLabel
            label.textAlignment = .right
            label.frame = CGRect(x: 0, y: headerHeight - 16, width: metrics.gutterWidth - 6, height: 12)
            zoneLabels.addSubview(label)
            return
        }
        for (index, zone) in zones.enumerated() {
            let primary = index == zones.count - 1
            let label = UILabel()
            label.text = TimeZoneCatalog.shortLabel(zone)
            label.font = .systemFont(ofSize: primary ? 9.5 : 8.5, weight: primary ? .semibold : .regular)
            label.textColor = primary ? .label : .secondaryLabel
            label.textAlignment = .right
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.7
            label.frame = CGRect(x: metrics.columnX(index), y: headerHeight - 16, width: metrics.columnWidth(index) - 4, height: 12)
            zoneLabels.addSubview(label)
        }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        if recomputeGeometry() { reloadAll() }
        let width = bounds.width
        let gutterWidth = metrics.gutterWidth
        zoneLabels.frame = CGRect(x: 0, y: 0, width: gutterWidth, height: headerHeight)
        headerClip.frame = CGRect(x: gutterWidth, y: 0, width: width - gutterWidth, height: headerHeight)
        allDayGutter.frame = CGRect(x: 0, y: headerHeight, width: gutterWidth, height: allDayHeight)
        allDayClip.frame = CGRect(x: gutterWidth, y: headerHeight, width: width - gutterWidth, height: allDayHeight)
        let top = headerHeight + allDayHeight
        let scale = window?.screen.scale ?? 3
        hairline.frame = CGRect(x: 0, y: top, width: width, height: 1 / scale)
        let oldHeight = scrollView.frame.height
        scrollView.frame = CGRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        content.frame = CGRect(x: 0, y: 0, width: width, height: metrics.contentHeight)
        scrollView.contentSize = content.frame.size
        gutter.frame = CGRect(x: 0, y: 0, width: gutterWidth, height: metrics.contentHeight)
        daysClip.frame = CGRect(x: gutterWidth, y: 0, width: width - gutterWidth, height: metrics.contentHeight)
        if headerStrip.dayWidth != dayWidth { configureHeaderAndAllDay() }
        applyPanOffset()
        layoutColumns()
        updateZoneLabels()
        if !didInitialScroll, bounds.height > 0, scrollView.frame.height > 0 {
            didInitialScroll = true
            scrollToTimeOfInterest(animated: false)
        } else if oldHeight != scrollView.frame.height {
            clampContentOffset()
        }
    }

    private func clampContentOffset() {
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        if scrollView.contentOffset.y > maxY { scrollView.contentOffset.y = maxY }
    }

    func scrollToTimeOfInterest(animated: Bool) {
        guard let store else { return }
        let now = Date()
        let visibleEnd = calendar.addingDays(dayCount, to: baseDay)
        var minute: Double
        if now >= baseDay && now < visibleEnd { minute = max(0, store.minuteOfDay(now) - 90) }
        else {
            let events = store.entries(from: baseDay, to: visibleEnd).filter { !$0.allDay }
            minute = max(0, min(events.map { store.minuteOfDay(max($0.start, baseDay)) }.min() ?? 480, 480) - 30)
        }
        #if DEBUG
        if let hour = DebugScenario.scrollHour { minute = hour * 60 }
        #endif
        let y = min(max(0, metrics.y(minute: minute) - 4), max(0, metrics.contentHeight - scrollView.bounds.height))
        scrollView.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
    }

    private func applyPanOffset() {
        let stripWidth = dayWidth * CGFloat(dayCount + 2)
        headerStrip.frame = CGRect(x: -dayWidth + panOffset, y: 0, width: stripWidth, height: headerHeight)
        allDayStrip.frame = CGRect(x: -dayWidth + panOffset, y: 0, width: stripWidth, height: max(allDayHeight, 1))
        for (day, view) in columns {
            let index = calendar.dateComponents([.day], from: baseDay, to: day).day ?? 0
            view.frame = CGRect(x: CGFloat(index) * dayWidth + panOffset, y: 0, width: dayWidth, height: metrics.contentHeight)
        }
        positionGhosts()
    }

    private func layoutColumns() {
        guard store != nil, dayWidth > 1 else { return }
        let first = Int(floor(-panOffset / dayWidth)) - 1
        let last = Int(ceil((daysClip.bounds.width - panOffset) / dayWidth))
        var needed: [Date: Int] = [:]
        for offset in first...max(first, last) { needed[calendar.addingDays(offset, to: baseDay)] = offset }
        for (day, view) in columns where needed[day] == nil {
            view.isHidden = true
            reusable.append(view)
            columns[day] = nil
        }
        for (day, offset) in needed {
            let view: DayColumnView
            if let existing = columns[day] { view = existing }
            else {
                view = reusable.popLast() ?? {
                    let created = DayColumnView()
                    daysClip.insertSubview(created, at: 0)
                    return created
                }()
                view.isHidden = false
                columns[day] = view
                view.frame = CGRect(x: CGFloat(offset) * dayWidth + panOffset, y: 0, width: dayWidth, height: metrics.contentHeight)
                configure(view, day: day)
                continue
            }
            let frame = CGRect(x: CGFloat(offset) * dayWidth + panOffset, y: 0, width: dayWidth, height: metrics.contentHeight)
            if view.frame.size != frame.size { view.frame = frame; view.metrics = metrics; view.relayout(); view.setNeedsDisplay() }
            else { view.frame = frame }
        }
    }

    private func refreshNow() {
        gutter.setNeedsDisplay()
        for view in columns.values { view.setNeedsDisplay() }
        if calendar.isDateInToday(baseDay) == false, headerStrip.firstDay < Date(), Date() < calendar.addingDays(dayCount + 2, to: headerStrip.firstDay) {
            headerStrip.setNeedsDisplay()
        }
    }

    // MARK: - Geometry

    /// Day and minute under a point in content (scroll view) coordinates.
    private func position(atContent point: CGPoint) -> (day: Date, minute: Double) {
        let x = point.x - daysClip.frame.minX
        let index = Int(floor((x - panOffset) / dayWidth))
        let day = calendar.addingDays(index, to: baseDay)
        return (day, min(1440, max(0, metrics.minute(y: point.y))))
    }
    private func date(atContent point: CGPoint) -> Date {
        let (day, minute) = position(atContent: point)
        // Via the store's clock so days with a daylight-saving change map correctly.
        guard let store else { return calendar.startOfDay(for: day).addingTimeInterval(minute * 60) }
        let whole = floor(minute)
        return store.dateAtMinute(Int(whole), on: day).addingTimeInterval((minute - whole) * 60)
    }
    private func snapped(_ date: Date, step: Int? = nil, rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> Date {
        guard let store else { return date }
        let step = Double(step ?? metrics.snapMinutes)
        let day = calendar.startOfDay(for: date)
        let minute = store.minuteOfDay(date)
        let value = (minute / step).rounded(rounding) * step
        return store.dateAtMinute(Int(value), on: day)
    }
    private func itemHit(atContent point: CGPoint) -> (DayLayoutItem, DayColumnView)? {
        for view in columns.values where !view.isHidden {
            let local = daysClip.convert(point, from: content).applying(CGAffineTransform(translationX: -view.frame.minX, y: 0))
            guard local.x >= 0, local.x < view.bounds.width else { continue }
            if let item = view.item(at: CGPoint(x: local.x, y: point.y)) { return (item, view) }
        }
        return nil
    }
    private func cardFrame(start: Date, end: Date) -> CGRect? {
        guard let store else { return nil }
        let dayIndex = calendar.dateComponents([.day], from: baseDay, to: calendar.startOfDay(for: start)).day ?? 0
        let top = metrics.y(minute: store.minuteOfDay(start))
        let endOfDay = calendar.startOfNextDay(start)
        let bottomMinute = end >= endOfDay ? 1440 : store.minuteOfDay(end)
        let height = max(14, metrics.y(minute: bottomMinute) - top - 1)
        let x = CGFloat(dayIndex) * dayWidth + panOffset + 2
        return CGRect(x: x, y: top + 0.5, width: max(8, dayWidth - 4 - metrics.weatherRailWidth), height: height)
    }

    // MARK: - Ghosts

    private func showGhost(for entry: CalendarEntry, start: Date, end: Date) {
        var preview = entry
        preview.start = start; preview.end = end
        ghost.calendar = calendar
        ghost.entry = preview
        ghost.isHidden = false
        positionGhosts()
        bubble.text = timeBubbleText(start: start, end: end)
        bubble.isHidden = false
        bubble.sizeToFit()
        positionGhosts()
    }
    private func hideGhost() {
        ghost.isHidden = true; bubble.isHidden = true; ghost.entry = nil
    }
    private func positionGhosts() {
        if let entry = ghost.entry, !ghost.isHidden, let frame = cardFrame(start: entry.start, end: entry.end) {
            if ghost.frame.size != frame.size { ghost.frame = frame; ghost.setNeedsDisplay() } else { ghost.frame = frame }
            let size = bubble.intrinsicContentSize
            let ghostInContent = content.convert(frame, from: daysClip)
            var x = ghostInContent.midX - size.width / 2
            x = min(max(metrics.gutterWidth + 2, x), bounds.width - size.width - 4)
            let y = max(scrollView.contentOffset.y + 4, ghostInContent.minY - size.height - 6)
            bubble.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        }
        if let creation = pendingCreation, !hint.isHidden, let frame = cardFrame(start: creation.start, end: creation.start.addingTimeInterval(Double(creation.minutes) * 60)) {
            hint.frame = frame
        }
    }
    private func timeBubbleText(start: Date, end: Date) -> String {
        let day = CalendarDateFormatting.string(start, timeZone: calendar.timeZone, format: "EEE d", localized: true)
        return day + " · " + EventTimeLabel.string(start: start, end: end, calendar: calendar)
    }

    private func showPlacement(_ placement: TimelinePlacement) {
        let entry = CalendarEntry(id: "placement-" + placement.id.uuidString, title: placement.title, start: placement.start, end: placement.start.addingTimeInterval(Double(placement.minutes) * 60), calendarID: "", color: placement.color)
        if drag?.kind != .place {
            drag = DragSession(kind: .place, entry: entry, start: entry.start, end: entry.end)
        }
        showGhost(for: entry, start: drag!.start, end: drag!.end)
        // Bring the placement into view the first time.
        if let frame = cardFrame(start: drag!.start, end: drag!.end) {
            let inContent = content.convert(frame, from: daysClip)
            if !scrollView.bounds.insetBy(dx: 0, dy: 40).intersects(inContent) {
                scrollView.scrollRectToVisible(inContent.insetBy(dx: 0, dy: -80), animated: true)
            }
        }
    }

    // MARK: - Gesture delegate

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === dayPan || pan === headerPan || pan === allDayPan {
            guard drag == nil || drag?.kind == .place, !animatingSettle else { return false }
            let velocity = pan.velocity(in: self)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }
        if gestureRecognizer === selectionPan {
            let point = touchDown
            if drag?.kind == .place, let frame = ghost.entry.flatMap({ cardFrame(start: $0.start, end: $0.end) }) {
                return content.convert(frame, from: daysClip).insetBy(dx: -10, dy: -14).contains(point)
            }
            guard let store, let selectedID = store.selectedEventID, let (item, _) = itemHit(atContent: point), item.entry.id == selectedID, item.entry.writable else {
                return selectedHandle(at: point) != nil
            }
            return true
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === selectionPan || gestureRecognizer === longPress { touchDown = touch.location(in: scrollView) }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pinch || other === pinch { return other === scrollView.panGestureRecognizer || gestureRecognizer === scrollView.panGestureRecognizer }
        return false
    }

    private func selectedHandle(at point: CGPoint) -> (DayLayoutItem, Bool)? {
        guard let store, let selectedID = store.selectedEventID else { return nil }
        for view in columns.values where !view.isHidden {
            guard let item = view.layoutItems.first(where: { $0.entry.id == selectedID }), item.entry.writable else { continue }
            let rect = content.convert(item.rect, from: view)
            let topHandle = CGRect(x: rect.maxX - 30, y: rect.minY - 16, width: 32, height: 28)
            let bottomHandle = CGRect(x: rect.minX - 2, y: rect.maxY - 12, width: 32, height: 28)
            let dayStart = calendar.startOfDay(for: view.day)
            if item.entry.start >= dayStart, topHandle.contains(point) { return (item, true) }
            if item.entry.end <= calendar.startOfNextDay(view.day), bottomHandle.contains(point) { return (item, false) }
        }
        return nil
    }

    // MARK: - Taps

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard let store else { return }
        let point = recognizer.location(in: scrollView)
        if drag?.kind == .place { return }
        if !hint.isHidden, hint.frame.insetBy(dx: -6, dy: -6).contains(daysClip.convert(point, from: content)), let creation = pendingCreation {
            hint.isHidden = true; pendingCreation = nil
            actions.create(creation.start, creation.minutes, false)
            return
        }
        if let (item, _) = itemHit(atContent: point) {
            hint.isHidden = true; pendingCreation = nil
            Haptics.tap()
            actions.open(item.entry)
            return
        }
        if store.selectedEventID != nil {
            actions.select(nil)
            hint.isHidden = true; pendingCreation = nil
            return
        }
        guard point.x > metrics.gutterWidth else { return }
        // Show a placeholder at the tapped half hour; tap it again to create an event.
        let start = snapped(date(atContent: point), step: 30, rounding: .down)
        pendingCreation = (start, 60)
        let source = store.creationCalendar
        hint.entry = CalendarEntry(id: "hint", title: "New event", start: start, end: start.addingTimeInterval(3600), calendarID: source?.id ?? "", color: source?.color ?? SunshinePalette.sun)
        hint.isHidden = false
        positionGhosts()
        hint.alpha = 0
        UIView.animate(withDuration: 0.15) { self.hint.alpha = 1 }
        Haptics.tick()
    }

    @objc private func handleHeaderTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: headerStrip)
        let day = headerStrip.day(atX: point.x)
        // The forecast row under the date opens that day's hourly weather.
        if headerStrip.showWeather && point.y > headerStrip.bounds.height * 0.66 { actions.openForecast(day) }
        else { actions.openDay(day) }
    }

    @objc private func handleAllDayTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: allDayStrip)
        if let entry = allDayStrip.entry(at: point) { actions.open(entry); return }
        let day = headerStrip.day(atX: point.x)
        actions.create(day, 0, true)
    }

    @objc private func handleZoneTap() { actions.openTimeZones() }

    // MARK: - Long press: lift to move, or press empty time to create

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard let store else { return }
        let point = recognizer.location(in: scrollView)
        lastDragPoint = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            hint.isHidden = true; pendingCreation = nil
            if drag?.kind == .place { return }
            if let (item, _) = itemHit(atContent: touchDown) {
                guard item.entry.writable else {
                    Haptics.warning()
                    store.toast = StatusToast(message: "“\(store.source(id: item.entry.calendarID)?.title ?? "This calendar")” is read-only")
                    return
                }
                actions.select(item.entry.id)
                beginDrag(DragSession(kind: .move, entry: item.entry, grabOffset: date(atContent: touchDown).timeIntervalSince(item.entry.start), start: item.entry.start, end: item.entry.end))
            } else if touchDown.x > metrics.gutterWidth {
                let anchor = snapped(date(atContent: touchDown), rounding: .down)
                let source = store.creationCalendar
                let entry = CalendarEntry(id: "creating", title: "New event", start: anchor, end: anchor.addingTimeInterval(3600), calendarID: source?.id ?? "", color: source?.color ?? SunshinePalette.sun)
                beginDrag(DragSession(kind: .create, entry: entry, anchor: anchor, start: anchor, end: anchor.addingTimeInterval(3600)))
            }
        case .changed:
            updateDrag(atContent: point)
        case .ended:
            endDrag(commit: true)
        case .cancelled, .failed:
            endDrag(commit: false)
        default: break
        }
    }

    @objc private func handleSelectionPan(_ recognizer: UIPanGestureRecognizer) {
        guard let store else { return }
        let point = recognizer.location(in: scrollView)
        lastDragPoint = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            hint.isHidden = true; pendingCreation = nil
            if let current = drag, current.kind == .place {
                drag?.grabOffset = date(atContent: touchDown).timeIntervalSince(current.start)
                startAutoScroll(); Haptics.tick()
                return
            }
            if let (item, top) = selectedHandle(at: touchDown) {
                beginDrag(DragSession(kind: top ? .resizeStart : .resizeEnd, entry: item.entry, start: item.entry.start, end: item.entry.end))
            } else if let (item, _) = itemHit(atContent: touchDown), item.entry.id == store.selectedEventID {
                beginDrag(DragSession(kind: .move, entry: item.entry, grabOffset: date(atContent: touchDown).timeIntervalSince(item.entry.start), start: item.entry.start, end: item.entry.end))
            }
        case .changed: updateDrag(atContent: point)
        case .ended: endDrag(commit: true)
        case .cancelled, .failed: endDrag(commit: false)
        default: break
        }
    }

    private func beginDrag(_ session: DragSession) {
        drag = session
        scrollView.isScrollEnabled = false
        scrollView.isScrollEnabled = true // cancel in-flight deceleration only
        scrollView.panGestureRecognizer.isEnabled = false
        Haptics.lift()
        if session.kind == .move || session.kind == .resizeStart || session.kind == .resizeEnd {
            for (day, view) in columns { if view.events.contains(where: { $0.id == session.entry.id }) { configure(view, day: day) } }
        }
        showGhost(for: session.entry, start: session.start, end: session.end)
        startAutoScroll()
    }

    private func updateDrag(atContent point: CGPoint) {
        guard var session = drag else { return }
        let raw = date(atContent: point)
        let step = TimeInterval(metrics.snapMinutes * 60)
        switch session.kind {
        case .move, .place:
            let length = session.end.timeIntervalSince(session.start)
            let start = snapped(raw.addingTimeInterval(-session.grabOffset))
            session.start = start; session.end = start.addingTimeInterval(length)
        case .resizeStart:
            session.start = min(snapped(raw), session.end.addingTimeInterval(-step))
        case .resizeEnd:
            session.end = max(snapped(raw), session.start.addingTimeInterval(step))
        case .create:
            let current = snapped(raw)
            if current >= session.anchor {
                session.start = session.anchor
                session.end = max(current, session.anchor.addingTimeInterval(step))
            } else {
                session.start = current
                session.end = session.anchor.addingTimeInterval(step)
            }
        }
        if session.start != drag?.start || session.end != drag?.end { Haptics.tick() }
        drag = session
        showGhost(for: session.entry, start: session.start, end: session.end)
        if session.kind == .place { actions.placementChanged(session.start) }
    }

    private func endDrag(commit: Bool) {
        stopAutoScroll()
        scrollView.panGestureRecognizer.isEnabled = true
        guard let session = drag else { return }
        if session.kind == .place {
            // Placement stays active until the user taps Place or Cancel.
            if commit { actions.placementChanged(session.start) }
            if placement == nil { drag = nil; hideGhost() }
            return
        }
        drag = nil
        hideGhost()
        for (day, view) in columns where view.hiddenID != nil { configure(view, day: day) }
        guard commit else { return }
        switch session.kind {
        case .move:
            if session.start != session.entry.start {
                actions.move(session.entry, session.start, session.end, nil, "Move Event")
            }
        case .resizeStart, .resizeEnd:
            if session.start != session.entry.start || session.end != session.entry.end {
                actions.move(session.entry, session.start, session.end, nil, "Resize Event")
            }
        case .create:
            let minutes = max(metrics.snapMinutes, Int(session.end.timeIntervalSince(session.start) / 60))
            actions.create(session.start, minutes, false)
        case .place: break
        }
    }

    // MARK: - Auto-scroll while dragging

    private func startAutoScroll() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(autoScrollTick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        edgeDwellStart = nil
    }
    private func stopAutoScroll() { displayLink?.invalidate(); displayLink = nil; edgeDwellStart = nil }

    @objc private func autoScrollTick(_ link: CADisplayLink) {
        guard drag != nil else { stopAutoScroll(); return }
        let point = lastDragPoint
        let local = convert(point, to: scrollView)
        let visibleTop = scrollView.frame.minY, visibleBottom = scrollView.frame.maxY
        var delta: CGFloat = 0
        let zone: CGFloat = 56
        if point.y < visibleTop + zone { delta = -(visibleTop + zone - point.y) / zone * 14 }
        else if point.y > visibleBottom - zone { delta = (point.y - (visibleBottom - zone)) / zone * 14 }
        if delta != 0 {
            let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            let newY = min(maxY, max(0, scrollView.contentOffset.y + delta))
            if newY != scrollView.contentOffset.y {
                scrollView.contentOffset.y = newY
                updateDrag(atContent: convert(point, to: scrollView))
            }
        }
        // Holding near the left or right edge turns the page by one day.
        let x = point.x
        let nearEdge = x < metrics.gutterWidth + 16 || x > bounds.width - 16
        if nearEdge && !animatingSettle {
            if edgeDwellStart == nil { edgeDwellStart = link.timestamp }
            else if link.timestamp - edgeDwellStart! > 0.5 {
                edgeDwellStart = link.timestamp + 0.2
                settle(byDays: x > bounds.width / 2 ? 1 : -1, velocity: 0)
                _ = local
            }
        } else { edgeDwellStart = nil }
    }

    // MARK: - Horizontal day panning

    @objc private func handleDayPan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: self).x
        switch recognizer.state {
        case .began:
            hint.isHidden = true; pendingCreation = nil
            panBaseOffset = panOffset
        case .changed:
            panOffset = panBaseOffset + translation
            rebaseIfNeeded()
            applyPanOffset()
            layoutColumns()
        case .ended, .cancelled, .failed:
            let velocity = recognizer.velocity(in: self).x
            let projected = panOffset + velocity * 0.18
            var days = Int((-projected / dayWidth).rounded())
            let limit = max(1, dayCount)
            days = max(-limit * 2, min(limit * 2, days))
            if dayCount == 1 { days = max(-1, min(1, days)) }
            settle(byDays: days, velocity: velocity)
        default: break
        }
    }

    private func rebaseIfNeeded() {
        var shifted = false
        while panOffset <= -dayWidth { baseDay = calendar.addingDays(1, to: baseDay); panOffset += dayWidth; panBaseOffset += dayWidth; shifted = true }
        while panOffset >= dayWidth { baseDay = calendar.addingDays(-1, to: baseDay); panOffset -= dayWidth; panBaseOffset -= dayWidth; shifted = true }
        if shifted { configureHeaderAndAllDay(); applyPanOffset() }
    }

    /// Animates the grid so `days` from the current base lands at the left edge.
    private func settle(byDays days: Int, velocity: CGFloat) {
        let storeDayAtStart = render?.baseDay
        let target = -CGFloat(days) * dayWidth
        let distance = target - panOffset
        animatingSettle = true
        // Make sure the destination columns exist before animating.
        let saved = panOffset
        panOffset = min(saved, target); layoutColumns()
        panOffset = max(saved, target); layoutColumns()
        panOffset = saved
        let springVelocity = distance == 0 ? 0 : velocity / distance
        UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: max(0, min(8, springVelocity)), options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.panOffset = target
            self.applyPanOffset()
        } completion: { _ in
            self.panOffset = 0
            self.animatingSettle = false
            // If the store moved on its own during the animation (e.g. "Today" was tapped),
            // follow it instead of overwriting it with the swiped-to day. A change that is
            // just our own previous report arriving late doesn't count.
            let latest = self.render?.baseDay
            let movedElsewhere = latest != nil && latest != storeDayAtStart && latest != self.reportedDay
            self.baseDay = movedElsewhere ? latest! : self.calendar.addingDays(days, to: self.baseDay)
            self.configureHeaderAndAllDay()
            self.applyPanOffset()
            self.layoutColumns()
            self.gutter.referenceDay = self.baseDay
            self.gutter.setNeedsDisplay()
            if movedElsewhere {
                self.reloadAll()
            } else {
                if days != 0 { Haptics.tick() }
                self.reportedDay = self.baseDay
                self.actions.settle(self.baseDay)
            }
            if self.drag != nil {
                self.updateDrag(atContent: self.convert(self.lastDragPoint, to: self.scrollView))
            }
        }
    }

    private func animateExternalJump(to day: Date) {
        let delta = calendar.dateComponents([.day], from: baseDay, to: day).day ?? 0
        guard abs(delta) <= dayCount * 4, delta != 0 else {
            baseDay = day; panOffset = 0
            UIView.transition(with: self, duration: 0.2, options: .transitionCrossDissolve) {}
            return
        }
        // Slide toward the destination without notifying the store again.
        animatingSettle = true
        let target = -CGFloat(delta) * dayWidth
        let saved = panOffset
        panOffset = min(saved, target); layoutColumns()
        panOffset = max(saved, target); layoutColumns()
        panOffset = saved
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut]) {
            self.panOffset = target
            self.applyPanOffset()
        } completion: { _ in
            self.baseDay = day
            self.panOffset = 0
            self.animatingSettle = false
            // The store may have moved again mid-animation (e.g. repeated "next" taps).
            if let latest = self.render?.baseDay, latest != day, self.drag == nil || self.drag?.kind == .place {
                self.animateExternalJump(to: latest)
            }
            self.reloadAll()
        }
    }

    // MARK: - Pinch to zoom hours

    private var pinchStartHeight: CGFloat = 58
    private var pinchAnchorMinute: Double = 0
    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchStartHeight = metrics.hourHeight
            pinchAnchorMinute = metrics.minute(y: recognizer.location(in: scrollView).y)
        case .changed:
            let height = min(TimelineMetrics.maximumHourHeight, max(TimelineMetrics.minimumHourHeight, pinchStartHeight * recognizer.scale))
            guard abs(height - metrics.hourHeight) > 0.5 else { return }
            let anchorInView = recognizer.location(in: scrollView).y - scrollView.contentOffset.y
            metrics.hourHeight = height
            for view in columns.values { view.metrics = metrics; view.relayout(); view.setNeedsDisplay() }
            gutter.metrics = metrics; gutter.setNeedsDisplay()
            setNeedsLayout(); layoutIfNeeded()
            let maxY = max(0, metrics.contentHeight - scrollView.bounds.height)
            scrollView.contentOffset.y = min(maxY, max(0, metrics.y(minute: pinchAnchorMinute) - anchorInView))
        case .ended, .cancelled:
            UserDefaults.standard.set(Double(metrics.hourHeight), forKey: "timelineHourHeight")
            actions.zoomChanged(metrics.hourHeight)
        default: break
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !bubble.isHidden { positionGhosts() }
    }

}

/// VoiceOver element for an event card; activating it opens the event.
final class EventAccessibilityElement: UIAccessibilityElement {
    var onActivate: (() -> Void)?
    override func accessibilityActivate() -> Bool { onActivate?(); return onActivate != nil }
}
