import AppKit

struct GuestResponseSummary: Equatable {
    enum Kind: String, CaseIterable {
        case yes, pending, declined
        var title: String { switch self { case .yes:return "Yes";case .pending:return "No reply";case .declined:return "Declined" } }
        var symbol: String { switch self { case .yes:return "checkmark.circle.fill";case .pending:return "clock";case .declined:return "xmark.circle" } }
    }
    struct Group: Equatable {
        let kind: Kind
        let names: [String]
        var tooltip: String { "\(names.count) \(kind.title)\n"+names.joined(separator:"\n") }
    }
    var groups: [Group] = []
    static func from(_ attendees: [EventAttendee]) -> Self {
        var seen = Set<String>(), names: [Kind:[String]] = [:]
        for attendee in attendees where !attendee.isOrganizer && seen.insert(attendee.id).inserted {
            let kind: Kind
            switch attendee.response { case .accepted:kind = .yes;case .unanswered:kind = .pending;case .declined:kind = .declined;default:continue }
            names[kind,default:[]].append(attendee.name)
        }
        return Self(groups:Kind.allCases.compactMap { kind in
            guard let values = names[kind], !values.isEmpty else { return nil }
            return Group(kind:kind,names:values.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        })
    }
}

@MainActor enum GuestResponseIndicator {
    struct Cell { let group: GuestResponseSummary.Group; let rect: NSRect }
    private static let icons: [GuestResponseSummary.Kind:NSImage] = Dictionary(uniqueKeysWithValues:GuestResponseSummary.Kind.allCases.compactMap { kind in
        NSImage(systemSymbolName:kind.symbol,accessibilityDescription:kind.title).map { (kind,$0) }
    })
    static func size(_ summary: GuestResponseSummary, vertical: Bool) -> NSSize {
        guard !summary.groups.isEmpty else { return .zero }
        let font = NSFont.systemFont(ofSize:AppTextSize.points(9),weight:.medium)
        let widths = summary.groups.map { ("\($0.names.count)" as NSString).size(withAttributes:[.font:font]).width+AppTextSize.points(15) }
        let padding = AppTextSize.points(5), gap = AppTextSize.points(6), height = AppTextSize.points(15)
        return vertical ? NSSize(width:(widths.max() ?? 0)+padding*2,height:height*CGFloat(widths.count)+AppTextSize.points(4)) : NSSize(width:widths.reduce(0,+)+gap*CGFloat(max(0,widths.count-1))+padding*2,height:height+AppTextSize.points(4))
    }
    static func layout(_ summary: GuestResponseSummary, in rect: NSRect, vertical: Bool) -> [Cell] {
        guard rect.width >= AppTextSize.points(20), rect.height >= AppTextSize.points(10) else { return [] }
        let font = NSFont.systemFont(ofSize:AppTextSize.points(9),weight:.medium)
        let padding = AppTextSize.points(5), gap = AppTextSize.points(6), height = min(AppTextSize.points(15),rect.height)
        var cells: [Cell] = [], cursor: CGFloat = vertical ? rect.minY+AppTextSize.points(2) : rect.maxX-padding
        // If a narrow compact event cannot fit all counts, preserve declines first.
        let groups = vertical ? summary.groups : Array(summary.groups.reversed())
        for group in groups {
            let width = ("\(group.names.count)" as NSString).size(withAttributes:[.font:font]).width+AppTextSize.points(15)
            if vertical {
                guard cursor+height <= rect.maxY else { break }
                cells.append(Cell(group:group,rect:NSRect(x:rect.minX+padding,y:cursor,width:max(0,rect.width-padding*2),height:height)))
                cursor += height
            } else {
                guard cursor-width >= rect.minX else { break }
                cells.append(Cell(group:group,rect:NSRect(x:cursor-width,y:rect.midY-height/2,width:width,height:height)))
                cursor -= width+gap
            }
        }
        return cells
    }
    static func draw(_ summary: GuestResponseSummary, in rect: NSRect, vertical: Bool, ink: NSColor) -> [(NSRect,String)] {
        let cells = layout(summary,in:rect,vertical:vertical)
        guard !cells.isEmpty else { return [] }
        NSColor.textBackgroundColor.withAlphaComponent(0.30).setFill()
        NSBezierPath(roundedRect:rect,xRadius:AppTextSize.points(5),yRadius:AppTextSize.points(5)).fill()
        let font = NSFont.systemFont(ofSize:AppTextSize.points(9),weight:.medium)
        var tips: [(NSRect,String)] = []
        for cell in cells {
            let color = cell.group.kind == .declined ? NSColor.systemRed : ink.withAlphaComponent(cell.group.kind == .yes ? 0.8 : 0.55)
            let size = AppTextSize.points(10)
            let iconColor = cell.group.kind == .pending ? ink.withAlphaComponent(0.72) : (cell.group.kind == .yes ? ink : color)
            let palette = cell.group.kind == .yes ? [NSColor.textBackgroundColor,iconColor] : [iconColor]
            if let image = icons[cell.group.kind]?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors:palette)) {
                image.draw(in:NSRect(x:cell.rect.minX+(AppTextSize.points(10)-size)/2,y:cell.rect.midY-size/2,width:size,height:size),from:.zero,operation:.sourceOver,fraction:cell.group.kind == .yes ? 0.8 : 1,respectFlipped:true,hints:nil)
            }
            let height = ceil(font.ascender-font.descender)
            ("\(cell.group.names.count)" as NSString).draw(in:NSRect(x:cell.rect.minX+AppTextSize.points(14),y:cell.rect.midY-height/2,width:max(0,cell.rect.width-AppTextSize.points(14)),height:height+1),withAttributes:[.font:font,.foregroundColor:color])
            tips.append((cell.rect,cell.group.tooltip))
        }
        return [(rect,summary.groups.map(\.tooltip).joined(separator:"\n\n"))]+tips
    }
}
