import SwiftUI
import AppKit
import MapKit
import CoreLocation

enum WeatherStripPalette {
    // Keep the original purple/blue/teal palette, grouping related measures.
    static let actualTemperature = Color(red:0.43,green:0.29,blue:0.71)
    static let feelsLikeTemperature = Color(red:0.56,green:0.43,blue:0.77)
    static let humidity = Color(red:0.35,green:0.47,blue:0.64)
    static let rain = Color(red:0.29,green:0.59,blue:0.83)
    static let wind = Color(red:0.10,green:0.54,blue:0.43)
    static let windGust = Color(red:0.07,green:0.39,blue:0.31)
    static let windDirection = Color(red:0.35,green:0.62,blue:0.52)
}

// Personal comfort/volleyball heuristics, not competition or safety limits.
enum WeatherFeel {
    static func temperature(_ fahrenheit:Double) -> String {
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
    static func wind(_ mph:Double,gust:Double?) -> String {
        let description: String
        switch mph {
        case ..<3: description = "Calm · great for volleyball"
        case ..<7: description = "Light breeze · little ball drift"
        case ..<12: description = "Breezy · noticeable ball drift"
        case ..<18: description = "Windy · harder volleyball"
        case ..<25: description = "Strong wind · difficult volleyball"
        default: description = "Very windy · challenging volleyball"
        }
        return description + ((gust ?? mph) >= max(15,mph+6) ? " · gusty" : "")
    }
    static func humidity(_ percent:Double) -> String {
        switch percent { case ..<30: return "Dry"; case ..<60: return "Moderate"; case ..<80: return "Humid"; default: return "Very humid" }
    }
    static func uv(_ value:Double) -> String {
        switch value { case ..<3: return "Low"; case ..<6: return "Moderate"; case ..<8: return "High"; case ..<11: return "Very high"; default: return "Extreme" }
    }
}

enum WeatherTopBand {
    enum Tone: Equatable { case night, low, moderate, high }
    static func tone(isDay: Bool, uv: Double?, showUV: Bool) -> Tone {
        guard isDay else { return .night }
        guard showUV, let uv, uv.isFinite else { return .low }
        return uv < 3 ? .low : uv < 6 ? .moderate : .high
    }
    static func labelColor(_ tone: Tone) -> Color {
        // Use readable golds from the rail's palette; night uses the normal
        // dark/light text color rather than an unrelated UV warning orange.
        switch tone {
        case .night: return .primary
        case .low: return Color(red:0.62,green:0.51,blue:0.29)
        case .moderate: return Color(red:0.65,green:0.51,blue:0.23)
        case .high: return Color(red:0.72,green:0.43,blue:0.20)
        }
    }
    static func color(_ tone: Tone) -> Color {
        switch tone {
        case .night: return Color(red:0.53,green:0.57,blue:0.66)
        case .low: return Color(red:0.85,green:0.78,blue:0.60)
        case .moderate: return Color(red:0.80,green:0.67,blue:0.39)
        case .high: return Color(red:0.85,green:0.56,blue:0.32)
        }
    }
}

enum WeatherStripSizing {
    static func clamped(_ height: Double, maximum: Double = 320) -> Double {
        min(max(88,maximum),max(88,height.isFinite ? height : 108))
    }
    static func resized(start: Double, translation: CGFloat, scale: Double, maximum: Double = 320) -> Double {
        clamped(start-Double(translation)/max(0.1,scale),maximum:maximum)
    }
}

enum WeatherStripPresentation: Equatable {
    case hidden, loading, unavailable, forecast
    static func resolve(visible: Bool, loading: Bool, hasForecast: Bool) -> Self {
        if !visible { return .hidden }
        if loading { return .loading }
        return hasForecast ? .forecast : .unavailable
    }
    func height(preferred: CGFloat, scale: Double) -> CGFloat {
        switch self {
        case .hidden: return 0
        case .loading, .unavailable: return CGFloat(30*scale)
        case .forecast: return preferred
        }
    }
}

struct WeatherStripScale {
    let lower: Double
    let upper: Double
    let uvUpper: Double
    let rainUpper: Double
    let windUpper: Double
    init(hours: [WeatherHour]) {
        let temperatures = hours.compactMap(\.temperature)+hours.compactMap(\.apparentTemperature)
        lower = floor((temperatures.min() ?? 45)/5)*5
        upper = max(lower+10,ceil((temperatures.max() ?? 65)/5)*5)
        uvUpper = max(11,ceil(hours.compactMap(\.uvIndex).max() ?? 11))
        rainUpper = max(1,ceil(hours.compactMap(\.precipitation).max() ?? 1))
        let winds = hours.compactMap(\.windSpeed)+hours.compactMap(\.windGusts)
        windUpper = max(10,ceil((winds.max() ?? 10)/5)*5)
    }
    func fraction(_ temperature: Double) -> Double { min(1,max(0,(temperature-lower)/(upper-lower))) }
}

enum WeatherUVStyle {
    static func color(_ index: Double) -> Color {
        switch index { case ..<3: return .green; case ..<6: return Color(red:0.75,green:0.57,blue:0.08); case ..<8: return .orange; case ..<11: return .red; default: return .purple }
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
            return abs(temp-68)*0.7+chance*0.3+wind*0.5+(hour.uvIndex ?? 0)*2
        }
        var best: (OutdoorWeatherWindow,Double)?
        for (a,b) in zip(upcoming,upcoming.dropFirst()) {
            guard b.date.timeIntervalSince(a.date) == 3600, let first = score(a), let second = score(b) else { continue }
            let value = first+second
            if best == nil || value < best!.1 {
                best = (OutdoorWeatherWindow(start:a.date,end:b.date.addingTimeInterval(3600)),value)
            }
        }
        return best?.0
    }
}

private struct WeatherStripCorner: View {
    let height: CGFloat
    @ObservedObject var model: CalendarModel
    @ObservedObject var weather: WeatherOverlay
    @State private var resolvedName: String?
    @State private var resolvedZone: TimeZone?
    @State private var geocoder = CLGeocoder()
    private var coordinate: CLLocationCoordinate2D? {
        if let place = weather.selectedLocation { return CLLocationCoordinate2D(latitude:place.latitude,longitude:place.longitude) }
        return weather.macCoordinate.map { CLLocationCoordinate2D(latitude:$0.latitude,longitude:$0.longitude) }
    }
    private var compactLocationName:String {
        let name = weather.selectedLocation?.name ?? weather.locationName
        return name.components(separatedBy:", ").filter { !["United States","US","USA"].contains($0) }.joined(separator:", ")
    }
    private var zone: TimeZone? {
        if let place = weather.selectedLocation, let zone = TimeZone(identifier:place.timeZoneID ?? place.id) { return zone }
        return resolvedZone
    }
    var body: some View {
        TimelineView(.periodic(from:.now,by:60)) { timeline in
            VStack(spacing:5) {
                if let coordinate {
                    WeatherLocatorMap(coordinate:coordinate)
                    .frame(height:max(25,min(125,height-25)))
                    .clipShape(RoundedRectangle(cornerRadius:5))
                    .id(weather.locationKey)
                    .accessibilityLabel("Map of the forecast location")
                } else { Image(systemName:"map").foregroundStyle(.secondary) }
                HStack(spacing:3) {
                    Text((resolvedName ?? compactLocationName).components(separatedBy:",").first ?? compactLocationName)
                        .fontWeight(.medium)
                    Spacer(minLength:0)
                    if let zone {
                        Text(CalendarDateFormatting.string(timeline.date,timeZone:zone,format:"h:mma").lowercased()+" "+(zone.abbreviation(for:timeline.date) ?? zone.identifier))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }.appFont(size:7).lineLimit(1).minimumScaleFactor(0.7)

            }.padding(.horizontal,5).frame(width:model.timeGutterWidth,height:height)
        }
        .task(id:weather.locationKey) {
            resolvedName = nil; resolvedZone = nil
            geocoder.cancelGeocode()
            guard let coordinate else { return }
            do {
                let places = try await geocoder.reverseGeocodeLocation(CLLocation(latitude:coordinate.latitude,longitude:coordinate.longitude))
                guard !Task.isCancelled, let place = places.first else { return }
                let city = place.locality ?? place.name
                resolvedName = [city,place.administrativeArea].compactMap { $0 }.joined(separator:", ")
                resolvedZone = place.timeZone
            } catch { }
        }
    }
}

struct WeatherWeekStrip: View {
    @ObservedObject private var textSize = AppTextSize.shared
    @ObservedObject var model: CalendarModel
    @ObservedObject var weather: WeatherOverlay
    init(model: CalendarModel) { self.model = model; self.weather = model.weather }
    @AppStorage("weatherStripHeight") private var savedHeight = 108.0
    @State private var resizeStart: Double?
    @State private var liveHeight: Double?
    @State private var hoveringResize = false
    @State private var hoveredLayer: WeatherOverlay.GraphLayer?
    @State private var hoverCandidate: WeatherOverlay.GraphLayer?
    private var maximumHeight: Double { min(320,Double((NSScreen.main?.visibleFrame.height ?? 900)*0.45)/textSize.scale) }
    private var stripHeight: CGFloat { AppTextSize.points(CGFloat(WeatherStripSizing.clamped(liveHeight ?? savedHeight,maximum:maximumHeight))) }
    private var active: Bool { weather.showHorizontalStrip }
    private var hasForecast: Bool { !weather.hours(from:model.weekStart,to:model.weekEnd).isEmpty }
    private var presentation: WeatherStripPresentation { .resolve(visible:active,loading:weather.isLoading,hasForecast:hasForecast) }
    var body: some View {
        Group {
            if presentation == .loading || presentation == .unavailable { compactStatus }
            else { forecast }
        }
        .frame(height:presentation.height(preferred:stripHeight,scale:textSize.scale))
        .clipped().allowsHitTesting(active).accessibilityHidden(!active)
        .onChange(of:hoverCandidate) { _,candidate in
            hoveredLayer = candidate
        }
        .onDisappear { hoverCandidate = nil; hoveredLayer = nil }
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration:0.22),value:presentation)
    }
    private var compactStatus: some View {
        HStack(spacing:8) {
            Image(systemName:"cloud.sun").foregroundStyle(.secondary)
            Text("Weather").foregroundStyle(.secondary)
            Text(weather.locationName).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
                .layoutPriority(-1)
            if presentation == .loading {
                ProgressView().controlSize(.mini).accessibilityLabel("Loading weather")
                Text("Loading forecast…").foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text(weather.hours.isEmpty ? weather.status : "No forecast for these dates")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .appHelp(weather.hours.isEmpty ? weather.status : "No weather for these dates · forecasts cover the next 16 days")
                Button("Retry") { weather.load(zoneID:model.primaryTimeZoneID,force:true) }.buttonStyle(.borderless)
            }
            Spacer(minLength:0)
        }.appFont(size:10).padding(.horizontal,12)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            .background(Color(nsColor:.textBackgroundColor))
    }
    private var forecast: some View {
        GeometryReader { geometry in
            let width = max(1,(geometry.size.width-model.timeGutterWidth)/CGFloat(model.visibleDayCount))
            let visibleHours = weather.hours(from:model.weekStart,to:model.weekEnd)
            let scale = WeatherStripScale(hours:visibleHours)
            HStack(spacing:0) {
                WeatherStripCorner(height:stripHeight,model:model,weather:weather)
                HStack(spacing:0) {
                    ForEach(-1..<(model.visibleDayCount+1),id:\.self) { index in
                        let day = model.calendar.date(byAdding:.day,value:index,to:model.weekStart)!
                        WeatherStripDay(model:model,weather:weather,day:day,scale:scale,hoveredLayer:$hoveredLayer,hoverCandidate:$hoverCandidate)
                            .frame(width:width)
                    }
                }
                .offset(x:-width+model.horizontalOffset)
                .frame(width:max(1,geometry.size.width-model.timeGutterWidth),alignment:.leading).clipped()
            }
            .transaction { if model.trackingHorizontalScroll { $0.disablesAnimations = true } }
        }
        .overlay(alignment:.top) {
            if presentation == .forecast {
                ZStack(alignment:.top) {
                    Color(nsColor:.textBackgroundColor)
                    Capsule().fill(Color.primary.opacity(hoveringResize || resizeStart != nil ? 0.30 : 0.12))
                        .frame(width:28,height:2).padding(.top,1)
                }.frame(maxWidth:.infinity).frame(height:7).contentShape(Rectangle())
                    .onHover { hovering in
                        hoveringResize = hovering
                        if hovering { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                    }
                    .highPriorityGesture(DragGesture(minimumDistance:1,coordinateSpace:.global)
                        .onChanged { value in
                            if resizeStart == nil { resizeStart = WeatherStripSizing.clamped(savedHeight,maximum:maximumHeight) }
                            liveHeight = WeatherStripSizing.resized(start:resizeStart ?? savedHeight,translation:value.translation.height,scale:textSize.scale,maximum:maximumHeight)
                        }
                        .onEnded { _ in
                            if let liveHeight { savedHeight = liveHeight }
                            liveHeight = nil; resizeStart = nil
                        })
                    .onTapGesture(count:2) { savedHeight = 108 }
                    .accessibilityLabel("Weather strip height")
                    .accessibilityValue("\(Int(stripHeight)) points")
                    .accessibilityAdjustableAction { direction in
                        savedHeight = WeatherStripSizing.clamped(savedHeight+(direction == .increment ? 16 : -16),maximum:maximumHeight)
                    }
                    .appHelp("Drag to resize the weather strip · Double-click to reset")
            }
        }
        .overlay {
            GeometryReader { geometry in
                Canvas { context,size in
                    let gutter = model.timeGutterWidth
                    let dayWidth = max(1,(size.width-gutter)/CGFloat(model.visibleDayCount))
                    var boundaries = Path()
                    for index in -1...(model.visibleDayCount+1) {
                        let x = gutter+model.horizontalOffset+CGFloat(index)*dayWidth
                        guard x >= gutter, x <= size.width else { continue }
                        boundaries.move(to:CGPoint(x:x,y:0))
                        boundaries.addLine(to:CGPoint(x:x,y:size.height))
                        if let day = model.calendar.date(byAdding:.day,value:index,to:model.weekStart) {
                            let weekday = model.calendar.component(.weekday,from:day)-1
                            let initial = model.calendar.veryShortWeekdaySymbols[weekday]
                            context.draw(Text(initial).font(.system(size:AppTextSize.points(8),weight:.medium)).foregroundColor(.secondary),
                                         at:CGPoint(x:x+AppTextSize.points(5),y:size.height-8),anchor:.leading)
                        }
                    }
                    context.stroke(boundaries,with:.color(.primary.opacity(0.24)),lineWidth:0.65)
                }
            }.allowsHitTesting(false)
        }
    }
}

private struct WeatherStripDay: View {
    @ObservedObject var model: CalendarModel
    @ObservedObject var weather: WeatherOverlay
    let day: Date
    let scale: WeatherStripScale
    @Binding var hoveredLayer: WeatherOverlay.GraphLayer?
    @Binding var hoverCandidate: WeatherOverlay.GraphLayer?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoverX: CGFloat?
    @Environment(\.colorScheme) private var scheme
    private var hours: [WeatherHour] { weather.hours(on:day,calendar:model.calendar).sorted { $0.date < $1.date } }
    private let purple = WeatherStripPalette.actualTemperature
    private let blue = WeatherStripPalette.rain
    private func x(_ date: Date, width: CGFloat) -> CGFloat { CGFloat(model.minuteOfDay(date)/1440)*width }
    private func drawMetricLine(context: GraphicsContext, size: CGSize, baseline: CGFloat,
                                value: (WeatherHour) -> Double?, upper: Double,
                                color: Color, dash: [CGFloat] = [], circular: Bool = false, lineWidth: CGFloat = 0.9) {
        func point(_ hour: WeatherHour, _ value: Double) -> CGPoint {
            CGPoint(x:x(hour.date,width:size.width),y:baseline-3-CGFloat(max(0,min(1,value/upper)))*max(1,baseline-14))
        }
        var path = Path()
        var previous: (Date,Double)?
        for hour in hours {
            guard let value = value(hour) else { previous = nil; continue }
            let p = point(hour,value)
            if let previous, hour.date.timeIntervalSince(previous.0) <= 5400,
               !circular || abs(value-previous.1) <= 180 { path.addLine(to:p) }
            else { path.move(to:p) }
            previous = (hour.date,value)
        }
        let midnight = model.calendar.date(byAdding:.day,value:1,to:model.calendar.startOfDay(for:day))!
        if let previous, midnight.timeIntervalSince(previous.0) <= 5400,
           let next = weather.hour(at:midnight), let value = value(next),
           !circular || abs(value-previous.1) <= 180 {
            path.addLine(to:CGPoint(x:size.width,y:point(next,value).y))
        }
        context.stroke(path,with:.color(color.opacity(0.8)),style:StrokeStyle(lineWidth:lineWidth,lineCap:.round,dash:dash))
    }
    private func drawHoverLabels(context: GraphicsContext, plotSize: CGSize) {
        guard let hoverX, !model.trackingHorizontalScroll else { return }
        let guideX = min(plotSize.width,max(0,hoverX))
        let baseline = max(1,plotSize.height-18)
                            let minute = Double(guideX/max(1,plotSize.width))*1440
                            if let hour = hours.first(where:{ model.minuteOfDay($0.date) <= minute && minute < model.minuteOfDay($0.date)+60 }) {
                                // Sort by the rendered curve at the cursor, interpolating between
                                // hourly samples so crossings reorder at their visual position.
                                func interpolated(_ key: (WeatherHour) -> Double?) -> Double? {
                                    guard let current = key(hour) else { return nil }
                                    let elapsed = (minute-model.minuteOfDay(hour.date))/60
                                    guard let next = weather.hour(at:hour.date.addingTimeInterval(3600)),
                                          let following = key(next) else { return current }
                                    return current+(following-current)*max(0,min(1,elapsed))
                                }
                                func metricY(_ value: Double, upper: Double) -> CGFloat {
                                    baseline-3-CGFloat(max(0,min(1,value/upper)))*max(1,baseline-14)
                                }
                                func temperatureY(_ value: Double) -> CGFloat {
                                    8+(1-scale.fraction(value))*max(1,baseline-16)
                                }
                                var values: [(String,Color,CGFloat)] = []
                                if weather.showTemperature, let value = hour.temperature { values.append(("Air \(WeatherTemperature(fahrenheit:value).pairedLabel) - Actual · \(WeatherFeel.temperature(value))",purple,temperatureY(interpolated { $0.temperature } ?? value))) }
                                if weather.showTemperature, let value = hour.apparentTemperature { values.append(("Air \(WeatherTemperature(fahrenheit:value).pairedLabel) - Feels Like · \(WeatherFeel.temperature(value))",WeatherStripPalette.feelsLikeTemperature,temperatureY(interpolated { $0.apparentTemperature } ?? value))) }
                                if weather.showUV, let value = hour.uvIndex { values.append((String(format:"UV %.1f",value)+" · \(WeatherFeel.uv(value))",WeatherTopBand.labelColor(WeatherTopBand.tone(isDay:hour.isDay,uv:hour.uvIndex,showUV:weather.showUV)),-CGFloat.greatestFiniteMagnitude)) }
                                if weather.showRain && (hour.precipitationProbability != nil || hour.precipitationInches != nil) {
                                    let chance = hour.precipitationProbability.map { "\(Int($0.rounded()))%" } ?? "—"
                                    let amount = hour.precipitationInches.map { String(format:"%.1f inches",$0) } ?? "—"
                                    values.append(("Rain \(chance) - \(amount)",blue,metricY(interpolated { $0.precipitationProbability } ?? 0,upper:100)))
                                }
                                if weather.showSky, let value = hour.cloudCover { values.append(("Cloud cover \(Int(value.rounded()))% - \(hour.cloudDescription)",.secondary,8+CGFloat(max(0,min(100,interpolated { $0.cloudCover } ?? value))/100)*baseline*0.35)) }
                                if weather.showWind, let value = hour.windSpeed {
                                    let gust = hour.windGusts.map { " - Gust \(Int($0.rounded())) mph" } ?? ""
                                    let direction = hour.windDirection.map { " - From \(WeatherHour.compass($0))" } ?? ""
                                    values.append(("Wind \(Int(value.rounded())) mph · \(WeatherFeel.wind(value,gust:hour.windGusts))"+gust+direction,WeatherStripPalette.wind,metricY(interpolated { $0.windSpeed } ?? value,upper:scale.windUpper)))
                                }
                                if weather.showHumidity, let value = hour.humidity {
                                    values.append(("Humidity \(Int(value.rounded()))% · \(WeatherFeel.humidity(value))",WeatherStripPalette.humidity,metricY(interpolated { $0.humidity } ?? value,upper:100)))
                                }
                                values = values.enumerated().sorted {
                                    $0.element.2 == $1.element.2 ? $0.offset < $1.offset : $0.element.2 < $1.element.2
                                }.map(\.element)
                                let rowHeight = min(AppTextSize.points(11),max(1,(baseline-4)/CGFloat(max(1,values.count))))
                                for (index,value) in values.enumerated() {
                                    let label = context.resolve(Text(value.0).font(.system(size:AppTextSize.points(8),weight:.medium)).foregroundColor(value.1))
                                    let measured = label.measure(in:CGSize(width:500,height:rowHeight))
                                    let arrow = value.0.hasPrefix("Wind ") ? hour.windFlowVector : nil
                                    let width = measured.width+6+(arrow == nil ? 0 : 12)
                                    let left = guideX+5
                                    let top = 2+CGFloat(index)*rowHeight
                                    let badge = CGRect(x:left,y:top,width:width,height:rowHeight-0.5)
                                    context.fill(Path(roundedRect:badge,cornerRadius:2),with:.color(Color(nsColor:.windowBackgroundColor).opacity(0.94)))
                                    context.draw(label,at:CGPoint(x:left+3,y:top+(rowHeight-measured.height)/2),anchor:.topLeading)
                                    if let arrow {
                                        let center = CGPoint(x:left+measured.width+9,y:top+rowHeight/2)
                                        let tip = CGPoint(x:center.x+arrow.x*3,y:center.y+arrow.y*3)
                                        var direction = Path()
                                        direction.move(to:CGPoint(x:center.x-arrow.x*3,y:center.y-arrow.y*3)); direction.addLine(to:tip)
                                        direction.move(to:CGPoint(x:tip.x-arrow.x*2-arrow.y*1.6,y:tip.y-arrow.y*2+arrow.x*1.6))
                                        direction.addLine(to:tip)
                                        direction.addLine(to:CGPoint(x:tip.x-arrow.x*2+arrow.y*1.6,y:tip.y-arrow.y*2-arrow.x*1.6))
                                        context.stroke(direction,with:.color(WeatherStripPalette.wind),style:StrokeStyle(lineWidth:0.9,lineCap:.round,lineJoin:.round))
                                    }
                                }
                            }
    }
    private func preview(_ layer: WeatherOverlay.GraphLayer, hovering: Bool) {
        if hovering { hoverCandidate = layer }
        else if hoverCandidate == layer { hoverCandidate = nil }
    }
    var body: some View {
        let showSky = weather.showSky || hoveredLayer == .sky
        let showTemperature = weather.showTemperature || hoveredLayer == .temperature
        let showUV = weather.showUV || hoveredLayer == .uv
        let showRain = weather.showRain || hoveredLayer == .rain
        let showWind = weather.showWind || hoveredLayer == .wind
        let showHumidity = weather.showHumidity || hoveredLayer == .humidity
        let emphasis = hoveredLayer
        let alpha: (WeatherOverlay.GraphLayer) -> Double = { layer in emphasis == nil || emphasis == layer ? 1 : 0.28 }
        let layers = [showSky,showTemperature,showUV,showRain,showWind,showHumidity].map { $0 ? "1" : "0" }.joined()+String(describing:emphasis)
        VStack(spacing:2) {
            if !hours.isEmpty {
                let temperatures = hours.compactMap(\.temperature)
                GeometryReader { geometry in
                    ZStack {
                    Canvas { context,size in
                        let baseline = max(1,size.height-18)
                        let hourWidth = size.width/24
                        func temperatureY(_ value: Double) -> CGFloat { 8+(1-scale.fraction(value))*max(1,baseline-16) }
                        let nightTint = scheme == .dark ? Color.black : Color(red:0.36,green:0.42,blue:0.53)
                        let nightStops = hours.map { hour in
                            Gradient.Stop(color:nightTint.opacity(hour.isDay ? 0 : 0.10),
                                          location:min(1,max(0,(x(hour.date,width:size.width)+hourWidth/2)/max(1,size.width))))
                        }
                        context.opacity = alpha(.sky)
                        context.fill(Path(CGRect(x:0,y:0,width:size.width,height:baseline)),
                                     with:.linearGradient(Gradient(stops:nightStops),startPoint:.zero,endPoint:CGPoint(x:size.width,y:0)))
                        for hour in hours {
                            let left = x(hour.date,width:size.width)
                            if showSky {
                                context.opacity = alpha(.sky)
                                let cloud = max(0,min(1,(hour.cloudCover ?? 0)/100))
                                if hour.cloudCover != nil {
                                    context.fill(Path(CGRect(x:left,y:0,width:hourWidth+0.5,height:8+CGFloat(cloud)*baseline*0.35)),with:.color(.gray.opacity(emphasis == .sky ? 0.48 : 0.36)))
                                }
                            }
                            context.opacity = alpha(.rain)
                            if showRain, let chance = hour.precipitationProbability {
                                let height = CGFloat(max(0,min(100,chance))/100)*baseline*0.55
                                context.fill(Path(CGRect(x:left,y:baseline-height,width:hourWidth+0.5,height:height)),with:.color(blue.opacity(emphasis == .rain ? 0.26 : 0.18)))
                            }
                            if showRain, let rain = hour.precipitation, rain > 0 {
                                let height = min(baseline*0.32,CGFloat(rain)*5+1)
                                context.fill(Path(CGRect(x:left+1,y:baseline-height,width:max(1,hourWidth-2),height:height)),with:.color(blue.opacity(0.48)))
                            }
                        }
                        var line = Path()
                        var previous: Date?
                        for hour in hours {
                            guard let temperature = hour.temperature else { previous = nil; continue }
                            let point = CGPoint(x:x(hour.date,width:size.width),y:temperatureY(temperature))
                            if let previous, hour.date.timeIntervalSince(previous) <= 5400 { line.addLine(to:point) }
                            else { line.move(to:point) }
                            previous = hour.date
                        }
                        let midnight = model.calendar.date(byAdding:.day,value:1,to:model.calendar.startOfDay(for:day))!
                        if let previous, midnight.timeIntervalSince(previous) <= 5400,
                           let next = weather.hour(at:midnight), let value = next.temperature {
                            line.addLine(to:CGPoint(x:size.width,y:temperatureY(value)))
                        }
                        context.opacity = alpha(.temperature)
                        if showTemperature { context.stroke(line,with:.color(purple.opacity(emphasis == .temperature ? 1 : 0.85)),lineWidth:emphasis == .temperature ? 1.8 : 1.2) }
                        var feelsLine = Path()
                        var previousFeels: Date?
                        for hour in hours {
                            guard let feels = hour.apparentTemperature else { previousFeels = nil; continue }
                            let point = CGPoint(x:x(hour.date,width:size.width),y:temperatureY(feels))
                            if let previousFeels, hour.date.timeIntervalSince(previousFeels) <= 5400 { feelsLine.addLine(to:point) }
                            else { feelsLine.move(to:point) }
                            previousFeels = hour.date
                        }
                        if let previousFeels, midnight.timeIntervalSince(previousFeels) <= 5400,
                           let next = weather.hour(at:midnight), let value = next.apparentTemperature {
                            feelsLine.addLine(to:CGPoint(x:size.width,y:temperatureY(value)))
                        }
                        if showTemperature { context.stroke(feelsLine,with:.color(WeatherStripPalette.feelsLikeTemperature.opacity(0.8)),style:StrokeStyle(lineWidth:emphasis == .temperature ? 1.6 : 1.1,dash:[4,2])) }
                        context.opacity = alpha(.wind)
                        if showWind {
                            drawMetricLine(context:context,size:size,baseline:baseline,value:{ $0.windSpeed },upper:scale.windUpper,color:WeatherStripPalette.wind,lineWidth:emphasis == .wind ? 1.5 : 0.9)
                            drawMetricLine(context:context,size:size,baseline:baseline,value:{ $0.windGusts },upper:scale.windUpper,color:WeatherStripPalette.windGust,dash:[4,2],lineWidth:emphasis == .wind ? 1.5 : 0.9)
                        }
                        context.opacity = alpha(.humidity)
                        if showHumidity {
                            drawMetricLine(context:context,size:size,baseline:baseline,value:{ $0.humidity },upper:100,color:WeatherStripPalette.humidity,dash:[1,3],lineWidth:emphasis == .humidity ? 1.6 : 1)
                        }
                        context.opacity = 1
                        if let hoverX, !model.trackingHorizontalScroll {
                            let guideX = min(size.width,max(0,hoverX))
                            var guide = Path()
                            guide.move(to:CGPoint(x:guideX,y:0)); guide.addLine(to:CGPoint(x:guideX,y:baseline))
                            context.stroke(guide,with:.color(Color.accentColor.opacity(0.7)),lineWidth:1)
                        }
                        for hour in [0,6,12,18] {
                            let label = [0:"12a",6:"6a",12:"12p",18:"6p"][hour]!
                            context.draw(Text(label).font(.system(size:AppTextSize.points(7))).foregroundColor(.secondary),at:CGPoint(x:min(size.width-8,max(8,size.width*CGFloat(hour)/24)),y:size.height-7))
                        }
                    }
                    // One warm band combines day/night and UV at the top.
                    // Its position clears the separate white resize band.
                    Canvas { context,size in
                        context.opacity = alpha(.uv)
                        let hourWidth = size.width/24
                        for hour in hours {
                            let tone = WeatherTopBand.tone(isDay:hour.isDay,uv:hour.uvIndex,showUV:showUV)
                            context.fill(Path(CGRect(x:x(hour.date,width:size.width),y:0,width:hourWidth+0.5,height:AppTextSize.points(7))),
                                         with:.color(WeatherTopBand.color(tone).opacity(hour.isDay ? 0.85 : 1)))
                        }
                    }.allowsHitTesting(false)
                        .accessibilityLabel("Daylight and UV band: slate blue at night, pale gold to orange as daytime UV increases")
                    }
                    .id(layers)
                    .transition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.14),value:layers)
                    TimelineView(.periodic(from:.now,by:30)) { timeline in
                        if model.calendar.isDate(day,inSameDayAs:timeline.date) {
                            let nowX = x(timeline.date,width:geometry.size.width)
                            Path { path in
                                path.move(to:CGPoint(x:nowX,y:0))
                                path.addLine(to:CGPoint(x:nowX,y:max(0,geometry.size.height-18)))
                            }.stroke(Color.red.opacity(0.8),lineWidth:1)
                                .allowsHitTesting(false)
                                .accessibilityLabel("Current time")
                        }
                    }.allowsHitTesting(false)
                    Canvas { context,_ in
                        drawHoverLabels(context:context,plotSize:geometry.size)
                    }.frame(width:geometry.size.width+500,height:geometry.size.height)
                        .allowsHitTesting(false)
                }.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point): hoverX = point.x
                        case .ended: hoverX = nil
                        }
                    }
                HStack(spacing:4) {
                    if let middle = hours.min(by:{ abs(model.minuteOfDay($0.date)-720) < abs(model.minuteOfDay($1.date)-720) }) {
                        Button { weather.selectGraphLayer(.sky,exclusively:NSApp.currentEvent?.modifierFlags.contains(.shift) == true) } label: {
                            Image(systemName:middle.symbol).symbolRenderingMode(.hierarchical).foregroundStyle(blue)
                        }.buttonStyle(.plain).opacity(weather.showSky ? 1 : 0.35)
                            .fontWeight(emphasis == .sky ? .semibold : .regular)
                            .scaleEffect(emphasis == .sky ? 1.03 : 1)
                            .animation(reduceMotion ? nil : .easeInOut(duration:0.14),value:emphasis)
                            .onHover { preview(.sky,hovering:$0) }
                            .compactHelp("Cloud cover",color:blue)
                            .accessibilityLabel("Sky shading").accessibilityValue(showSky ? "Shown" : "Hidden")
                    }
                    if let high = temperatures.max(), let low = temperatures.min() {
                        let range = WeatherTemperature.highLow(high:high,low:low)
                        Button { weather.selectGraphLayer(.temperature,exclusively:NSApp.currentEvent?.modifierFlags.contains(.shift) == true) } label: {
                            Text(range.celsius).foregroundColor(purple)
                                .minimumScaleFactor(0.65)
                        }.buttonStyle(.plain).opacity(weather.showTemperature ? 1 : 0.35)
                            .fontWeight(emphasis == .temperature ? .semibold : .regular)
                            .scaleEffect(emphasis == .temperature ? 1.03 : 1)
                            .animation(reduceMotion ? nil : .easeInOut(duration:0.14),value:emphasis)
                            .onHover { preview(.temperature,hovering:$0) }
                            .compactHelp("Temperature",color:purple)
                            .accessibilityLabel("Temperature lines").accessibilityValue(showTemperature ? "Shown" : "Hidden")
                    }
                    if let peakUV = hours.compactMap(\.uvIndex).max() {
                        Button { weather.selectGraphLayer(.uv,exclusively:NSApp.currentEvent?.modifierFlags.contains(.shift) == true) } label: {
                            Text("UV \(Int(peakUV.rounded()))").foregroundStyle(WeatherUVStyle.color(peakUV))
                        }.buttonStyle(.plain).opacity(weather.showUV ? 1 : 0.35)
                            .fontWeight(emphasis == .uv ? .semibold : .regular)
                            .scaleEffect(emphasis == .uv ? 1.03 : 1)
                            .animation(reduceMotion ? nil : .easeInOut(duration:0.14),value:emphasis)
                            .onHover { preview(.uv,hovering:$0) }
                            .compactHelp("UV index",color:WeatherUVStyle.color(peakUV))
                            .accessibilityLabel("UV ribbon").accessibilityValue(showUV ? "Shown" : "Hidden")
                    }
                    if let rain = hours.compactMap(\.precipitationProbability).max() {
                        Button { weather.selectGraphLayer(.rain,exclusively:NSApp.currentEvent?.modifierFlags.contains(.shift) == true) } label: {
                            HStack(spacing:2) { Image(systemName:"drop"); Text("\(Int(rain.rounded()))%") }.foregroundStyle(blue)
                        }.buttonStyle(.plain).opacity(weather.showRain ? 1 : 0.35)
                            .fontWeight(emphasis == .rain ? .semibold : .regular)
                            .scaleEffect(emphasis == .rain ? 1.03 : 1)
                            .animation(reduceMotion ? nil : .easeInOut(duration:0.14),value:emphasis)
                            .onHover { preview(.rain,hovering:$0) }
                            .compactHelp("Precipitation",color:blue)
                            .accessibilityLabel("Rain graph").accessibilityValue(showRain ? "Shown" : "Hidden")
                    }
                    if let humidity = hours.compactMap(\.humidity).max() {
                        Button { weather.selectGraphLayer(.humidity,exclusively:NSApp.currentEvent?.modifierFlags.contains(.shift) == true) } label: {
                            HStack(spacing:2) { Image(systemName:"humidity"); Text("\(Int(humidity.rounded()))%") }.foregroundStyle(WeatherStripPalette.humidity)
                        }.buttonStyle(.plain).opacity(weather.showHumidity ? 1 : 0.35)
                            .fontWeight(emphasis == .humidity ? .semibold : .regular)
                            .scaleEffect(emphasis == .humidity ? 1.03 : 1)
                            .animation(reduceMotion ? nil : .easeInOut(duration:0.14),value:emphasis)
                            .onHover { preview(.humidity,hovering:$0) }
                            .compactHelp("Humidity",color:WeatherStripPalette.humidity)
                            .accessibilityLabel("Humidity line").accessibilityValue(showHumidity ? "Shown" : "Hidden")
                    }
                    if let wind = hours.compactMap(\.windSpeed).max() {
                        Button { weather.selectGraphLayer(.wind,exclusively:NSApp.currentEvent?.modifierFlags.contains(.shift) == true) } label: {
                            Text("\(Int(wind.rounded()))mph").foregroundStyle(WeatherStripPalette.wind)
                        }.buttonStyle(.plain).opacity(weather.showWind ? 1 : 0.35)
                            .fontWeight(emphasis == .wind ? .semibold : .regular)
                            .scaleEffect(emphasis == .wind ? 1.03 : 1)
                            .animation(reduceMotion ? nil : .easeInOut(duration:0.14),value:emphasis)
                            .onHover { preview(.wind,hovering:$0) }
                            .compactHelp("Wind",color:WeatherStripPalette.wind)
                            .accessibilityLabel("Wind lines").accessibilityValue(showWind ? "Shown" : "Hidden")
                    }
                }.appFont(size:8).lineLimit(1).minimumScaleFactor(0.65).padding(.horizontal,5).padding(.leading,AppTextSize.points(12)).frame(maxWidth:.infinity,alignment:.center).frame(height:16)
                    .background(Color(nsColor:.textBackgroundColor))
            } else {
                Spacer()
                Text(weather.isLoading ? "Loading…" : "No forecast").appFont(size:9).foregroundStyle(.tertiary)
                Spacer()
            }
        }.onChange(of:day) { _,_ in hoverX = nil }
            // Clear the parent's opaque seven-point resize band. Otherwise
            // it would cover the band drawn at the plot's top.
            .padding(.top,7)
            .background(Color(nsColor:.textBackgroundColor))
            .zIndex(hoverX == nil ? 0 : 1)
    }
}

private struct WeatherLocatorGeometry: Decodable {
    var land: [[[Double]]]
    var borders: [[[Double]]]
    static let shared: Self? = {
        guard let url = Bundle.main.url(forResource:"WeatherLocator",withExtension:"json"),
              let data = try? Data(contentsOf:url) else { return nil }
        return try? JSONDecoder().decode(Self.self,from:data)
    }()
}
private struct WeatherLocatorMap: View {
    let coordinate: CLLocationCoordinate2D
    @State private var zoom: Double = 1
    var body: some View {
        Canvas { context,size in
            let dark = NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            let ocean = Color(nsColor:dark ? NSColor(calibratedWhite:0.17,alpha:1) : NSColor(calibratedRed:0.88,green:0.92,blue:0.93,alpha:1))
            let land = Color(nsColor:dark ? NSColor(calibratedWhite:0.24,alpha:1) : NSColor(calibratedWhite:0.96,alpha:1))
            context.fill(Path(CGRect(origin:.zero,size:size)),with:.color(ocean))
            guard let geometry = WeatherLocatorGeometry.shared else { return }
            let latitudeSpan = 8.0/zoom
            let longitudeSpan = latitudeSpan*Double(size.width/max(1,size.height))/max(0.2,cos(coordinate.latitude * .pi/180))
            func point(_ value:[Double]) -> CGPoint {
                CGPoint(x:(value[0]-coordinate.longitude)/longitudeSpan*Double(size.width)+Double(size.width)/2,
                        y:(coordinate.latitude-value[1])/latitudeSpan*Double(size.height)+Double(size.height)/2)
            }
            func path(_ ring:[[Double]],close:Bool) -> Path? {
                guard ring.count > 1 else { return nil }
                let latitudes = ring.map { $0[1] }, longitudes = ring.map { $0[0] }
                guard (latitudes.max() ?? -90) >= coordinate.latitude-latitudeSpan/2,
                      (latitudes.min() ?? 90) <= coordinate.latitude+latitudeSpan/2,
                      (longitudes.max() ?? -180) >= coordinate.longitude-longitudeSpan/2,
                      (longitudes.min() ?? 180) <= coordinate.longitude+longitudeSpan/2 else { return nil }
                var path = Path(); path.move(to:point(ring[0]))
                for value in ring.dropFirst() { path.addLine(to:point(value)) }
                if close { path.closeSubpath() }; return path
            }
            context.clip(to:Path(CGRect(origin:.zero,size:size)))
            for ring in geometry.land {
                if let outline = path(ring,close:true) {
                    context.fill(outline,with:.color(land))
                    context.stroke(outline,with:.color(.primary.opacity(0.17)),lineWidth:0.6)
                }
            }
            for line in geometry.borders {
                if let boundary = path(line,close:false) { context.stroke(boundary,with:.color(.primary.opacity(0.25)),lineWidth:0.7) }
            }
            let dot = CGRect(x:size.width/2-3,y:size.height/2-3,width:6,height:6)
            context.fill(Path(ellipseIn:dot.insetBy(dx:-1.5,dy:-1.5)),with:.color(land))
            context.fill(Path(ellipseIn:dot),with:.color(.primary.opacity(0.65)))
        }.overlay {
            WeatherMapZoomSurface(zoom:$zoom)
        }.accessibilityLabel("Regional locator with state boundaries. Scroll to zoom.")
        .appHelp("Scroll up to zoom in, down to zoom out")
    }
}

private struct WeatherMapZoomSurface: NSViewRepresentable {
    @Binding var zoom: Double
    func makeNSView(context:Context) -> ZoomView { let view = ZoomView(); view.update = { zoom = $0 }; return view }
    func updateNSView(_ view:ZoomView,context:Context) { view.zoom = zoom; view.update = { zoom = $0 } }
    final class ZoomView: NSView {
        var zoom: Double = 1
        var update: ((Double)->Void)?
        override func scrollWheel(with event:NSEvent) {
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.012 : 0.12)
            guard delta != 0 else { return }
            zoom = min(32,max(0.25,zoom*exp(delta)))
            update?(zoom)
        }
        override func magnify(with event:NSEvent) {
            zoom = min(32,max(0.25,zoom*(1+Double(event.magnification))))
            update?(zoom)
        }
    }
}
