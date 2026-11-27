import UIKit

/// Draws event cards in the Mac app's style: a softly tinted card, a calendar-colored
/// accent bar, semibold title, time with a clock glyph, and quiet detail lines.
enum EventCardRenderer {
    static let accentWidth: CGFloat = 3
    static let textLeading: CGFloat = 6
    static let textTrailing: CGFloat = 4

    struct Style {
        var dark: Bool
        var selected = false
        var faded = false
        var ghost = false
        var calendar: Calendar
    }

    private static let clockImage = UIImage(systemName: "clock", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .regular))
    private static let pinImage = UIImage(systemName: "mappin", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .medium))
    private static let linkImage = UIImage(systemName: "link", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .regular))
    private static let lockImage = UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .semibold))
    private static let repeatImage = UIImage(systemName: "repeat", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .semibold))
    private static let guestsImage = UIImage(systemName: "person.2.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .regular))

    static func draw(_ item: CalendarEntry, in rect: CGRect, style: Style, overlapRects: [CGRect] = []) {
        guard let context = UIGraphicsGetCurrentContext(), rect.width > 1, rect.height > 1 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if style.faded { context.setAlpha(0.32) }
        let tint = item.color
        let fill = tint.cardFill(dark: style.dark, selected: style.selected || style.ghost)
        let ink = tint.cardInk(dark: style.dark)
        let radius: CGFloat = min(6, rect.height / 2, rect.width / 2)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)

        if style.ghost {
            context.setShadow(offset: CGSize(width: 0, height: 4), blur: 12, color: UIColor.black.withAlphaComponent(style.dark ? 0.5 : 0.22).cgColor)
            fill.setFill(); path.fill()
            context.setShadow(offset: .zero, blur: 0, color: nil)
        } else if overlapRects.isEmpty {
            fill.setFill(); path.fill()
        } else {
            // Preserve the normal fill outside intersections; overlapping portions
            // let the underlying card show through, as on the Mac.
            context.saveGState()
            let outside = UIBezierPath(rect: rect)
            for overlap in overlapRects { outside.append(UIBezierPath(rect: overlap)) }
            outside.usesEvenOddFillRule = true
            outside.addClip()
            fill.setFill(); path.fill()
            context.restoreGState()
            context.saveGState()
            context.clip(to: overlapRects)
            fill.withAlphaComponent(0.6).setFill(); path.fill()
            context.restoreGState()
        }

        if item.invitationStatus == .unanswered {
            context.saveGState()
            path.addClip()
            tint.withAlphaComponent(style.dark ? 0.2 : 0.13).setStroke()
            let hatching = UIBezierPath(); hatching.lineWidth = 3
            var x = rect.minX - rect.height
            while x < rect.maxX {
                hatching.move(to: CGPoint(x: x, y: rect.maxY))
                hatching.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                x += 9
            }
            hatching.stroke()
            context.restoreGState()
        }
        (style.dark ? UIColor.black.withAlphaComponent(0.4) : UIColor.white.withAlphaComponent(0.9)).setStroke()
        let separator = UIBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), cornerRadius: max(0, radius - 0.25))
        separator.lineWidth = 0.5; separator.stroke()
        if style.selected || style.ghost {
            tint.setStroke()
            let outline = UIBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: max(0, radius - 0.75))
            outline.lineWidth = 1.5; outline.stroke()
        }
        // Accent bar; dashed for unanswered and "maybe" invitations.
        tint.setFill()
        context.saveGState()
        path.addClip()
        let accent = CGRect(x: rect.minX, y: rect.minY, width: accentWidth, height: rect.height)
        if item.invitationStatus == .unanswered || item.invitationStatus == .maybe {
            let dash: CGFloat = item.invitationStatus == .unanswered ? 5 : 1.5
            var y = accent.minY
            while y < accent.maxY {
                UIBezierPath(roundedRect: CGRect(x: accent.minX, y: y, width: accent.width, height: min(dash, accent.maxY - y)), cornerRadius: 1).fill()
                y += dash + 3
            }
        } else {
            UIRectFill(accent)
        }
        context.restoreGState()

        drawText(item, in: rect, ink: ink, style: style)
    }

    private static func drawText(_ item: CalendarEntry, in rect: CGRect, ink: UIColor, style: Style) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let scale = AppTextSize.points(1)
        let compact = rect.height < 26 * scale
        context.saveGState()
        context.clip(to: rect.insetBy(dx: 2, dy: compact ? 0 : 1))
        defer { context.restoreGState() }
        let narrow = rect.width < 72
        let tiny = rect.width < 56
        let badgeWidth: CGFloat = (!item.writable || item.recurring) && rect.width > 60 ? 12 : 0
        let contentX = rect.minX + (narrow ? textLeading - 1 : textLeading)
        let contentWidth = max(1, rect.width - (narrow ? textLeading - 1 : textLeading) - (narrow ? 2 : textTrailing) - badgeWidth)
        let titleSize = compact ? min((narrow ? 10 : 11) * scale, max(7, rect.height - 3)) : (tiny ? 9.5 : (narrow ? 10 : 11.5)) * scale
        let titleFont = UIFont.systemFont(ofSize: titleSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let titleAttributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: ink, .paragraphStyle: paragraph]
        let title = item.displayTitle

        let timeFont = UIFont.systemFont(ofSize: (narrow ? 9 : 10) * scale, weight: .regular)
        // Prefer the full range with duration; fall back to shorter forms that fit.
        var timeLabel = ""
        if !item.allDay {
            let candidates = [EventTimeLabel.string(start: item.start, end: item.end, calendar: style.calendar),
                              EventTimeLabel.string(start: item.start, end: item.end, calendar: style.calendar, includeDuration: false),
                              CalendarDateFormatting.clock(item.start, timeZone: style.calendar.timeZone)]
            let available = contentWidth - (contentWidth > 70 ? 12 * scale : 0)
            timeLabel = candidates.first { ($0 as NSString).size(withAttributes: [.font: timeFont]).width <= available } ?? candidates[2]
        }

        if compact {
            // One line: the title, plus the start time when it fits.
            let line = NSMutableAttributedString(string: title, attributes: titleAttributes)
            if !item.allDay {
                let start = CalendarDateFormatting.clock(item.start, timeZone: style.calendar.timeZone)
                let candidate = NSAttributedString(string: "  " + start, attributes: [.font: timeFont, .foregroundColor: ink.withAlphaComponent(0.7)])
                if line.size().width + candidate.size().width < contentWidth { line.append(candidate) }
            }
            let height = ceil(line.size().height)
            line.draw(with: CGRect(x: contentX, y: rect.midY - height / 2, width: contentWidth, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            drawBadges(item, rect: rect, ink: ink, compact: true)
            return
        }

        let wrapping = NSMutableParagraphStyle()
        // Narrow week columns hyphenate long words instead of splitting them arbitrarily.
        wrapping.lineBreakMode = .byWordWrapping
        if narrow { wrapping.hyphenationFactor = tiny ? 1 : 0.9 }
        var wrappedAttributes = titleAttributes; wrappedAttributes[.paragraphStyle] = wrapping
        let lineHeight = ceil(titleFont.lineHeight)
        let measured = (title as NSString).boundingRect(with: CGSize(width: contentWidth, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: wrappedAttributes, context: nil).height
        let availableLines = max(1, Int((rect.height - 6) / lineHeight))
        let timeNeeds: CGFloat = timeLabel.isEmpty ? 0 : ceil(timeFont.lineHeight) + 2
        // Leave room for the time when the card can show it.
        let maxTitleLines = rect.height - 6 >= lineHeight + timeNeeds ? max(1, Int((rect.height - 6 - timeNeeds) / lineHeight)) : availableLines
        let titleLines = min(maxTitleLines, max(1, Int(ceil(measured / lineHeight))), 3)
        let titleHeight = CGFloat(titleLines) * lineHeight
        (title as NSString).draw(with: CGRect(x: contentX, y: rect.minY + 3, width: contentWidth, height: titleHeight), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine, .usesFontLeading], attributes: wrappedAttributes, context: nil)
        var y = rect.minY + 3 + titleHeight + 1
        if !timeLabel.isEmpty, y + timeFont.lineHeight <= rect.maxY - 2 {
            let iconSize: CGFloat = 9 * scale
            if contentWidth > 70, let clock = clockImage?.withTintColor(ink.withAlphaComponent(0.75), renderingMode: .alwaysOriginal) {
                clock.draw(in: CGRect(x: contentX, y: y + (timeFont.lineHeight - iconSize) / 2, width: iconSize, height: iconSize))
            }
            let offset = contentWidth > 70 ? iconSize + 3 : 0
            let attributed = NSMutableAttributedString(string: timeLabel, attributes: [.font: timeFont, .foregroundColor: ink.withAlphaComponent(0.85), .paragraphStyle: paragraph])
            let separator = (timeLabel as NSString).range(of: " · ")
            if separator.location != NSNotFound {
                attributed.addAttribute(.foregroundColor, value: ink.withAlphaComponent(0.5), range: NSRange(location: separator.location, length: attributed.length - separator.location))
            }
            attributed.draw(with: CGRect(x: contentX + offset, y: y, width: max(1, contentWidth - offset), height: ceil(timeFont.lineHeight)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            y += ceil(timeFont.lineHeight) + 2
        }
        let detailFont = UIFont.systemFont(ofSize: 10 * scale, weight: .regular)
        guard !narrow else { drawBadges(item, rect: rect, ink: ink, compact: false); return }
        if !item.location.trimmed.isEmpty, y + detailFont.lineHeight <= rect.maxY - 2 {
            let iconSize: CGFloat = 9 * scale
            if let pin = pinImage?.withTintColor(ink.withAlphaComponent(0.7), renderingMode: .alwaysOriginal) {
                pin.draw(in: CGRect(x: contentX, y: y + (detailFont.lineHeight - iconSize) / 2, width: iconSize, height: iconSize))
            }
            let location = item.location.replacingOccurrences(of: "\n", with: ", ")
            (location as NSString).draw(with: CGRect(x: contentX + iconSize + 3, y: y, width: max(1, contentWidth - iconSize - 3), height: ceil(detailFont.lineHeight)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: detailFont, .foregroundColor: ink.withAlphaComponent(0.75), .paragraphStyle: paragraph], context: nil)
            y += ceil(detailFont.lineHeight) + 2
        }
        let notes = CalendarNotePreview.plainText(item.notes)
        if !notes.isEmpty, y + detailFont.lineHeight <= rect.maxY - 3 {
            let height = rect.maxY - 3 - y
            let lines = max(1, Int(height / detailFont.lineHeight))
            (notes as NSString).draw(with: CGRect(x: contentX, y: y, width: contentWidth, height: CGFloat(lines) * detailFont.lineHeight), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine, .usesFontLeading], attributes: [.font: detailFont, .foregroundColor: ink.withAlphaComponent(0.55), .paragraphStyle: wrapping], context: nil)
        } else if let guests = item.guestResponses.compactLabel, y + detailFont.lineHeight <= rect.maxY - 3, contentWidth > 50 {
            let iconSize: CGFloat = 9 * scale
            guestsImage?.withTintColor(ink.withAlphaComponent(0.6), renderingMode: .alwaysOriginal).draw(in: CGRect(x: contentX, y: y + (detailFont.lineHeight - iconSize) / 2, width: iconSize + 2, height: iconSize))
            (guests as NSString).draw(at: CGPoint(x: contentX + iconSize + 5, y: y), withAttributes: [.font: detailFont, .foregroundColor: ink.withAlphaComponent(0.6)])
        }
        drawBadges(item, rect: rect, ink: ink, compact: false)
    }

    private static func drawBadges(_ item: CalendarEntry, rect: CGRect, ink: UIColor, compact: Bool) {
        guard rect.width > 60 else { return }
        let size: CGFloat = 8
        var x = rect.maxX - textTrailing - size
        let y = compact ? rect.midY - size / 2 : rect.minY + 5
        if !item.writable, let lock = lockImage?.withTintColor(ink.withAlphaComponent(0.55), renderingMode: .alwaysOriginal) {
            lock.draw(in: CGRect(x: x, y: y, width: size, height: size)); x -= size + 3
        }
        if item.recurring, !compact, let repeatIcon = repeatImage?.withTintColor(ink.withAlphaComponent(0.45), renderingMode: .alwaysOriginal) {
            repeatIcon.draw(in: CGRect(x: x, y: y, width: size, height: size))
        }
    }

    /// Availability calendars are a backdrop: a quiet rail with a dotted field.
    static func drawAvailability(_ item: CalendarEntry, in rect: CGRect, dark: Bool, selected: Bool) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.clip(to: rect)
        UIColor.secondaryLabel.withAlphaComponent(selected ? 0.42 : 0.28).setFill()
        var y = rect.minY + 4
        while y < rect.maxY {
            var x = rect.maxX - 9
            while x > rect.maxX - 30 && x > rect.minX + 2 {
                UIBezierPath(ovalIn: CGRect(x: x, y: y, width: 1.8, height: 1.8)).fill(); x -= 7
            }
            y += 7
        }
        context.restoreGState()
        UIColor.secondaryLabel.withAlphaComponent(selected ? 0.95 : 0.6).setFill()
        UIBezierPath(roundedRect: CGRect(x: rect.maxX - 3, y: rect.minY, width: 3, height: rect.height), cornerRadius: 1.5).fill()
    }
}
