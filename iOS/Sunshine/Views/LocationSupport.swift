import MapKit
import SwiftUI

// Ported from the Mac app's LocationAutocomplete.swift / EventLocationMap.swift.

enum LocationDirections {
    static func webURL(for location: String) -> URL? {
        let text = location.trimmed
        let value = text.lowercased().hasPrefix("www.") ? "https://" + text : text
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
        return url
    }
    static func googleMapsURL(for location: String) -> URL? {
        let destination = location.trimmed
        guard !destination.isEmpty, webURL(for: destination) == nil else { return nil }
        var url = URLComponents(string: "https://www.google.com/maps/dir/")!
        url.queryItems = [URLQueryItem(name: "api", value: "1"), URLQueryItem(name: "destination", value: destination)]
        return url.url
    }
    static func appleMapsURL(for location: String) -> URL? {
        let destination = location.trimmed
        guard !destination.isEmpty, webURL(for: destination) == nil else { return nil }
        var url = URLComponents(string: "https://maps.apple.com/")!
        url.queryItems = [URLQueryItem(name: "daddr", value: destination)]
        return url.url
    }
    /// Like the Mac app, only street-address-like text (with a number) gets an automatic
    /// map; vague places such as "Studio B" could otherwise match an unrelated business.
    static func isAddress(_ location: String) -> Bool {
        let text = location.trimmed
        return text.count >= 6 && text.rangeOfCharacter(from: .decimalDigits) != nil && LocationSuggestion.searchable(text) && webURL(for: text) == nil
    }
    static func isPlace(_ location: String) -> Bool {
        let text = location.trimmed
        return text.count >= 3 && LocationSuggestion.searchable(text) && webURL(for: text) == nil
    }
}

struct LocationSuggestion: Identifiable, Equatable {
    let title: String
    let subtitle: String
    var id: String { title + "\n" + subtitle }
    var location: String {
        let title = title.trimmed, subtitle = subtitle.trimmed
        guard !subtitle.isEmpty, subtitle.caseInsensitiveCompare(title) != .orderedSame else { return title }
        return title.isEmpty ? subtitle : title + ", " + subtitle
    }
    static func searchable(_ query: String) -> Bool {
        let value = query.trimmed
        return value.count >= 2 && !value.contains("://") && !value.lowercased().hasPrefix("www.") && !value.contains("@")
    }
}

@MainActor final class LocationAutocomplete: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published private(set) var suggestions: [LocationSuggestion] = []
    private let completer = MKLocalSearchCompleter()
    private var pending: DispatchWorkItem?
    private var query = ""
    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }
    func update(_ text: String, near coordinate: SunCoordinate?) {
        pending?.cancel(); completer.cancel()
        query = text.trimmed
        suggestions = []
        guard LocationSuggestion.searchable(query) else { return }
        if let coordinate {
            completer.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude), latitudinalMeters: 80_000, longitudinalMeters: 80_000)
        }
        let expected = query
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.query == expected else { return }
            self.completer.queryFragment = expected
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
    func clear() { pending?.cancel(); completer.cancel(); query = ""; suggestions = [] }
    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results.map { LocationSuggestion(title: $0.title, subtitle: $0.subtitle) }
        Task { @MainActor in
            guard !self.query.isEmpty else { return }
            var seen = Set<String>()
            self.suggestions = Array(results.filter { seen.insert($0.id).inserted }.prefix(5))
        }
    }
    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.suggestions = [] }
    }
}

/// Resolves a location string to a map item for the editor's map preview.
@MainActor final class LocationResolver: ObservableObject {
    @Published private(set) var item: MKMapItem?
    private var task: Task<Void, Never>?
    private var resolved = ""
    private static var cache: [String: MKMapItem] = [:]
    func resolve(_ location: String, near coordinate: SunCoordinate?, allowPlaces: Bool = false) {
        let text = location.trimmed
        guard text + "\(allowPlaces)" != resolved else { return }
        resolved = text + "\(allowPlaces)"
        task?.cancel()
        guard LocationDirections.isAddress(text) || (allowPlaces && LocationDirections.isPlace(text)) else { item = nil; return }
        if let cached = Self.cache[text.lowercased()] { item = cached; return }
        task = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.resultTypes = [.address, .pointOfInterest]
            if let coordinate {
                request.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude), latitudinalMeters: 50_000, longitudinalMeters: 50_000)
            }
            let response = try? await MKLocalSearch(request: request).start()
            guard !Task.isCancelled else { return }
            let found = response?.mapItems.first
            if let found { Self.cache[text.lowercased()] = found }
            item = found
        }
    }
}

struct LocationMapPreview: View {
    let item: MKMapItem
    let location: String
    var body: some View {
        let coordinate = item.placemark.coordinate
        VStack(spacing: 0) {
            Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 900, longitudinalMeters: 900)), interactionModes: []) {
                Marker(item.name ?? location, coordinate: coordinate).tint(Color.sunshine)
            }
            .frame(height: 140)
            .allowsHitTesting(false)
            HStack(spacing: 10) {
                Button {
                    item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
                } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }
                Spacer()
                if let google = LocationDirections.googleMapsURL(for: location) {
                    Link(destination: google) { Label("Google Maps", systemImage: "map") }
                }
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
