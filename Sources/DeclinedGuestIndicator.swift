import AppKit

struct DeclinedGuest: Equatable {
    let id: String
    let name: String
    var initials: String {
        let display = name.split(separator:"@",maxSplits:1).first.map(String.init) ?? name
        let parts = display.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "_" })
        guard let first = parts.first?.first else { return "?" }
        if parts.count > 1, let last = parts.last?.first { return (String(first)+String(last)).uppercased() }
        return String(first).uppercased()
    }
    static func from(_ attendees: [EventAttendee]) -> [Self] {
        var seen = Set<String>()
        return attendees.filter { !$0.isOrganizer && !$0.isCurrentUser && $0.response == .declined && seen.insert($0.id).inserted }
            .map { Self(id:$0.id,name:$0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@MainActor enum DeclinedGuestIndicator {
    struct Cell { let rect: NSRect; let text: String; let tooltip: String; let overflow: Bool }
    struct Layout { let cells: [Cell]; let status: NSRect? }
    static func layout(_ guests: [DeclinedGuest], in rect: NSRect, compact: Bool) -> Layout {
        let size = min(AppTextSize.points(16),rect.height-2), gap = AppTextSize.points(4)
        guard !guests.isEmpty, size >= 9, rect.width >= size else { return Layout(cells:[],status:nil) }
        let statusText = "\(guests.count) declined"
        let statusWidth = (statusText as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:AppTextSize.points(9))]).width+AppTextSize.points(16)
        let showStatus = !compact && rect.width >= size+gap+statusWidth
        let available = rect.width-(showStatus ? statusWidth+gap : 0)
        let limit = compact ? 2 : 3
        let slots = min(limit+1,max(1,Int((available+gap)/(size+gap))))
        let overflow = guests.count > min(limit,slots)
        let visible = overflow ? min(limit,slots-1) : min(slots,guests.count)
        var cells: [Cell] = []
        for index in 0..<visible {
            cells.append(Cell(rect:NSRect(x:rect.minX+CGFloat(index)*(size+gap),y:rect.midY-size/2,width:size,height:size),text:guests[index].initials,tooltip:guests[index].name+" declined",overflow:false))
        }
        if overflow {
            let names = guests.dropFirst(visible).map(\.name).joined(separator:"\n")
            cells.append(Cell(rect:NSRect(x:rect.minX+CGFloat(visible)*(size+gap),y:rect.midY-size/2,width:size,height:size),text:"+\(guests.count-visible)",tooltip:"Also declined:\n"+names,overflow:true))
        }
        let end = cells.last?.rect.maxX ?? rect.minX
        return Layout(cells:cells,status:showStatus ? NSRect(x:end+gap,y:rect.minY,width:statusWidth,height:rect.height) : nil)
    }
    static func draw(_ guests: [DeclinedGuest], in rect: NSRect, compact: Bool, background: NSColor) -> [(NSRect,String)] {
        let layout = layout(guests,in:rect,compact:compact)
        let red = NSColor.systemRed
        var tips: [(NSRect,String)] = []
        for cell in layout.cells {
            let circle = NSBezierPath(ovalIn:cell.rect)
            red.withAlphaComponent(0.10).setFill(); circle.fill()
            red.withAlphaComponent(0.45).setStroke(); circle.lineWidth = 0.5; circle.stroke()
            let font = NSFont.systemFont(ofSize:min(AppTextSize.points(7),cell.rect.height*0.45),weight:.semibold)
            let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
            let height = ceil(font.ascender-font.descender)
            (cell.text as NSString).draw(in:NSRect(x:cell.rect.minX,y:cell.rect.midY-height/2,width:cell.rect.width,height:height+1),withAttributes:[.font:font,.foregroundColor:red,.paragraphStyle:paragraph])
            if !cell.overflow {
                let size = max(5,cell.rect.width*0.38)
                let badge = NSRect(x:cell.rect.maxX-size+1,y:cell.rect.maxY-size+1,width:size,height:size)
                background.setFill(); NSBezierPath(ovalIn:badge).fill()
                red.setStroke(); let x = NSBezierPath(); x.lineWidth = 0.8
                x.move(to:NSPoint(x:badge.minX+1.5,y:badge.minY+1.5));x.line(to:NSPoint(x:badge.maxX-1.5,y:badge.maxY-1.5))
                x.move(to:NSPoint(x:badge.maxX-1.5,y:badge.minY+1.5));x.line(to:NSPoint(x:badge.minX+1.5,y:badge.maxY-1.5));x.stroke()
            }
            tips.append((cell.rect.insetBy(dx:-2,dy:-2),cell.tooltip))
        }
        if let status = layout.status {
            let font = NSFont.systemFont(ofSize:AppTextSize.points(9))
            let y = status.midY-ceil(font.ascender-font.descender)/2
            ("\(guests.count) declined" as NSString).draw(in:NSRect(x:status.minX,y:y,width:status.width,height:status.height),withAttributes:[.font:font,.foregroundColor:red])
            tips.append((status,guests.map { $0.name+" declined" }.joined(separator:"\n")))
        }
        return tips
    }
}
