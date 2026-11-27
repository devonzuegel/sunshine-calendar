#if DEBUG
import SwiftUI
import WidgetKit

/// Debug-only preview of the widget and Live Activity designs at their real sizes,
/// rendered with the same views the widget extension uses.
struct WidgetGallery: View {
    var body: some View {
        let snapshot = AgendaLoader.sample(at: Calendar.current.date(bySettingHour: 11, minute: 40, second: 0, of: Date()) ?? Date())
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 16) {
                    tile(snapshot, .systemSmall, width: 164, height: 164)
                    VStack(spacing: 10) {
                        accessory(snapshot, .accessoryCircular, width: 72, height: 72)
                        accessory(snapshot, .accessoryInline, width: 160, height: 24)
                    }
                }
                tile(snapshot, .systemMedium, width: 350, height: 164)
                accessory(snapshot, .accessoryRectangular, width: 170, height: 72)
                tile(snapshot, .systemLarge, width: 350, height: 360)
                FocusLockScreenView(state: .init(mode: "focus", title: "Focus", endDate: Date().addingTimeInterval(18 * 60 + 42), remaining: 25 * 60, duration: 25 * 60, sound: "Bubbling mountain stream"))
                    .background(Color(red: 1, green: 0.985, blue: 0.955), in: RoundedRectangle(cornerRadius: 22))
                    .frame(width: 360)
            }
            .padding(16)
        }
        .background(LinearGradient(colors: [Color(red: 0.55, green: 0.7, blue: 0.95), Color(red: 0.95, green: 0.7, blue: 0.55)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }
    private func tile(_ snapshot: AgendaSnapshot, _ family: WidgetFamily, width: CGFloat, height: CGFloat) -> some View {
        AgendaWidgetView(snapshot: snapshot, family: family)
            .padding(16)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.12, alpha: 1) : UIColor(red: 0.995, green: 0.985, blue: 0.965, alpha: 1) }), in: RoundedRectangle(cornerRadius: 22))
    }
    private func accessory(_ snapshot: AgendaSnapshot, _ family: WidgetFamily, width: CGFloat, height: CGFloat) -> some View {
        AgendaWidgetView(snapshot: snapshot, family: family)
            .frame(width: width, height: height)
            .foregroundStyle(.white)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }
}
#endif
