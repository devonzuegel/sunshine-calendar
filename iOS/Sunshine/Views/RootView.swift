import EventKit
import SwiftUI

enum RootSheet: Identifiable {
    case calendars, bank, focus, settings, quickAdd, timeZones, weather
    #if DEBUG
    case widgetGallery
    #endif
    var id: Self { self }
}

struct RootView: View {
    @ObservedObject var store: CalendarStore
    @ObservedObject var bank: EventBankStore
    @ObservedObject private var weather: WeatherOverlay
    @ObservedObject private var daylight: DaylightLocation
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var editorDraft: EventDraft?
    @State private var sheet: RootSheet?
    @State private var placement: TimelinePlacement?
    @State private var scrollToken = 0
    @State private var showingDatePicker = false
    @State private var deleteCandidate: CalendarEntry?
    @State private var forecast: ForecastRequest?

    init(store: CalendarStore) {
        self.store = store
        self.bank = store.bank
        self.weather = store.weather
        self.daylight = store.daylight
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBar(store: store, onToday: {
                store.today()
                scrollToken += 1
            }, onAdd: { openNewEvent() }, onSearch: { sheet = .quickAdd }, onTitle: { showingDatePicker = true })
            ZStack {
                if store.viewMode.isTimeline {
                    TimelineRepresentable(store: store, weather: weather, daylight: daylight, placement: placement, scrollToken: scrollToken, actions: timelineActions)
                        .ignoresSafeArea(edges: .bottom)
                } else if store.viewMode == .month {
                    MonthView(store: store, onOpen: { editorDraft = store.draft(for: $0) }, onCreate: { day in
                        if let draft = store.newDraft(at: store.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)) { editorDraft = draft }
                    })
                } else {
                    YearView(store: store)
                }
                if !store.live && store.viewMode.isTimeline && placement == nil && store.selectedEventID == nil {
                    ConnectBanner(store: store).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 10)
                }
            }
            .frame(maxHeight: .infinity)
            if let placement {
                PlacementBar(placement: placement, calendar: store.calendar, onPlace: { place(placement) }, onCancel: { self.placement = nil })
            } else if let selected = store.selectedEventID.flatMap({ id in store.entry(id: id) }), store.viewMode.isTimeline {
                SelectionBar(store: store, entry: selected, onEdit: { editorDraft = store.draft(for: selected) }, onDelete: { requestDelete(selected) })
            } else {
                BottomBar(store: store, weather: weather, sheet: $sheet, onForecast: {
                    forecast = ForecastRequest(day: store.viewMode.isTimeline ? store.firstVisibleDay : store.calendar.startOfDay(for: Date()))
                })
            }
        }
        .background(Color(uiColor: SunshinePalette.chrome).ignoresSafeArea())
        .overlay(alignment: .bottom) { ToastView(store: store).padding(.bottom, 74) }
        .onReceive(NotificationCenter.default.publisher(for: .sunshineCommand)) { note in
            guard editorDraft == nil, sheet == nil, let command = note.object as? String else { return }
            switch command {
            case "new": openNewEvent()
            case "search": sheet = .quickAdd
            case "today": store.today(); scrollToken += 1
            default: break
            }
        }
        .sheet(item: $editorDraft) { draft in
            EventEditorView(store: store, initial: draft) { editorDraft = nil }
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .calendars: CalendarsSheet(store: store)
            case .bank: BankSheet(store: store, bank: bank, onPlace: beginPlacement)
            case .focus: FocusSheet(store: store)
            case .settings: SettingsView(store: store)
            case .timeZones:
                NavigationStack {
                    TimeZoneSettings(store: store)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { self.sheet = nil }.fontWeight(.semibold) } }
                }
            case .weather:
                NavigationStack {
                    WeatherSettings(store: store, weather: weather)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { self.sheet = nil }.fontWeight(.semibold) } }
                }
            #if DEBUG
            case .widgetGallery: WidgetGallery()
            #endif
            case .quickAdd:
                QuickAddSheet(store: store, onCreate: { draft in
                    self.sheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { editorDraft = draft }
                }, onOpen: { entry in
                    self.sheet = nil
                    store.jump(to: entry.start)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { editorDraft = store.draft(for: entry) }
                })
            }
        }
        .sheet(item: $forecast) { request in
            WeatherForecastView(store: store, weather: weather, day: request.day)
        }
        .sheet(isPresented: $showingDatePicker) {
            JumpToDateSheet(store: store) { date in
                showingDatePicker = false
                store.jump(to: date)
                scrollToken += 1
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Sunshine", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
        .alert(store.pendingConfirmation?.title ?? "", isPresented: Binding(get: { store.pendingConfirmation != nil }, set: { if !$0 { store.pendingConfirmation = nil } }), presenting: store.pendingConfirmation) { pending in
            Button(pending.confirmTitle, role: pending.destructive ? .destructive : nil) { store.pendingConfirmation = nil; pending.action() }
            Button("Cancel", role: .cancel) { store.pendingConfirmation = nil }
        } message: { pending in Text(pending.message) }
        .confirmationDialog(deleteCandidate.map { "Delete “\($0.title)”?" } ?? "", isPresented: Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } }), titleVisibility: .visible, presenting: deleteCandidate) { item in
            if item.recurring {
                Button("Delete This Event Only", role: .destructive) { store.delete(item, span: .thisEvent) }
                Button("Delete All Future Events", role: .destructive) { store.delete(item, span: .futureEvents) }
            } else {
                Button("Delete Event", role: .destructive) { store.delete(item) }
            }
        } message: { item in
            Text(item.hasGuests && store.live ? "Guests may be notified. You can undo, but sent cancellations can’t be retracted." : "You can undo this right after.")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                store.reload(rebuild: true)
                bank.refresh()
                refreshLocationIfAllowed()
                weather.load()
            }
        }
        .onReceive(daylight.$coordinate) { weather.updateDeviceLocation($0) }
        .onReceive(NotificationCenter.default.publisher(for: .openFocusSheet)) { _ in sheet = .focus }
        .onOpenURL { url in handleDeepLink(url) }
        .onChange(of: store.primaryTimeZoneID) { _, id in weather.fallbackPlace = WeatherPlace.timezone(id) }
        .onAppear {
            weather.fallbackPlace = WeatherPlace.timezone(store.primaryTimeZoneID)
            refreshLocationIfAllowed()
            weather.load()
            #if DEBUG
            runDebugScenario()
            #endif
        }
        .onChange(of: weather.needsData) { _, _ in weather.load() }
        .tint(Color.sunshine)
    }

    private var timelineActions: TimelineActions {
        TimelineActions(
            open: { entry in editorDraft = store.draft(for: entry) },
            create: { start, minutes, allDay in
                if let draft = store.newDraft(at: start, minutes: max(15, minutes), allDay: allDay) { editorDraft = draft }
            },
            move: { entry, start, end, allDay, action in store.move(entry, to: start, end: end, allDay: allDay, actionName: action) },
            select: { id in store.select(id) },
            settle: { day in
                let delta = store.calendar.dateComponents([.day], from: store.firstVisibleDay, to: day).day ?? 0
                store.scrollDays(delta)
            },
            openDay: { day in
                if store.viewMode == .day { return }
                store.setView(.day); store.jump(to: day)
            },
            openForecast: { day in forecast = ForecastRequest(day: day) },
            toggleAllDay: { withAnimation(.easeInOut(duration: 0.2)) { store.allDayExpanded.toggle() } },
            openTimeZones: { sheet = .timeZones },
            placementChanged: { start in placement?.start = start }
        )
    }

    private func openNewEvent() {
        if let draft = store.newDraft() { editorDraft = draft }
    }


    /// Links from widgets and the Live Activity: sunshine://today, sunshine://focus,
    /// sunshine://new and sunshine://event?id=<calendarItemIdentifier|startEpoch>.
    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "sunshine" else { return }
        editorDraft = nil; placement = nil
        switch url.host {
        case "event":
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value
            guard let id, let epoch = id.split(separator: "|").last.flatMap({ Double($0) }) else { return }
            let start = Date(timeIntervalSince1970: epoch)
            sheet = nil
            if !store.viewMode.isTimeline { store.setView(.threeDays) }
            store.jump(to: start)
            _ = store.entries(from: store.calendar.startOfDay(for: start), to: store.calendar.startOfNextDay(start))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if let entry = store.entry(id: id) { editorDraft = store.draft(for: entry) }
            }
        case "focus": sheet = .focus
        case "new": sheet = nil; openNewEvent()
        default:
            sheet = nil
            store.today(); scrollToken += 1
        }
    }

    /// Ask for location only after calendars are connected (one prompt at a time);
    /// until then, ribbons and weather use the primary time zone's reference city.
    private func refreshLocationIfAllowed() {
        guard daylight.enabled || weather.needsData else { return }
        if !daylight.authorizationUndetermined || store.live { daylight.refresh() }
    }

    #if DEBUG
    private func runDebugScenario() {
        #if targetEnvironment(simulator)
        DebugScenario.seedSimulatorCalendar(store)
        #endif
        guard let name = DebugScenario.name else { return }
        let firstEvent = { store.entries(from: store.firstVisibleDay, to: store.calendar.addingDays(store.visibleDayCount, to: store.firstVisibleDay)).filter { !$0.allDay }.sorted { $0.start < $1.start }.first }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            for part in name.split(separator: ",").map(String.init) {
                switch part {
                case "editor": if let event = firstEvent() { editorDraft = store.draft(for: event) }
                case "new": openNewEvent()
                case "bank": DebugScenario.seedBankIfNeeded(store); sheet = .bank
                case "seedbank": DebugScenario.seedBankIfNeeded(store)
                case "placement":
                    DebugScenario.seedBankIfNeeded(store)
                    if let task = store.bank.tasks.first { beginPlacement(task) }
                case "calendars": sheet = .calendars
                case "settings": sheet = .settings
                case "focus": sheet = .focus
                case "quickadd": sheet = .quickAdd
                case "timezones": sheet = .timeZones
                case "weathersheet": sheet = .weather
                case "widgets": sheet = .widgetGallery
                case "forecast": forecast = ForecastRequest(day: store.calendar.startOfDay(for: Date()))
                case "focusrun": FocusSession.shared.startTimer()
                case "jump": showingDatePicker = true
                case "select": store.select(firstEvent()?.id)
                case "weather": weather.enabled = true
                case "zones": store.setComparisonZone("America/Los_Angeles", at: 0); store.setComparisonZone("Europe/London", at: 1)
                case "connect": store.connect()
                default:
                    if let mode = CalendarViewMode(rawValue: part) { store.setView(mode) }
                }
            }
        }
    }
    #endif

    private func requestDelete(_ item: CalendarEntry) {
        if item.recurring || (store.live && item.hasGuests) { deleteCandidate = item }
        else { store.delete(item) }
    }

    private func beginPlacement(_ task: BankTask) {
        guard store.live else { store.message = "Connect your calendars before scheduling tasks."; return }
        guard let source = store.calendar(for: task) else {
            store.message = "Choose an editable calendar for “\(task.title)” before scheduling it."
            return
        }
        sheet = nil
        if !store.viewMode.isTimeline { store.setView(.threeDays) }
        let cal = store.calendar
        let now = Date()
        let visibleEnd = cal.addingDays(store.visibleDayCount, to: store.firstVisibleDay)
        var start: Date
        if now >= store.firstVisibleDay && now < visibleEnd {
            start = cal.roundedUp(now, minutes: 15)
        } else {
            start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: store.firstVisibleDay)!
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            placement = TimelinePlacement(id: task.id, title: task.title, minutes: task.minutes, color: source.color, start: start)
        }
    }

    private func place(_ placement: TimelinePlacement) {
        if store.scheduleBankTask(placement.id, at: placement.start) {
            Haptics.success()
            self.placement = nil
        }
    }
}

// MARK: - Top bar

struct TopBar: View {
    @ObservedObject var store: CalendarStore
    var onToday: () -> Void
    var onAdd: () -> Void
    var onSearch: () -> Void
    var onTitle: () -> Void
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    var body: some View {
        let titleSize: CGFloat = verticalSizeClass == .compact ? 19 : 24
        HStack(alignment: .center, spacing: 8) {
            Button(action: onTitle) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if store.viewMode != .year {
                        Text(store.dateLabel(store.titleDate, template: "MMMM")).font(.system(size: titleSize, weight: .bold))
                    }
                    Text(store.dateLabel(store.titleDate, template: "yyyy"))
                        .font(.system(size: titleSize, weight: store.viewMode == .year ? .bold : .light))
                        .foregroundStyle(store.viewMode == .year ? .primary : .secondary)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Jump to a date")
            Spacer(minLength: 4)
            Button(action: onSearch) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).frame(width: 34, height: 34)
                    .foregroundStyle(.primary.opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search and quick add")
            ViewModeMenu(store: store).tint(.primary)
            Button("Today", action: onToday)
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 11).frame(height: 32)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .foregroundStyle(.primary)
            Button(action: onAdd) {
                Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Color.sunshine, in: Circle())
            }.accessibilityLabel("New event")
        }
        .padding(.horizontal, 14).padding(.top, verticalSizeClass == .compact ? 0 : 4).padding(.bottom, verticalSizeClass == .compact ? 2 : 6)
        .background(Color(uiColor: SunshinePalette.chrome))
    }
}

struct ViewModeMenu: View {
    @ObservedObject var store: CalendarStore
    var body: some View {
        Menu {
            Picker("View", selection: Binding(get: { store.viewMode }, set: { mode in withAnimation(.easeInOut(duration: 0.2)) { store.setView(mode) } })) {
                ForEach([CalendarViewMode.day, .threeDays, .week, .month, .year]) { mode in
                    Label(mode.label, systemImage: mode.symbol).tag(mode)
                }
            }
            Menu("More Day Counts") {
                Picker("Days", selection: Binding(get: { store.viewMode }, set: { store.setView($0) })) {
                    ForEach([CalendarViewMode.twoDays, .fourDays, .fiveDays, .sixDays]) { mode in Text(mode.label).tag(mode) }
                }
            }
        } label: {
            Image(systemName: store.viewMode.symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(.primary.opacity(0.75))
                .frame(width: 34, height: 34)
        }
        .accessibilityLabel("Calendar view: \(store.viewMode.label)")
    }
}

// MARK: - Bottom bars

struct BottomBar: View {
    @ObservedObject var store: CalendarStore
    @ObservedObject var weather: WeatherOverlay
    @Binding var sheet: RootSheet?
    var onForecast: () -> Void = {}
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var compact: Bool { verticalSizeClass == .compact }
    var body: some View {
        HStack(spacing: 0) {
            item("Calendars", "calendar", badge: store.calendarsHidden ? "eye.slash" : nil) { sheet = .calendars }
            item("Bank", "tray.full", count: store.bank.tasks.count) { sheet = .bank }
            FocusBarButton(store: store) { sheet = .focus }
            Menu {
                Button { onForecast() } label: { Label("Hourly Forecast…", systemImage: "chart.xyaxis.line") }
                Toggle("Weather on the grid", isOn: $weather.enabled)
                Toggle("Daily forecast in headings", isOn: $weather.showDailyStrip)
                Button("Weather Settings…") { sheet = .weather }
                Text(weather.status)
            } label: {
                barLabel("Weather", weather.enabled ? "cloud.sun.fill" : "cloud.sun", active: weather.enabled)
            }
            .tint(.primary)
            item("More", "gearshape") { sheet = .settings }
        }
        .padding(.top, compact ? 3 : 6).padding(.bottom, compact ? 0 : 2)
        .background(Color(uiColor: SunshinePalette.chrome).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider() }
    }
    private func item(_ title: String, _ symbol: String, count: Int = 0, badge: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            barLabel(title, symbol, count: count, badge: badge)
        }.buttonStyle(.plain)
    }
    private func barLabel(_ title: String, _ symbol: String, count: Int = 0, badge: String? = nil, active: Bool = false) -> some View {
        VStack(spacing: 3) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: symbol).font(.system(size: 19)).frame(height: 24)
                    .foregroundStyle(active ? Color.sunshine : .primary.opacity(0.75))
                if count > 0 {
                    Text("\(count)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                        .background(Color.sunshine, in: Capsule()).offset(x: 10, y: -4)
                } else if let badge {
                    Image(systemName: badge).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).offset(x: 9, y: -3)
                }
            }
            if !compact { Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary) }
        }
        .accessibilityLabel(title)
        .frame(maxWidth: .infinity).contentShape(Rectangle())
    }
}

struct SelectionBar: View {
    @ObservedObject var store: CalendarStore
    let entry: CalendarEntry
    var onEdit: () -> Void
    var onDelete: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(entry.allDay ? "All day" : EventTimeLabel.string(start: entry.start, end: entry.end, calendar: store.calendar))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            action("Edit", "pencil", action: onEdit)
            if entry.writable {
                action("Copy", "plus.square.on.square") { store.duplicate(entry) }
                if !entry.allDay && store.live { action("To Bank", "tray.and.arrow.down") { store.moveToBank(entry) } }
                action("Delete", "trash", tint: .red, action: onDelete)
            }
            Button { store.select(nil) } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 40, height: 44)
            }.accessibilityLabel("Deselect")
        }
        .padding(.top, 6).padding(.bottom, 2)
        .background(Color(uiColor: SunshinePalette.chrome).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Color(uiColor: entry.color)).frame(height: 2) }
    }
    private func action(_ title: String, _ symbol: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 17)).frame(height: 22)
                Text(title).font(.system(size: 9.5, weight: .medium))
            }.foregroundStyle(tint.opacity(0.85)).frame(width: 52, height: 44)
        }.buttonStyle(.plain)
    }
}

struct PlacementBar: View {
    let placement: TimelinePlacement
    let calendar: Calendar
    var onPlace: () -> Void
    var onCancel: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color(uiColor: placement.color)).frame(width: 4, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(placement.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(CalendarDateFormatting.string(placement.start, timeZone: calendar.timeZone, format: "EEE MMM d", localized: true) + " · " + EventTimeLabel.string(start: placement.start, end: placement.start.addingTimeInterval(Double(placement.minutes) * 60), calendar: calendar))
                        .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
            }
            Text("Drag the card to a time, swipe to change days, then tap Place.").font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button("Cancel", role: .cancel, action: onCancel).buttonStyle(.bordered)
                Spacer()
                Button(action: onPlace) { Label("Place on Calendar", systemImage: "calendar.badge.plus").font(.system(size: 15, weight: .semibold)) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(Color(uiColor: SunshinePalette.chrome).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider() }
    }
}

struct ConnectBanner: View {
    @ObservedObject var store: CalendarStore
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.max.fill").foregroundStyle(Color.sunshine).font(.system(size: 20))
            VStack(alignment: .leading, spacing: 2) {
                Text("You’re viewing sample events").font(.system(size: 13, weight: .semibold))
                Text(store.authorizationDenied ? "Allow calendar access in Settings to see your events." : "Connect to see your iPhone’s calendars.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if store.authorizationDenied {
                Button("Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            } else {
                Button(store.connecting ? "Connecting…" : "Connect") { store.connect() }
                    .buttonStyle(.borderedProminent).controlSize(.small).disabled(store.connecting)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.08)))
        .padding(.horizontal, 12)
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }
}

struct ToastView: View {
    @ObservedObject var store: CalendarStore
    @State private var hideTask: Task<Void, Never>?
    var body: some View {
        Group {
            if let toast = store.toast {
                HStack(spacing: 12) {
                    Text(toast.message).font(.system(size: 13, weight: .medium)).lineLimit(2)
                    if toast.undoable && store.canUndo {
                        Button("Undo") { store.toast = nil; store.undo() }
                            .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.sunshine)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.thickMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
                .onAppear {
                    hideTask?.cancel()
                    hideTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(toast.undoable ? 5 : 2.5))
                        guard !Task.isCancelled, store.toast?.id == toast.id else { return }
                        withAnimation { store.toast = nil }
                    }
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.toast)
    }
}

struct JumpToDateSheet: View {
    @ObservedObject var store: CalendarStore
    var onJump: (Date) -> Void
    @State private var date: Date
    init(store: CalendarStore, onJump: @escaping (Date) -> Void) {
        self.store = store; self.onJump = onJump
        _date = State(initialValue: store.titleDate)
    }
    var body: some View {
        NavigationStack {
            VStack {
                DatePicker("Date", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .environment(\.timeZone, store.primaryTimeZone)
                    .padding(.horizontal)
                Spacer()
            }
            .navigationTitle("Go to Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Today") { onJump(Date()) } }
                ToolbarItem(placement: .confirmationAction) { Button("Go") { onJump(date) }.fontWeight(.semibold) }
            }
            .onChange(of: date) { _, value in onJump(value) }
        }
    }
}
