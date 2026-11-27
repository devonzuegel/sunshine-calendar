import SwiftUI

struct MonthView: View {
    @ObservedObject var store: CalendarStore
    var onOpen: (CalendarEntry) -> Void
    var onCreate: (Date) -> Void
    @State private var dragOffset: CGFloat = 0
    @State private var transitionEdge: Edge = .trailing

    private var calendar: Calendar { store.calendar }
    private var gridStart: Date { CalendarViewDates.monthGridStart(store.anchor, calendar: calendar) }
    private var monthStart: Date { CalendarViewDates.monthStart(store.anchor, calendar: calendar) }

    var body: some View {
        GeometryReader { geometry in
            let weeks = weekCount
            let headerHeight: CGFloat = 22
            let cellHeight = max(44, (geometry.size.height - headerHeight) / CGFloat(weeks))
            let cellWidth = geometry.size.width / 7
            let entries = store.entries(from: gridStart, to: calendar.addingDays(weeks * 7, to: gridStart))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { index in
                        let day = calendar.addingDays(index, to: gridStart)
                        Text(store.dateLabel(day, template: "EEE").uppercased())
                            .font(.system(size: 10, weight: .semibold)).tracking(0.4)
                            .foregroundStyle(calendar.isDateInWeekend(day) ? .tertiary : .secondary)
                            .frame(width: cellWidth, height: headerHeight)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(0..<weeks, id: \.self) { week in
                        HStack(spacing: 0) {
                            ForEach(0..<7, id: \.self) { index in
                                let day = calendar.addingDays(week * 7 + index, to: gridStart)
                                MonthDayCell(store: store, day: day, inMonth: calendar.isDate(day, equalTo: monthStart, toGranularity: .month), events: CalendarViewDates.events(entries, on: day, calendar: calendar), height: cellHeight, onOpenDay: { store.openDay(day) }, onOpen: onOpen, onCreate: { onCreate(day) })
                                    .frame(width: cellWidth, height: cellHeight)
                            }
                        }
                    }
                }
                .id(monthStart)
                .transition(.asymmetric(insertion: .move(edge: transitionEdge), removal: .move(edge: transitionEdge == .trailing ? .leading : .trailing)).combined(with: .opacity))
                .offset(x: dragOffset)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 20).onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                dragOffset = value.translation.width * 0.4
            }.onEnded { value in
                let horizontal = abs(value.translation.width) > abs(value.translation.height)
                let distance = horizontal ? value.translation.width : value.translation.height
                withAnimation(.easeInOut(duration: 0.28)) {
                    dragOffset = 0
                    if distance < -60 { transitionEdge = .trailing; store.navigate(1); Haptics.tick() }
                    else if distance > 60 { transitionEdge = .leading; store.navigate(-1); Haptics.tick() }
                }
            })
        }
        .background(Color(uiColor: SunshinePalette.background))
    }

    private var weekCount: Int {
        let end = calendar.date(byAdding: .month, value: 1, to: monthStart)!
        let days = calendar.dateComponents([.day], from: gridStart, to: end).day ?? 35
        return Int(ceil(Double(days) / 7))
    }
}

private struct MonthDayCell: View {
    @ObservedObject var store: CalendarStore
    let day: Date
    let inMonth: Bool
    let events: [CalendarEntry]
    let height: CGFloat
    var onOpenDay: () -> Void
    var onOpen: (CalendarEntry) -> Void
    var onCreate: () -> Void
    var body: some View {
        let today = store.calendar.isDateInToday(day)
        let capacity = max(0, Int((height - 26) / 15))
        let shown = events.prefix(events.count > capacity ? max(0, capacity - 1) : capacity)
        VStack(alignment: .leading, spacing: 2) {
            Text(store.dateLabel(day, template: "d"))
                .font(.system(size: 13, weight: today ? .bold : .medium))
                .foregroundStyle(today ? Color.white : (inMonth ? Color.primary : Color.secondary))
                .frame(width: 22, height: 22)
                .background(today ? Color.red : .clear, in: Circle())
                .padding(.leading, 2).padding(.top, 2)
            ForEach(Array(shown)) { event in
                MonthEventPill(event: event, calendar: store.calendar)
                    .onTapGesture { onOpen(event) }
            }
            if events.count > shown.count {
                Text("+\(events.count - shown.count)").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 3)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(store.calendar.isDateInWeekend(day) ? Color(uiColor: SunshinePalette.weekendTint) : .clear)
        .overlay(alignment: .top) { Rectangle().fill(Color(uiColor: SunshinePalette.gridLine)).frame(height: 0.5) }
        .overlay(alignment: .leading) { Rectangle().fill(Color(uiColor: SunshinePalette.gridLine)).frame(width: 0.5) }
        .opacity(inMonth ? 1 : 0.55)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpenDay)
        .onLongPressGesture(perform: onCreate)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(store.dateLabel(day, template: "EEEE MMMM d") + ", \(events.count) events")
        .accessibilityAddTraits(.isButton)
    }
}

private struct MonthEventPill: View {
    let event: CalendarEntry
    let calendar: Calendar
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 2) {
            if !event.allDay {
                Circle().fill(Color(uiColor: event.color)).frame(width: 4, height: 4)
            }
            Text(event.title)
                .font(.system(size: 9.5, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(Color(uiColor: event.color.cardInk(dark: dark)))
        }
        .padding(.horizontal, 3).frame(maxWidth: .infinity, minHeight: 13, alignment: .leading)
        .background(event.allDay ? Color(uiColor: event.color.cardFill(dark: dark)) : .clear, in: RoundedRectangle(cornerRadius: 3))
        .padding(.horizontal, 1.5)
    }
}

struct YearView: View {
    @ObservedObject var store: CalendarStore
    @State private var counts: [Date: Int] = [:]
    @State private var loadedYear: Date?
    private var calendar: Calendar { store.calendar }
    private var yearStart: Date { calendar.dateInterval(of: .year, for: store.anchor)!.start }
    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 18) {
                ForEach(0..<12, id: \.self) { month in
                    let start = calendar.date(byAdding: .month, value: month, to: yearStart)!
                    MiniMonth(store: store, month: start, counts: counts)
                }
            }
            .padding(14)
        }
        .background(Color(uiColor: SunshinePalette.background))
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
            withAnimation { store.navigate(value.translation.width < 0 ? 1 : -1) }
        })
        .task(id: "\(yearStart.timeIntervalSince1970)-\(store.revision)") {
            let entries = await store.entriesInBackground(from: yearStart, to: calendar.date(byAdding: .year, value: 1, to: yearStart)!)
            var result: [Date: Int] = [:]
            for entry in entries {
                var day = calendar.startOfDay(for: entry.start)
                let last = entry.end.addingTimeInterval(-1)
                var guardCount = 0
                while day <= last && guardCount < 62 { result[day, default: 0] += 1; day = calendar.addingDays(1, to: day); guardCount += 1 }
            }
            counts = result
        }
    }
}

private struct MiniMonth: View {
    @ObservedObject var store: CalendarStore
    let month: Date
    let counts: [Date: Int]
    var body: some View {
        let calendar = store.calendar
        let gridStart = CalendarViewDates.monthGridStart(month, calendar: calendar)
        VStack(alignment: .leading, spacing: 4) {
            Button {
                store.anchor = month
                store.setView(.month)
            } label: {
                Text(store.dateLabel(month, template: "MMMM"))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(calendar.isDate(month, equalTo: Date(), toGranularity: .month) ? Color.red : .primary)
            }.buttonStyle(.plain)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(0..<42, id: \.self) { index in
                    let day = calendar.addingDays(index, to: gridStart)
                    let inMonth = calendar.isDate(day, equalTo: month, toGranularity: .month)
                    let today = calendar.isDateInToday(day)
                    let count = counts[calendar.startOfDay(for: day)] ?? 0
                    VStack(spacing: 1) {
                        Text(inMonth ? store.dateLabel(day, template: "d") : "")
                            .font(.system(size: 8.5, weight: today ? .bold : .regular))
                            .foregroundStyle(today ? .white : .primary)
                            .frame(width: 14, height: 14)
                            .background(today && inMonth ? Color.red : .clear, in: Circle())
                        Circle().fill(Color.sunshine.opacity(inMonth && count > 0 ? min(1, 0.3 + Double(count) * 0.15) : 0)).frame(width: 3.5, height: 3.5)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if inMonth { store.openDay(day) } }
                }
            }
        }
    }
}
