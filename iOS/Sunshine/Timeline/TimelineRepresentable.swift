import SwiftUI
import UIKit

struct TimelineRepresentable: UIViewRepresentable {
    @ObservedObject var store: CalendarStore
    @ObservedObject var weather: WeatherOverlay
    @ObservedObject var daylight: DaylightLocation
    @ObservedObject var textSize = AppTextSize.shared
    var placement: TimelinePlacement?
    var scrollToken: Int
    var actions: TimelineActions

    final class Coordinator { var scrollToken = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TimelineContainerView {
        let view = TimelineContainerView()
        view.actions = actions
        view.update(store: store, placement: placement)
        context.coordinator.scrollToken = scrollToken
        return view
    }

    func updateUIView(_ view: TimelineContainerView, context: Context) {
        view.actions = actions
        view.update(store: store, placement: placement)
        if context.coordinator.scrollToken != scrollToken {
            context.coordinator.scrollToken = scrollToken
            DispatchQueue.main.async { view.scrollToTimeOfInterest(animated: true) }
        }
    }
}
