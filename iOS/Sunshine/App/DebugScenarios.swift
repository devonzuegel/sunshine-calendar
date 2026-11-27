#if DEBUG
import EventKit
import SwiftUI

/// Debug-only launch hooks used to verify screens in the simulator, e.g.
/// `xcrun simctl launch booted <bundle id> -SunshineScenario bank -SunshineScrollHour 8`.
/// None of this is compiled into Release builds.
enum DebugScenario {
    static var name: String? { UserDefaults.standard.string(forKey: "SunshineScenario") }
    static var scrollHour: Double? {
        UserDefaults.standard.object(forKey: "SunshineScrollHour") != nil ? UserDefaults.standard.double(forKey: "SunshineScrollHour") : nil
    }

    @MainActor static func seedBankIfNeeded(_ store: CalendarStore) {
        // Like the app itself, only connected calendars may change the bank.
        store.bank.refresh() // launch reads the folder in the background; make sure it's loaded
        guard store.live, store.bank.tasks.isEmpty, let work = store.sources.first(where: { $0.writable }) else { return }
        let personal = store.sources.filter(\.writable).dropFirst().first ?? work
        let samples: [(String, Int, CalendarSource, String)] = [
            ("Write quarterly update", 90, work, "Outline wins, misses and next bets."),
            ("Review pull requests", 45, work, ""),
            ("Plan weekend hike", 30, personal, "Check trail conditions"),
            ("Call the dentist", 15, personal, "")
        ]
        for (title, minutes, source, notes) in samples {
            var task = BankTask(title: title, minutes: minutes, calendarID: source.id, calendarTitle: source.title, account: source.account, notes: notes)
            task.position = store.bank.appendPosition(in: BankCategory.uncategorizedID)
            try? store.bank.save(task)
        }
    }

    #if targetEnvironment(simulator)
    /// Seeds the simulator's own calendar database so EventKit paths can be exercised.
    @MainActor static func seedSimulatorCalendar(_ store: CalendarStore) {
        let flag = UserDefaults.standard.string(forKey: "SunshineSeedCalendar")?.uppercased()
        guard flag == "YES" || flag == "RESET" || flag == "1" || flag == "TRUE",
              EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        let ek = store.store
        guard let calendar = ek.defaultCalendarForNewEvents else { return }
        let cal = store.calendar
        let today = cal.startOfDay(for: Date())
        var existing = ek.events(matching: ek.predicateForEvents(withStart: cal.addingDays(-2, to: today), end: cal.addingDays(5, to: today), calendars: [calendar]))
        if UserDefaults.standard.string(forKey: "SunshineSeedCalendar") == "RESET" {
            for event in existing { try? ek.remove(event, span: .thisEvent, commit: false) }
            try? ek.commit()
            existing = []
        }
        guard existing.isEmpty else { return }
        let items: [(String, Int, Double, Double, String)] = [
            ("Standup", 0, 9.5, 10, ""), ("Design critique", 0, 11, 12.25, "Studio B"), ("Lunch", 0, 12.5, 13.5, "Ferry Building, San Francisco"),
            ("Focus block", 0, 14, 16, ""), ("Gym", 1, 7, 8, ""), ("Product review", 1, 10, 11.5, ""), ("Coffee with Lee", 1, 15, 15.5, "Blue Bottle Coffee"),
            ("Team dinner", 2, 18.5, 20.5, ""), ("Board prep", 3, 13, 15, "")
        ]
        for (title, day, from, to, location) in items {
            let event = EKEvent(eventStore: ek)
            event.calendar = calendar
            event.title = title
            event.startDate = cal.date(byAdding: .minute, value: Int(from * 60), to: cal.addingDays(day, to: today))!
            event.endDate = cal.date(byAdding: .minute, value: Int(to * 60), to: cal.addingDays(day, to: today))!
            if !location.isEmpty { event.location = location }
            try? ek.save(event, span: .thisEvent, commit: false)
        }
        let allDay = EKEvent(eventStore: ek)
        allDay.calendar = calendar; allDay.title = "Conference"; allDay.isAllDay = true
        allDay.startDate = cal.addingDays(1, to: today); allDay.endDate = cal.addingDays(2, to: today)
        try? ek.save(allDay, span: .thisEvent, commit: false)
        try? ek.commit()
        store.reload(rebuild: true)
    }
    #endif
}
#endif
