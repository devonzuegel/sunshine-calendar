import SwiftUI
import AppKit
import MapKit

struct EventLocationMapImage {
    let image: NSImage
    let pin: CGPoint
}
@MainActor enum EventLocationMaps {
    private final class Cached: NSObject {
        let value: EventLocationMapImage
        init(_ value: EventLocationMapImage) { self.value = value }
    }
    private static let cache = NSCache<NSString,Cached>()
    static func isAddress(_ location: String) -> Bool {
        let text = location.trimmingCharacters(in:.whitespacesAndNewlines)
        return text.count >= 6 && text.rangeOfCharacter(from:.decimalDigits) != nil &&
            LocationSuggestion.searchable(text) && LocationDirections.url(for:text) != nil
    }
    static func image(for location: String, near coordinate: SunCoordinate?, dark: Bool) async throws -> EventLocationMapImage? {
        guard isAddress(location) else { return nil }
        let normalized = location.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        let latitude = coordinate?.latitude ?? 0
        let longitude = coordinate?.longitude ?? 0
        let key = "\(normalized)|\(dark)|\(latitude),\(longitude)" as NSString
        if let cached = cache.object(forKey:key) { return cached.value }
        let request = MKLocalSearch.Request(); request.naturalLanguageQuery = location; request.resultTypes = [.address,.pointOfInterest]
        if let coordinate {
            request.region = MKCoordinateRegion(center:CLLocationCoordinate2D(latitude:coordinate.latitude,longitude:coordinate.longitude),latitudinalMeters:50000,longitudinalMeters:50000)
        }
        let search = MKLocalSearch(request:request)
        let response = try await withTaskCancellationHandler(operation:{ try await search.start() },onCancel:{ search.cancel() })
        try Task.checkCancellation()
        guard let item = response.mapItems.first, item.placemark.thoroughfare != nil else { return nil }
        let center = item.placemark.coordinate
        let options = MKMapSnapshotter.Options()
        options.size = NSSize(width:720,height:220)
        options.region = MKCoordinateRegion(center:center,latitudinalMeters:650,longitudinalMeters:1800)
        options.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        options.pointOfInterestFilter = .excludingAll
        let snapshotter = MKMapSnapshotter(options:options)
        let snapshot = try await withTaskCancellationHandler(operation:{ try await snapshotter.start() },onCancel:{ snapshotter.cancel() })
        try Task.checkCancellation()
        let point = snapshot.point(for:center)
        let result = EventLocationMapImage(image:snapshot.image,pin:CGPoint(x:point.x/options.size.width,y:point.y/options.size.height))
        cache.countLimit = 48; cache.setObject(Cached(result),forKey:key)
        return result
    }
}

struct EventLocationMap: View {
    let location: String
    let coordinate: SunCoordinate?
    @Environment(\.colorScheme) private var scheme
    @State private var preview: EventLocationMapImage?
    var body: some View {
        VStack(spacing:0) {
            if let preview, let directions = LocationDirections.url(for:location) {
                Button { NSWorkspace.shared.open(directions) } label: {
                    Image(nsImage:preview.image).resizable().aspectRatio(720.0/220,contentMode:.fit)
                        .overlay {
                            GeometryReader { geometry in
                                Image(systemName:"mappin.circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white,.red).font(.system(size:24))
                                    .shadow(color:.black.opacity(0.2),radius:2,y:1)
                                    .position(x:geometry.size.width*preview.pin.x,y:geometry.size.height*preview.pin.y-11)
                            }.allowsHitTesting(false)
                        }
                        .clipShape(RoundedRectangle(cornerRadius:7))
                        .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(Color.primary.opacity(0.08),lineWidth:0.5))
                        .contentShape(RoundedRectangle(cornerRadius:7))
                }.buttonStyle(.plain).accessibilityLabel("Map of "+location+". Open directions in Google Maps.")
                    .appHelp("Open directions in Google Maps")
            }
        }.task(id:location+"|"+String(scheme == .dark)) {
            preview = nil
            guard EventLocationMaps.isAddress(location) else { return }
            do {
                try await Task.sleep(nanoseconds:450_000_000)
                let image = try await EventLocationMaps.image(for:location,near:coordinate,dark:scheme == .dark)
                guard !Task.isCancelled else { return }
                preview = image
            } catch { /* An unavailable map never blocks editing or adds an error panel. */ }
        }
    }
}
