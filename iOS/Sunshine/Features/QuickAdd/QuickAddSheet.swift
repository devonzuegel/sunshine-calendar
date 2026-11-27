import SwiftUI

/// Search, jump to a date, change time zones, or describe a new event in plain
/// words — the iPhone version of the Mac app's command palette (⌘K).
struct QuickAddSheet: View {
    @ObservedObject var store: CalendarStore
    var onCreate: (EventDraft) -> Void
    var onOpen: (CalendarEntry) -> Void
    @StateObject private var session = QuickAddSession()
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var inlineError: String?
    @State private var showingTips = false
    @State private var started = false

    private static let examples = ["Lunch with Sam tomorrow 1pm", "next friday", "3 weeks from now", "add Tokyo time zone", "Dinner Dec 11 at 7:30pm for 2h", "Holiday Christmas all day"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if let inlineError {
                                Label(inlineError, systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline).foregroundStyle(.orange)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }
                            if session.trimmedQuery.isEmpty {
                                emptyState
                            } else if session.items.isEmpty {
                                noResults
                            } else {
                                results
                            }
                            if showingTips {
                                QuickAddTips().id("tips")
                            }
                        }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 28)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: showingTips) { _, showing in
                        if showing { withAnimation { proxy.scrollTo("tips", anchor: .top) } }
                    }
                }
            }
            .background(Color(uiColor: SunshinePalette.chrome).ignoresSafeArea())
            .navigationTitle("Search & Quick Add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .tint(Color.sunshine)
        .task {
            guard !started else { return }
            started = true
            await start()
        }
    }

    // MARK: - Search field

    private var searchField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color.sunshine)
                TextField("Search, jump to a date, or create…", text: $session.query)
                    .font(.system(size: 19, weight: .medium))
                    .focused($focused)
                    .submitLabel(.go)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.sentences)
                    .onSubmit(performTop)
                    .accessibilityLabel("Search events, jump to a date, or describe a new event")
                if !session.query.isEmpty {
                    Button { session.query = ""; inlineError = nil } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.sunshine.opacity(focused ? 0.55 : 0.18), lineWidth: 1))
            HStack(spacing: 6) {
                if session.isSearching { ProgressView().controlSize(.mini) }
                Text(session.footerHint).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
    }

    // MARK: - Results

    private var groupedItems: [(String, [PaletteItem])] {
        var groups: [(String, [PaletteItem])] = []
        for item in session.items {
            let title: String
            switch item.kind {
            case .create: title = "Create"
            case .date: title = "Go to"
            case .zone: title = session.choosingReplacement ? "Replace a time zone" : "Time zones"
            case .event: title = "Events"
            case .help: title = "Help"
            }
            if let index = groups.firstIndex(where: { $0.0 == title }) { groups[index].1.append(item) }
            else { groups.append((title, [item])) }
        }
        return groups
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(groupedItems, id: \.0) { title, items in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.5).foregroundStyle(.secondary)
                        if title == "Events" && session.isSearching { ProgressView().controlSize(.mini) }
                    }
                    .padding(.leading, 4)
                    VStack(spacing: 6) {
                        ForEach(items) { item in
                            Button { perform(item.action) } label: {
                                PaletteRow(item: item, calendar: session.calendar, isTop: item.id == session.topItem?.id)
                            }
                            .buttonStyle(PaletteRowButtonStyle())
                            .accessibilityLabel(item.title + ". " + item.subtitle)
                            .accessibilityHint(item.id == session.topItem?.id ? "Top result. Return also performs it." : "")
                        }
                    }
                }
            }
            if session.choosingReplacement {
                Button("Keep my current time zones") { session.cancelReplacement() }
                    .font(.subheadline)
                    .padding(.leading, 4)
            }
        }
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.searchError ?? (session.isSearching ? "Searching your calendars…" : session.emptyMessage))
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text("Try “dinner”, “next Friday”, “Lunch tomorrow at noon”, or “add London”.")
                .font(.footnote).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Jump to")
                QuickAddChipLayout(spacing: 8) {
                    jumpChip("Today", symbol: "sun.max", days: 0)
                    jumpChip("Tomorrow", symbol: "sunrise", days: 1)
                    jumpChip("Next week", symbol: "calendar", query: "next week")
                    jumpChip("Next month", symbol: "calendar.badge.clock", query: "next month")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Try typing")
                QuickAddChipLayout(spacing: 8) {
                    ForEach(Self.examples, id: \.self) { example in
                        Button {
                            session.query = example
                            focused = true
                            Haptics.tick()
                        } label: {
                            Text(example)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Color(uiColor: SunshinePalette.background), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("What you can do")
                capability("plus.circle", "Describe an event", "“Coffee next Friday at 3pm at Tartine for 45m” opens a ready-to-review draft.")
                capability("magnifyingglass", "Find events", "Search titles and locations from the past six months through next year.")
                capability("calendar", "Jump to any date", "“Dec 11”, “12/11/27”, “in 2 weeks”, “last Monday”, “Christmas”.")
                capability("globe", "Change time zones", "“add Tokyo”, “remove London”, “make Buenos Aires primary”.")
            }
            if !showingTips {
                Button { withAnimation { showingTips = true } } label: {
                    Label("Gestures & tips", systemImage: "hand.tap").font(.subheadline.weight(.medium))
                }
                .padding(.leading, 4)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.5).foregroundStyle(.secondary).padding(.leading, 4)
    }

    private func capability(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.sunshine).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 12))
    }

    private func jumpChip(_ title: String, symbol: String, days: Int? = nil, query: String? = nil) -> some View {
        Button {
            let date: Date?
            if let days { date = session.calendar.date(byAdding: .day, value: days, to: session.calendar.startOfDay(for: Date())) }
            else { date = query.flatMap { DateJumpParser.parse($0, reference: Date(), calendar: session.calendar) } }
            if let date { perform(.jump(date)) }
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.sunshine.opacity(0.13), in: Capsule())
                .foregroundStyle(Color.sunshine)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func start() async {
        let calendar = store.calendar
        let seedStart = calendar.date(byAdding: .day, value: -14, to: store.firstVisibleDay) ?? store.firstVisibleDay
        let seedEnd = calendar.date(byAdding: .day, value: 28, to: store.firstVisibleDay) ?? store.firstVisibleDay
        session.reset(calendar: calendar, reference: Date(), events: store.entries(from: seedStart, to: seedEnd), sources: store.sources, primary: store.primaryTimeZoneID, comparisons: store.comparisonTimeZones, viewMode: store.viewMode, creationCalendar: store.creationCalendar)
        // Focus after the sheet's presentation animation so the keyboard appears reliably.
        try? await Task.sleep(for: .milliseconds(350))
        focused = true
        session.beginIndexLoad()
        let generation = session.generation
        let index = await PaletteEventSearchWorker.shared.index(for: store)
        guard session.generation == generation else { return }
        session.receiveIndex(index)
    }

    private func performTop() {
        guard let item = session.topItem else {
            if !session.trimmedQuery.isEmpty { Haptics.warning() }
            return
        }
        perform(item.action)
    }

    private func perform(_ action: PaletteAction) {
        inlineError = nil
        switch action {
        case .create(let proposal):
            guard var draft = store.newDraft(at: proposal.start, minutes: proposal.minutes, allDay: proposal.allDay) else {
                inlineError = store.message ?? "No editable calendars are available."
                store.message = nil
                Haptics.warning()
                return
            }
            draft.title = proposal.title
            draft.location = proposal.location
            Haptics.success()
            onCreate(draft)
        case .jump(let date):
            if store.viewMode == .year { store.setView(.month) }
            store.jump(to: date)
            Haptics.tap()
            dismiss()
        case .openDay(let date):
            store.setView(.day)
            store.jump(to: date)
            Haptics.tap()
            dismiss()
        case .openEvent(let entry):
            Haptics.tap()
            onOpen(entry)
        case .timeZone(let operation, let id):
            switch operation {
            case .primary:
                store.setPrimaryTimeZone(id)
                store.toast = StatusToast(message: "Primary time zone: " + TimeZoneCatalog.name(id))
            case .add:
                guard id != store.primaryTimeZoneID, !store.comparisonTimeZones.contains(id), store.comparisonTimeZones.count < 2 else { return }
                store.setComparisonZone(id, at: store.comparisonTimeZones.count)
                store.toast = StatusToast(message: "Added " + TimeZoneCatalog.name(id))
            case .remove:
                guard let slot = store.comparisonTimeZones.firstIndex(of: id) else { return }
                store.setComparisonZone(nil, at: slot)
                store.toast = StatusToast(message: "Removed " + TimeZoneCatalog.name(id))
            }
            Haptics.success()
            dismiss()
        case .replaceTimeZone(let id, let slot):
            store.setComparisonZone(id, at: slot)
            store.toast = StatusToast(message: "Now showing " + TimeZoneCatalog.name(id))
            Haptics.success()
            dismiss()
        case .chooseReplacement(let id):
            Haptics.tick()
            session.showReplacementChoices(for: id)
        case .tips:
            withAnimation { showingTips = true }
        }
    }
}

// MARK: - Rows

private struct PaletteRow: View {
    let item: PaletteItem
    let calendar: Calendar
    let isTop: Bool
    var body: some View {
        let tint = Color(uiColor: item.color)
        HStack(spacing: 12) {
            leading(tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                if item.kind == .create {
                    Text("New event").font(.system(size: 11, weight: .semibold)).foregroundStyle(tint).textCase(.uppercase)
                }
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(item.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let calendarTitle = item.calendarTitle {
                    HStack(spacing: 5) {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text(calendarTitle).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 4)
            if isTop {
                Image(systemName: "return")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isTop ? Color.sunshine.opacity(0.09) : Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isTop ? Color.sunshine.opacity(0.35) : Color.primary.opacity(0.06), lineWidth: isTop ? 1 : 0.5))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func leading(tint: Color) -> some View {
        if let date = item.date, item.kind == .event || item.kind == .create || item.kind == .date {
            VStack(spacing: 0) {
                Text(CalendarDateFormatting.string(date, timeZone: calendar.timeZone, format: "MMM", localized: true).uppercased())
                    .font(.system(size: 9, weight: .bold))
                Text(String(calendar.component(.day, from: date)))
                    .font(.system(size: 18, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .bottomTrailing) {
                if item.kind == .create {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white, tint)
                        .offset(x: 4, y: 4)
                }
            }
        } else {
            Image(systemName: item.symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
        }
    }
}

private struct PaletteRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Tips

private struct QuickAddTips: View {
    private let tips: [(String, String)] = [
        ("hand.tap", "Tap an empty time to place a new-event card, then tap the card to fill it in."),
        ("hand.point.up.left.and.text", "Long-press empty time and drag down to choose how long the event lasts."),
        ("arrow.up.and.down.and.arrow.left.and.right", "Long-press an event to lift it, then drag to a new time or day. Drag its round handles to resize."),
        ("arrow.left.and.right", "Swipe the grid sideways to move through days; tap a day heading to open it."),
        ("arrow.up.left.and.arrow.down.right", "Pinch the grid to make hours taller or shorter."),
        ("tray.and.arrow.down", "Select an event and choose To Bank to unschedule it; schedule bank tasks from the Bank."),
        ("arrow.uturn.backward", "Changes show an Undo button for a few seconds.")
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("GESTURES & TIPS").font(.system(size: 11, weight: .semibold)).tracking(0.5).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(tips.enumerated()), id: \.offset) { index, tip in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: tip.0).font(.system(size: 15)).foregroundStyle(Color.sunshine).frame(width: 24)
                        Text(tip.1).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 10).padding(.horizontal, 12)
                    if index < tips.count - 1 { Divider().padding(.leading, 48) }
                }
            }
            .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

// MARK: - Layout

/// Wraps chips onto as many lines as they need.
private struct QuickAddChipLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = fittedSize(view, width: width)
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = fittedSize(view, width: bounds.width)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }

    private func fittedSize(_ view: LayoutSubview, width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(.unspecified)
        guard width.isFinite, ideal.width > width else { return ideal }
        return view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }
}
