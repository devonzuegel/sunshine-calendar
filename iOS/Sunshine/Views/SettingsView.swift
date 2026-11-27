import MapKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: CalendarStore
    @ObservedObject private var textSize = AppTextSize.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Calendar") {
                    NavigationLink { TimeZoneSettings(store: store) } label: {
                        LabeledContent { Text(TimeZoneCatalog.name(store.primaryTimeZoneID)).lineLimit(1) } label: { Label("Time Zones", systemImage: "globe") }
                    }
                    NavigationLink { DaylightSettings(daylight: store.daylight) } label: {
                        LabeledContent { Text(store.daylight.enabled ? "On" : "Off") } label: { Label("Daylight Shading", systemImage: "sun.horizon") }
                    }
                    NavigationLink { WeatherSettings(store: store, weather: store.weather) } label: {
                        LabeledContent { Text(store.weather.enabled ? "On" : "Off") } label: { Label("Weather", systemImage: "cloud.sun") }
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Text Size", systemImage: "textformat.size")
                            Spacer()
                            Text("\(Int((textSize.scale * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: $textSize.scale, in: AppTextSize.minimum...AppTextSize.maximum, step: 0.1) {
                            Text("Text size")
                        } minimumValueLabel: { Image(systemName: "textformat.size.smaller") } maximumValueLabel: { Image(systemName: "textformat.size.larger") }
                    }
                } footer: { Text("Scales text on the calendar grid. Pinch the grid to change the hour height.") }
                Section("Event Bank") {
                    NavigationLink { BankFolderSettings(bank: store.bank) } label: {
                        LabeledContent { Text(store.bank.linkedFolderName ?? "This iPhone").lineLimit(1) } label: { Label("Bank Folder", systemImage: "folder") }
                    }
                }
                Section("Integrations") {
                    NotionSettingsLink()
                }
                Section {
                    NavigationLink { TipsView() } label: { Label("Gestures & Tips", systemImage: "hand.tap") }
                    NavigationLink { AboutView() } label: { Label("About & Privacy", systemImage: "info.circle") }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
    }
}

// MARK: - Time zones

struct TimeZoneSettings: View {
    @ObservedObject var store: CalendarStore
    @State private var choosing: Int? // -1 primary, 0/1 comparison slots
    var body: some View {
        List {
            Section {
                zoneRow(title: "Primary · calendar times", id: store.primaryTimeZoneID, slot: -1)
            } footer: { Text("The primary zone controls the calendar’s times and day boundaries.") }
            Section {
                ForEach(0..<2, id: \.self) { slot in
                    let id = slot < store.comparisonTimeZones.count ? store.comparisonTimeZones[slot] : nil
                    if let id {
                        zoneRow(title: "Comparison \(slot + 1)", id: id, slot: slot)
                            .swipeActions {
                                Button("Remove", role: .destructive) { store.setComparisonZone(nil, at: slot) }
                                Button(store.hiddenComparisonTimeZones.contains(id) ? "Show" : "Hide") { store.toggleComparisonVisibility(id) }.tint(.gray)
                            }
                    } else if slot == store.comparisonTimeZones.count {
                        Button { choosing = slot } label: { Label("Add a comparison time zone", systemImage: "plus.circle") }
                    }
                }
            } header: { Text("Comparison ribbons") } footer: {
                Text("Comparison zones appear as extra time ribbons beside the grid, each shaded with that city’s daylight. Swipe a row to hide or remove it.")
            }
            Section {
                ForEach(TimeZoneCatalog.favorites, id: \.self) { id in
                    Button {
                        if store.comparisonTimeZones.contains(id) || id == store.primaryTimeZoneID { return }
                        store.setComparisonZone(id, at: min(1, store.comparisonTimeZones.count))
                    } label: {
                        HStack {
                            Text(TimeZoneCatalog.name(id)).foregroundStyle(.primary)
                            Spacer()
                            if id == store.primaryTimeZoneID { Text("Primary").foregroundStyle(.secondary) }
                            else if store.comparisonTimeZones.contains(id) { Image(systemName: "checkmark").foregroundStyle(Color.sunshine) }
                        }
                    }
                    .buttonStyle(.row)
                    .swipeActions { Button("Make Primary") { store.setPrimaryTimeZone(id) }.tint(.orange) }
                }
            } header: { Text("Quick picks") } footer: {
                Text("Tap to add a comparison ribbon. Swipe left on a city to make it the primary zone.")
            }
            if store.primaryTimeZoneID != TimeZone.current.identifier {
                Section {
                    Button("Use This iPhone’s Time Zone (\(TimeZoneCatalog.name(TimeZone.current.identifier)))") { store.setPrimaryTimeZone(TimeZone.current.identifier) }
                }
            }
        }
        .navigationTitle("Time Zones")
        .sheet(item: Binding(get: { choosing.map { ChoosingSlot(slot: $0) } }, set: { choosing = $0?.slot })) { choice in
            NavigationStack {
                TimeZonePickerList(current: choice.slot == -1 ? store.primaryTimeZoneID : (choice.slot < store.comparisonTimeZones.count ? store.comparisonTimeZones[choice.slot] : nil), allowsFloating: false, excluded: choice.slot == -1 ? nil : store.primaryTimeZoneID) { id in
                    if choice.slot == -1 { store.setPrimaryTimeZone(id) } else { store.setComparisonZone(id, at: choice.slot) }
                    choosing = nil
                }
                .navigationTitle(choice.slot == -1 ? "Primary Time Zone" : "Comparison Time Zone")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = nil } } }
            }
        }
    }
    private struct ChoosingSlot: Identifiable { let slot: Int; var id: Int { slot } }
    private func zoneRow(title: String, id: String, slot: Int) -> some View {
        Button { choosing = slot } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Text(TimeZoneCatalog.name(id)).foregroundStyle(store.hiddenComparisonTimeZones.contains(id) ? .secondary : .primary)
                }
                Spacer()
                if let zone = TimeZone(identifier: id) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(CalendarDateFormatting.clock(Date(), timeZone: zone)).monospacedDigit()
                        Text(TimeZoneCatalog.offsetLabel(zone)).font(.caption2).foregroundStyle(.tertiary)
                    }.foregroundStyle(.secondary)
                }
                if store.hiddenComparisonTimeZones.contains(id) { Image(systemName: "eye.slash").foregroundStyle(.tertiary) }
            }
        }
        .buttonStyle(.row)
    }
}

struct TimeZonePickerList: View {
    let current: String?
    var allowsFloating = false
    var excluded: String?
    var onChoose: (String) -> Void
    @State private var query = ""
    @State private var showingMap = false
    var body: some View {
        VStack(spacing: 0) {
            Picker("Browse", selection: $showingMap) {
                Text("List").tag(false)
                Text("Map").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.vertical, 8)
            if showingMap {
                TimeZoneMapPicker(current: current, excluded: excluded, onChoose: onChoose)
            } else {
                list
            }
        }
    }
    private var results: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers.sorted()
        guard !query.isEmpty else { return all }
        return all.filter { TimeZoneCatalog.name($0).localizedCaseInsensitiveContains(query) || $0.localizedCaseInsensitiveContains(query) || (TimeZone(identifier: $0)?.abbreviation()?.localizedCaseInsensitiveContains(query) ?? false) }
    }
    private var list: some View {
        List {
            if query.isEmpty {
                Section("Suggested") {
                    if allowsFloating { row("", name: "Floating (local time)") }
                    row(TimeZone.current.identifier, name: TimeZoneCatalog.name(TimeZone.current.identifier) + " · This iPhone")
                    ForEach(TimeZoneCatalog.favorites.filter { $0 != TimeZone.current.identifier }, id: \.self) { row($0) }
                }
            }
            Section(query.isEmpty ? "All time zones" : "Results") {
                ForEach(results, id: \.self) { row($0) }
            }
        }
        .searchable(text: $query, prompt: "City, region, or abbreviation")
    }
    private func row(_ id: String, name: String? = nil) -> some View {
        Button { onChoose(id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name ?? TimeZoneCatalog.name(id)).foregroundStyle(id == excluded ? .secondary : .primary)
                    if !id.isEmpty { Text(id.replacingOccurrences(of: "_", with: " ")).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if let zone = TimeZone(identifier: id) { Text(TimeZoneCatalog.offsetLabel(zone)).font(.caption).foregroundStyle(.tertiary) }
                if id == current { Image(systemName: "checkmark").foregroundStyle(Color.sunshine) }
            }
        }
        .buttonStyle(.row)
        .disabled(id == excluded)
    }
}

/// Map of time zone reference cities, like the Mac app's chooser. Dots are
/// reference cities from the IANA database, not zone boundaries.
struct TimeZoneMapPicker: View {
    let current: String?
    var excluded: String?
    var onChoose: (String) -> Void
    @State private var selected: String?
    @State private var position: MapCameraPosition = .automatic
    var body: some View {
        ZStack(alignment: .bottom) {
            Map(position: $position, selection: $selected) {
                ForEach(TimeZoneCatalog.places.filter { $0.id != excluded }) { place in
                    Annotation(place.name, coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude), anchor: .center) {
                        Circle()
                            .fill(place.id == (selected ?? current) ? Color.sunshine : Color.secondary.opacity(0.7))
                            .frame(width: place.id == (selected ?? current) ? 14 : 8, height: place.id == (selected ?? current) ? 14 : 8)
                            .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    }
                    .annotationTitles(place.id == (selected ?? current) ? .visible : .hidden)
                    .tag(place.id)
                }
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            if let id = selected ?? current, let zone = TimeZone(identifier: id) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TimeZoneCatalog.name(id)).font(.headline)
                        Text(TimeZoneCatalog.offsetLabel(zone) + " · " + CalendarDateFormatting.clock(Date(), timeZone: zone)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Use") { onChoose(id) }.buttonStyle(.borderedProminent).disabled(selected == nil)
                }
                .padding(14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(12)
            }
        }
        .onAppear {
            if let current, let place = TimeZoneCatalog.places.first(where: { $0.id == current }) {
                position = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude), span: MKCoordinateSpan(latitudeDelta: 60, longitudeDelta: 80)))
            }
        }
    }
}

// MARK: - Daylight

struct DaylightSettings: View {
    @ObservedObject var daylight: DaylightLocation
    var body: some View {
        List {
            Section {
                Toggle("Shade nighttime hours", isOn: $daylight.enabled)
                Picker("Twilight gradient", selection: $daylight.twilightMode) {
                    ForEach(TwilightMode.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Time ribbons darken smoothly from sunset through twilight, using NOAA solar equations calculated on this iPhone. Comparison ribbons use each zone’s reference city.")
            }
            Section {
                Text(daylight.status).foregroundStyle(.secondary)
                Button("Refresh Location") { daylight.refresh() }
            }
        }
        .navigationTitle("Daylight")
    }
}

// MARK: - Weather

struct WeatherSettings: View {
    @ObservedObject var store: CalendarStore
    @ObservedObject var weather: WeatherOverlay
    @State private var query = ""
    @State private var results: [WeatherPlace] = []
    @State private var searching = false
    var body: some View {
        List {
            Section {
                Toggle("Weather on the grid", isOn: $weather.enabled)
                Toggle("Daily forecast in day headings", isOn: $weather.showDailyStrip)
            } footer: { Text("Hourly sky and rain tints, wind, UV and temperatures beside your events. Celsius first, Fahrenheit alongside.") }
            Section("Layers") {
                Toggle("Sun & clouds", isOn: $weather.showSky)
                Toggle("Rain & snow", isOn: $weather.showRain)
                Toggle("Wind", isOn: $weather.showWind)
                Toggle("Temperature", isOn: $weather.showTemperature)
            }
            Section("Location") {
                Button { weather.chooseLocation(nil); store.daylight.refresh() } label: {
                    HStack {
                        Label("My current location", systemImage: "location")
                        Spacer()
                        if weather.selectedLocation == nil { Image(systemName: "checkmark").foregroundStyle(Color.sunshine) }
                    }
                }
                .buttonStyle(.row)
                ForEach(WeatherPlace.prioritized([store.primaryTimeZoneID] + store.comparisonTimeZones)) { place in placeRow(place) }
                HStack {
                    TextField("Search a city", text: $query).onSubmit(search).submitLabel(.search)
                    if searching { ProgressView() }
                }
                ForEach(results) { placeRow($0) }
            }
            Section {
                Text(weather.status).foregroundStyle(.secondary)
                Button("Refresh Weather") { weather.load(force: true) }.disabled(!weather.needsData)
                Link("Weather data: Open-Meteo", destination: URL(string: "https://open-meteo.com/")!)
            } footer: { Text("Only forecast coordinates are sent to the weather service. No calendar data leaves your iPhone.") }
        }
        .navigationTitle("Weather")
    }
    private func placeRow(_ place: WeatherPlace) -> some View {
        Button { weather.chooseLocation(place) } label: {
            HStack {
                Label(place.name, systemImage: "mappin.circle").foregroundStyle(.primary)
                Spacer()
                if weather.selectedLocation?.id == place.id { Image(systemName: "checkmark").foregroundStyle(Color.sunshine) }
            }
        }
        .buttonStyle(.row)
    }
    private func search() {
        let text = query.trimmed
        guard !text.isEmpty else { return }
        searching = true
        Task {
            let places = (try? await CLGeocoderShim.geocode(text)) ?? []
            results = places
            searching = false
        }
    }
}

import CoreLocation
enum CLGeocoderShim {
    static func geocode(_ text: String) async throws -> [WeatherPlace] {
        let placemarks = try await CLGeocoder().geocodeAddressString(text)
        return placemarks.compactMap { place in
            guard let coordinate = place.location?.coordinate else { return nil }
            let name = [place.locality ?? place.name, place.administrativeArea, place.country].compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
            return WeatherPlace(id: "place:\(coordinate.latitude),\(coordinate.longitude)", name: name, latitude: coordinate.latitude, longitude: coordinate.longitude, timeZoneID: place.timeZone?.identifier)
        }
    }
}

// MARK: - Bank folder

struct BankFolderSettings: View {
    @ObservedObject var bank: EventBankStore
    @State private var picking = false
    @State private var error: String?
    var body: some View {
        List {
            Section {
                LabeledContent("Current", value: bank.linkedFolderName.map { "“\($0)”" } ?? "On this iPhone")
                Text(bank.storageStatus).font(.footnote).foregroundStyle(.secondary)
                if let problem = bank.syncProblem { Text(problem).font(.footnote).foregroundStyle(.orange) }
            }
            Section {
                Button { picking = true } label: { Label(bank.isLinkedToSharedFolder ? "Choose a Different Folder…" : "Link a Shared Folder…", systemImage: "folder.badge.plus") }
                if bank.isLinkedToSharedFolder {
                    Button("Stop Using Linked Folder", role: .destructive) { bank.unlinkFolder() }
                }
                Button("Refresh Now") { bank.refresh() }
            } footer: {
                Text("To share your bank with the Mac app, choose the same “Event Bank” folder in the Files picker — for example Google Drive › My Drive › Calendar Studio › Event Bank, or a folder in iCloud Drive. Tasks already on this iPhone are merged into the folder. Every change is a separate file, so edits from different devices merge safely.")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("Bank Folder")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                do { try bank.linkFolder(url); error = nil } catch { self.error = "Couldn’t use that folder. \(error.localizedDescription)" }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}

struct TipsView: View {
    private let tips: [(String, String, String)] = [
        ("hand.tap", "Tap an empty time", "A “New event” card appears; tap it to create an event there."),
        ("hand.draw", "Touch, hold and drag on empty time", "Creates an event with the duration you drag."),
        ("arrow.up.and.down.and.arrow.left.and.right", "Touch and hold an event", "Lifts it: drag to a new time or day. Snaps to 15 minutes, or 5 when zoomed in."),
        ("arrow.up.and.down", "Drag the round handles", "On a lifted (selected) event, resize its start or end."),
        ("arrow.left.and.right", "Swipe sideways", "Move through days; the grid settles on day boundaries."),
        ("plus.magnifyingglass", "Pinch", "Change the hour height. The choice is remembered."),
        ("calendar", "Tap a day heading", "Opens that day. Tap the forecast under it for hourly weather."),
        ("globe", "Tap the zone labels above the hours", "Change the primary time zone and comparison ribbons."),
        ("arrow.uturn.backward", "Undo", "Every change shows a toast with Undo for a few seconds."),
        ("tray.full", "Event Bank", "Keep unscheduled tasks; Schedule places one on the grid, To Bank takes an event off it."),
        ("magnifyingglass", "Search & Quick Add", "Type “Lunch tomorrow 1pm”, “next friday”, or part of an event title."),
        ("keyboard", "Keyboard (iPad)", "⌘N new, ⌘T today, ⌘K search, ⌘← ⌘→ previous/next, ⌘1–⌘7 day counts, ⇧⌘M month, ⇧⌘Y year.")
    ]
    var body: some View {
        List(tips, id: \.1) { tip in
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tip.1).font(.subheadline.weight(.semibold))
                    Text(tip.2).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: { Image(systemName: tip.0).foregroundStyle(Color.sunshine) }
            .padding(.vertical, 3)
        }
        .navigationTitle("Gestures & Tips")
    }
}

struct AboutView: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "sun.max.fill").font(.system(size: 44)).foregroundStyle(Color.sunshine)
                    Text("Sunshine Calendar").font(.title2.bold())
                    Text("For iPhone · \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            Section("Privacy") {
                Text("Calendar events are read and written through iOS Calendar (EventKit), using the accounts configured on this iPhone. Sunshine has no server.")
                Text("Weather sends only forecast coordinates to Open-Meteo. Place search and maps use Apple’s services. Notion is contacted only for pages you link, with a token stored in your iPhone’s Keychain.")
                Text("Event Bank tasks are stored on this iPhone or in the folder you link.")
            }.font(.subheadline)
            Section("Credits") {
                Text("Daylight: NOAA solar equations. Weather: Open-Meteo. Time zone reference cities: IANA tz database. Focus sounds: public domain and CC0 recordings (see FocusAudio/Attribution.txt).").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("About")
    }
}
