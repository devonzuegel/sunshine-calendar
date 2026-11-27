import SwiftUI
import WidgetKit

private let sunOrange = Color(red: 0.95, green: 0.58, blue: 0.04)

/// The day as a strip: night shading from solar position, a marker at "now".
struct DaylightBar: View {
    let darkness: [Double]
    let fraction: Double
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                if darkness.isEmpty {
                    Capsule().fill(Color.primary.opacity(0.08))
                } else {
                    Capsule().fill(LinearGradient(stops: darkness.enumerated().map { index, value in
                        .init(color: Color(red: 0.98 - 0.62 * value, green: 0.86 - 0.5 * value, blue: 0.55 - 0.08 * value), location: Double(index) / Double(max(1, darkness.count - 1)))
                    }, startPoint: .leading, endPoint: .trailing))
                }
                Circle()
                    .fill(Color.red)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    .frame(width: height + 4, height: height + 4)
                    .offset(x: max(0, min(geometry.size.width - height - 4, geometry.size.width * fraction - (height + 4) / 2)))
            }
        }
        .frame(height: height + 4)
        .accessibilityHidden(true)
    }
}

private struct EventLine: View {
    let event: AgendaEvent
    let calendar: Calendar
    var showTime = true
    var titleFont: Font = .system(size: 13, weight: .semibold)
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5).fill(event.color).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(titleFont).lineLimit(1).foregroundStyle(Color.primary)
                if showTime {
                    Text(AgendaFormat.range(event, calendar: calendar)).font(.system(size: 11)).foregroundStyle(Color.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct DateHeading: View {
    let snapshot: AgendaSnapshot
    var large = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(AgendaFormat.weekday(snapshot.date, calendar: snapshot.calendar, full: large))
                .font(.system(size: large ? 13 : 11, weight: .bold)).foregroundStyle(.red)
            Text(AgendaFormat.dayNumber(snapshot.date, calendar: snapshot.calendar))
                .font(.system(size: large ? 22 : 18, weight: .semibold))
        }
    }
}

private struct SunTimes: View {
    let snapshot: AgendaSnapshot
    var body: some View {
        if let sunrise = snapshot.sunrise, let sunset = snapshot.sunset {
            HStack(spacing: 3) {
                Image(systemName: "sun.max.fill").foregroundStyle(sunOrange)
                Text(AgendaFormat.compactTime(sunrise, calendar: snapshot.calendar) + "–" + AgendaFormat.compactTime(sunset, calendar: snapshot.calendar))
            }
            .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct AgendaWidgetView: View {
    let snapshot: AgendaSnapshot
    let family: WidgetFamily

    var body: some View {
        switch family {
        case .accessoryInline: inline
        case .accessoryRectangular: rectangular
        case .accessoryCircular: circular
        case .systemMedium: medium
        case .systemLarge, .systemExtraLarge: large
        default: small
        }
    }

    private var unauthorized: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(sunOrange)
            Text("Open Sunshine to connect your calendars").font(.system(size: 12, weight: .medium))
        }
    }

    // MARK: Home screen

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                DateHeading(snapshot: snapshot)
                Spacer(minLength: 0)
            }
            DaylightBar(darkness: snapshot.darkness, fraction: snapshot.dayFraction, height: 5)
            if !snapshot.authorized { unauthorized }
            else if let next = snapshot.next {
                VStack(alignment: .leading, spacing: 2) {
                    EventLine(event: next, calendar: snapshot.calendar, titleFont: .system(size: 14, weight: .semibold))
                    Text(snapshot.calendar.isDate(next.start, inSameDayAs: snapshot.date) ? (next.start <= snapshot.date ? "Now" : AgendaFormat.relative(until: next.start, from: snapshot.date)) : "Tomorrow")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(sunOrange)
                        .padding(.leading, 9)
                }
                let more = snapshot.remainingToday.count - 1
                if more > 0 { Text("+\(more) more today").font(.system(size: 10)).foregroundStyle(.secondary).padding(.leading, 9) }
            } else {
                Text("Nothing else today").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            SunTimes(snapshot: snapshot)
        }
        .widgetURL(snapshot.next?.deepLink)
    }

    private var medium: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                DateHeading(snapshot: snapshot, large: true)
                if let allDay = snapshot.allDayToday.first {
                    Text(allDay.title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(allDay.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer(minLength: 0)
                DaylightBar(darkness: snapshot.darkness, fraction: snapshot.dayFraction, height: 5)
                SunTimes(snapshot: snapshot)
            }
            .frame(width: 104)
            VStack(alignment: .leading, spacing: 7) {
                if !snapshot.authorized { unauthorized }
                else if snapshot.remainingToday.isEmpty {
                    Text("Nothing else today").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    if let first = snapshot.tomorrow.first(where: { !$0.allDay }) {
                        Text("TOMORROW").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        Link(destination: first.deepLink ?? URL(string: "sunshine://today")!) { EventLine(event: first, calendar: snapshot.calendar) }.tint(.primary)
                    }
                } else {
                    ForEach(snapshot.remainingToday.prefix(3)) { event in
                        Link(destination: event.deepLink ?? URL(string: "sunshine://today")!) { EventLine(event: event, calendar: snapshot.calendar) }.tint(.primary)
                    }
                    let more = snapshot.remainingToday.count - 3
                    if more > 0 { Text("+\(more) more").font(.system(size: 10)).foregroundStyle(.secondary).padding(.leading, 9) }
                }
                Spacer(minLength: 0)
            }
        }
        .widgetURL(URL(string: "sunshine://today"))
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                DateHeading(snapshot: snapshot, large: true)
                Spacer()
                SunTimes(snapshot: snapshot)
            }
            DaylightBar(darkness: snapshot.darkness, fraction: snapshot.dayFraction, height: 6)
            if !snapshot.authorized { unauthorized }
            else {
                ForEach(snapshot.allDayToday.prefix(2)) { event in
                    Text(event.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(event.color.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
                }
                if snapshot.remainingToday.isEmpty {
                    Text("Nothing else today").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                ForEach(snapshot.remainingToday.prefix(6)) { event in
                    Link(destination: event.deepLink ?? URL(string: "sunshine://today")!) { EventLine(event: event, calendar: snapshot.calendar) }.tint(.primary)
                }
                let tomorrow = snapshot.tomorrow.filter { !$0.allDay }
                if !tomorrow.isEmpty && snapshot.remainingToday.count < 5 {
                    Text("TOMORROW").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).padding(.top, 2)
                    ForEach(tomorrow.prefix(5 - snapshot.remainingToday.count)) { event in
                        Link(destination: event.deepLink ?? URL(string: "sunshine://today")!) { EventLine(event: event, calendar: snapshot.calendar) }.tint(.primary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .widgetURL(URL(string: "sunshine://today"))
    }

    // MARK: Lock screen

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let next = snapshot.next, snapshot.authorized {
                Text(next.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(AgendaFormat.range(next, calendar: snapshot.calendar)).font(.system(size: 12)).lineLimit(1)
                Text(snapshot.calendar.isDate(next.start, inSameDayAs: snapshot.date) ? (next.start <= snapshot.date ? "Now" : AgendaFormat.relative(until: next.start, from: snapshot.date)) : "Tomorrow")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            } else {
                Label("No more events today", systemImage: "sun.max").font(.system(size: 13, weight: .medium))
                if let sunset = snapshot.sunset { Text("Sunset " + AgendaFormat.time(sunset, calendar: snapshot.calendar)).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(snapshot.next?.deepLink)
    }

    private var inline: some View {
        Group {
            if let next = snapshot.next, snapshot.authorized {
                Text("\(Image(systemName: "calendar")) \(next.title) · \(AgendaFormat.time(next.start, calendar: snapshot.calendar))")
            } else if let sunset = snapshot.sunset {
                Text("\(Image(systemName: "sunset")) Sunset \(AgendaFormat.time(sunset, calendar: snapshot.calendar))")
            } else {
                Text("No more events today")
            }
        }
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: "sun.max.fill").font(.system(size: 10))
                if let next = snapshot.next, snapshot.authorized {
                    Text(AgendaFormat.compactTime(next.start, calendar: snapshot.calendar)).font(.system(size: 13, weight: .semibold)).minimumScaleFactor(0.6)
                } else if let sunset = snapshot.sunset {
                    Text(AgendaFormat.compactTime(sunset, calendar: snapshot.calendar)).font(.system(size: 13, weight: .semibold)).minimumScaleFactor(0.6)
                }
            }
        }
    }
}
