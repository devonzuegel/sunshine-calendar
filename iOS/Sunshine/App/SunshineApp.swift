import SwiftUI

@main struct SunshineApp: App {
    @StateObject private var store = CalendarStore()
    init() {
        // Restores a running Pomodoro and handles timer notifications at launch,
        // and mirrors it as a Live Activity on the Lock Screen.
        _ = FocusSession.shared
        FocusLiveActivityController.shared.start()
    }
    var body: some Scene {
        WindowGroup {
            RootView(store: store)
        }
        .commands { SunshineCommands(store: store) }
    }
}
