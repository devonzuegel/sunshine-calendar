import Charts
import SwiftUI

struct ForecastRequest: Identifiable {
    let id = UUID()
    let day: Date
}

/// Hourly detail for one day, standing in for the Mac app's weather strip graphs.
struct WeatherForecastView: View {
    @ObservedObject var store: CalendarStore
    @ObservedObject var weather: WeatherOverlay
    @State var day: Date
    @Environment(\.dismiss) private var dismiss

    private var calendar: Calendar { store.calendar }
    private var hours: [WeatherHour] { weather.hours(on: day, calendar: calendar) }
    private var summary: WeatherDaySummary? { WeatherDaySummary.make(hours) }
    private var sunTimes: (sunrise: Date?, sunset: Date?) {
        guard let coordinate = store.daylight.coordinate(forZone: store.primaryTimeZone, isPrimary: true) else { return (nil, nil) }
        let transitions = DaylightMath.sunTransitions(on: day, coordinate: coordinate, calendar: calendar)
        let start = calendar.startOfDay(for: day)
        let sunrise = transitions.first(where: { $0.sunrise }).map { start.addingTimeInterval($0.minute * 60) }
        let sunset = transitions.last(where: { !$0.sunrise }).map { start.addingTimeInterval($0.minute * 60) }
        return (sunrise, sunset)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if hours.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(weather.isLoading ? "Loading forecast…" : "No forecast for this day", systemImage: "cloud")
                                .font(.headline)
                            Text("Forecasts cover the past 7 days and the next 16 days.").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        if calendar.isDateInToday(day), let window = OutdoorWeatherWindow.best(hours: weather.hours(from: Date(), to: Date().addingTimeInterval(86400)), now: Date()) {
                            card {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Best time outside").font(.subheadline.weight(.semibold))
                                        Text(EventTimeLabel.string(start: window.start, end: window.end, calendar: calendar, includeDuration: false)).font(.title3.weight(.semibold)).monospacedDigit()
                                    }
                                } icon: { Image(systemName: "figure.walk").foregroundStyle(Color.sunshine) }
                            }
                        }
                        temperatureChart
                        rainChart
                        windChart
                        hourlyStrip
                    }
                    Link("Weather data: Open-Meteo", destination: URL(string: "https://open-meteo.com/")!)
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Color(uiColor: SunshinePalette.chrome).ignoresSafeArea())
            .navigationTitle(weather.city.isEmpty ? "Forecast" : weather.city)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button { day = calendar.addingDays(-1, to: day) } label: { Image(systemName: "chevron.left") }
                    Spacer()
                    Button("Today") { day = calendar.startOfDay(for: Date()) }
                    Spacer()
                    Button { day = calendar.addingDays(1, to: day) } label: { Image(systemName: "chevron.right") }
                }
            }
            .task { if weather.hours.isEmpty { weather.load() } }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            if let summary {
                WeatherSymbol(name: summary.symbol).font(.system(size: 40))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(store.dateLabel(day, template: "EEEE MMMM d")).font(.headline)
                if let summary, let high = summary.high, let low = summary.low {
                    let h = WeatherTemperature(fahrenheit: high), l = WeatherTemperature(fahrenheit: low)
                    (Text("\(h.shortCelsius) / \(l.shortCelsius)").font(.title2.weight(.semibold))
                     + Text("  \(h.shortFahrenheit) / \(l.shortFahrenheit)F").font(.subheadline).foregroundColor(.secondary))
                }
                HStack(spacing: 10) {
                    if let sunrise = sunTimes.sunrise { Label(CalendarDateFormatting.clock(sunrise, timeZone: calendar.timeZone), systemImage: "sunrise.fill") }
                    if let sunset = sunTimes.sunset { Label(CalendarDateFormatting.clock(sunset, timeZone: calendar.timeZone), systemImage: "sunset.fill") }
                }
                .font(.caption).foregroundStyle(.secondary).symbolRenderingMode(.multicolor)
            }
        }
    }

    private func card<Content: View>(_ title: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
            content()
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 16))
    }

    private var nowMark: Date? { calendar.isDateInToday(day) ? Date() : nil }

    private var temperatureChart: some View {
        card("Temperature · °C") {
            Chart {
                ForEach(hours.filter { $0.temperature != nil }) { hour in
                    AreaMark(x: .value("Time", hour.date), y: .value("°C", WeatherTemperature(fahrenheit: hour.temperature!).celsius))
                        .foregroundStyle(LinearGradient(colors: [WeatherStripPalette.actualTemperature.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("Time", hour.date), y: .value("°C", WeatherTemperature(fahrenheit: hour.temperature!).celsius), series: .value("Series", "Actual"))
                        .foregroundStyle(WeatherStripPalette.actualTemperature)
                        .interpolationMethod(.catmullRom)
                }
                ForEach(hours.filter { $0.apparentTemperature != nil }) { hour in
                    LineMark(x: .value("Time", hour.date), y: .value("°C", WeatherTemperature(fahrenheit: hour.apparentTemperature!).celsius), series: .value("Series", "Feels like"))
                        .foregroundStyle(WeatherStripPalette.feelsLikeTemperature.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .interpolationMethod(.catmullRom)
                }
                if let nowMark { RuleMark(x: .value("Now", nowMark)).foregroundStyle(.red.opacity(0.6)) }
            }
            .chartXAxis { hourAxis }
            .frame(height: 150)
            Text("Dashed: feels like").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var rainChart: some View {
        card("Rain · chance and amount") {
            Chart {
                ForEach(hours) { hour in
                    BarMark(x: .value("Time", hour.date, unit: .hour), y: .value("Chance", hour.precipitationProbability ?? 0))
                        .foregroundStyle(WeatherStripPalette.rain.opacity(0.35 + 0.6 * min(1, (hour.precipitation ?? 0) / 2)))
                }
                if let nowMark { RuleMark(x: .value("Now", nowMark)).foregroundStyle(.red.opacity(0.6)) }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in AxisGridLine(); AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") } } }
            .chartXAxis { hourAxis }
            .frame(height: 110)
            let total = hours.compactMap(\.precipitation).reduce(0, +)
            Text(total > 0.05 ? String(format: "%.1f mm total · darker bars mean heavier rain", total) : "No rain expected").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var windChart: some View {
        card("Wind (mph) and UV") {
            Chart {
                ForEach(hours.filter { $0.windSpeed != nil }) { hour in
                    LineMark(x: .value("Time", hour.date), y: .value("mph", hour.windSpeed!), series: .value("Series", "Wind"))
                        .foregroundStyle(WeatherStripPalette.wind)
                        .interpolationMethod(.catmullRom)
                }
                ForEach(hours.filter { $0.windGusts != nil }) { hour in
                    LineMark(x: .value("Time", hour.date), y: .value("mph", hour.windGusts!), series: .value("Series", "Gusts"))
                        .foregroundStyle(WeatherStripPalette.wind.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                ForEach(hours.filter { ($0.uvIndex ?? 0) > 0.5 }) { hour in
                    BarMark(x: .value("Time", hour.date, unit: .hour), y: .value("UV", hour.uvIndex! * 2), width: .fixed(4))
                        .foregroundStyle(WeatherUVStyle.color(hour.uvIndex!).opacity(0.6))
                }
            }
            .chartXAxis { hourAxis }
            .frame(height: 110)
            if let peak = hours.compactMap(\.uvIndex).max(), peak > 0.5 {
                Text(String(format: "Peak UV %.0f · %@", peak, WeatherFeel.uv(peak)) + (hours.compactMap(\.windSpeed).max().map { " · " + WeatherFeel.wind($0, gust: hours.compactMap(\.windGusts).max()) } ?? ""))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var hourAxis: some AxisContent {
        AxisMarks(values: .stride(by: .hour, count: 6)) { value in
            AxisGridLine()
            AxisValueLabel {
                if let date = value.as(Date.self) { Text(CalendarDateFormatting.clock(date, timeZone: calendar.timeZone)) }
            }
        }
    }

    private var hourlyStrip: some View {
        card("Hourly") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(hours.filter { calendar.component(.hour, from: $0.date) % 1 == 0 }) { hour in
                        VStack(spacing: 5) {
                            Text(CalendarDateFormatting.clock(hour.date, timeZone: calendar.timeZone)).font(.caption2).foregroundStyle(.secondary)
                            WeatherSymbol(name: hour.symbol).font(.system(size: 18)).frame(height: 22)
                            if let temp = hour.temperature {
                                Text(WeatherTemperature(fahrenheit: temp).shortCelsius).font(.subheadline.weight(.semibold))
                                Text(WeatherTemperature(fahrenheit: temp).shortFahrenheit).font(.caption2).foregroundStyle(.secondary)
                            }
                            if let chance = hour.precipitationProbability, chance >= 10 {
                                Text("\(Int(chance))%").font(.caption2.weight(.medium)).foregroundStyle(WeatherStripPalette.rain)
                            }
                        }
                        .frame(minWidth: 36)
                    }
                }
            }
        }
    }
}

/// Sun symbols in full color; clouds, rain and moon in readable grays and blues.
struct WeatherSymbol: View {
    let name: String
    var body: some View {
        if name.contains("sun") {
            Image(systemName: name).symbolRenderingMode(.multicolor)
        } else if name.contains("rain") || name.contains("bolt") || name.contains("snow") {
            Image(systemName: name).symbolRenderingMode(.palette).foregroundStyle(Color.secondary, WeatherStripPalette.rain)
        } else {
            Image(systemName: name).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
        }
    }
}
