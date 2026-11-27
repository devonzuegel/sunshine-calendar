import UIKit

struct TimelineMetrics: Equatable {
    var hourHeight: CGFloat
    var zoneCount: Int
    var topPadding: CGFloat = 10
    var bottomPadding: CGFloat = 24
    var primaryColumnWidth: CGFloat = 42
    var comparisonColumnWidth: CGFloat = 34
    var ribbonGap: CGFloat = 3
    var weatherRailWidth: CGFloat = 0

    static let minimumHourHeight: CGFloat = 34
    static let maximumHourHeight: CGFloat = 160
    static var savedHourHeight: CGFloat {
        let value = UserDefaults.standard.double(forKey: "timelineHourHeight")
        return value == 0 ? 58 : min(maximumHourHeight, max(minimumHourHeight, CGFloat(value)))
    }

    var gutterWidth: CGFloat { columnX(zoneCount) + ribbonGap }
    var contentHeight: CGFloat { topPadding + 24 * hourHeight + bottomPadding }
    func columnX(_ index: Int) -> CGFloat {
        // Comparison ribbons come first; the primary ribbon sits beside the grid.
        CGFloat(min(index, zoneCount - 1)) * comparisonColumnWidth + (index >= zoneCount ? primaryColumnWidth : 0)
    }
    func columnWidth(_ index: Int) -> CGFloat { index == zoneCount - 1 ? primaryColumnWidth : comparisonColumnWidth }
    func y(minute: Double) -> CGFloat { topPadding + CGFloat(minute / 60) * hourHeight }
    func minute(y: CGFloat) -> Double { Double((y - topPadding) / hourHeight * 60) }
    /// Finer snapping when zoomed in, like holding a modifier on the Mac.
    var snapMinutes: Int { hourHeight >= 110 ? 5 : 15 }
}

/// Everything the timeline needs to draw one state of the calendar.
struct TimelineRenderState: Equatable {
    var baseDay: Date
    var dayCount: Int
    var zoneIDs: [String]
    var revision: Int
    var selectedID: String?
    var daylightRevision: Int
    var daylightEnabled: Bool
    var weatherRevision: Int
    var weatherEnabled: Bool
    var weatherStrip: Bool
    var weatherLayers: [Bool]
    var allDayExpanded: Bool
    var textScale: CGFloat
}
