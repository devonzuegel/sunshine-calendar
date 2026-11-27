import SwiftUI

extension Notification.Name {
    /// UI-level commands from the menu bar / keyboard, handled by RootView.
    static let sunshineCommand = Notification.Name("SunshineCommand")
}

/// Hardware-keyboard shortcuts and iPad menu-bar commands, echoing the Mac app's.
struct SunshineCommands: Commands {
    @ObservedObject var store: CalendarStore
    private func post(_ command: String) { NotificationCenter.default.post(name: .sunshineCommand, object: command) }
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Event") { post("new") }.keyboardShortcut("n")
        }
        CommandMenu("Calendar") {
            Button("Search & Quick Add") { post("search") }.keyboardShortcut("k")
            Button("Today") { post("today") }.keyboardShortcut("t")
            Button("Previous") { store.navigate(-1) }.keyboardShortcut(.leftArrow)
            Button("Next") { store.navigate(1) }.keyboardShortcut(.rightArrow)
            Button("Refresh") { store.reload(rebuild: true) }.keyboardShortcut("r")
            Divider()
            ForEach(1...7, id: \.self) { count in
                Button(count == 1 ? "Day" : (count == 7 ? "Week" : "\(count) Days")) { store.setView(.timeline(days: count)) }
                    .keyboardShortcut(KeyEquivalent(Character(String(count))))
            }
            Button("Month") { store.setView(.month) }.keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Year") { store.setView(.year) }.keyboardShortcut("y", modifiers: [.command, .shift])
        }
    }
}
