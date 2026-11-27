import AppKit
import Combine

/// Memory-only page metadata and card excerpts. Rendering reads this cache; it never starts I/O.
@MainActor final class NotionCardTitles: ObservableObject {
    static let shared = NotionCardTitles()
    @Published private(set) var revision = 0
    private var titles: [String:(String,Date)] = [:]
    private var bodies: [String:(String,Date)] = [:]
    private var attempts: [String:Date] = [:]
    private var jobs: [String:Task<Void,Never>] = [:]
    private var epoch = UUID()
    func title(for link: NotionPageLink) -> String { titles[link.id]?.0 ?? "Notion page" }
    func body(for link: NotionPageLink) -> String { bodies[link.id]?.0 ?? "" }
    func notes(local: String, link: NotionPageLink?) -> String {
        let local = CalendarNotePreview.plainText(local)
        let body = link.map { self.body(for:$0) } ?? ""
        return [body,local].filter { !$0.isEmpty }.joined(separator:"\n\n")
    }
    static func excerpt(_ document: NotionPreviewDocument) -> String {
        let lines = document.blocks.compactMap { block -> String? in
            let text = block.plainText.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let indent = String(repeating:"  ",count:min(6,block.depth))
            let prefix: String
            switch block.type {
            case "bulleted_list_item": prefix = "• "
            case "numbered_list_item": prefix = "\(max(1,block.number)). "
            case "to_do": prefix = block.checked ? "☑ " : "☐ "
            case "quote": prefix = "› "
            default: prefix = ""
            }
            return indent+prefix+text
        }
        let text = lines.joined(separator:"\n")
        let clipped = String(text.prefix(16000))
        return clipped + ((document.truncated || text.count > 16000) ? "\n…" : "")
    }
    func record(_ document: NotionPreviewDocument) {
        let excerpt = Self.excerpt(document)
        let changed = bodies[document.pageID]?.0 != excerpt
        let previousRevision = revision
        bodies[document.pageID] = (excerpt,Date())
        record(document.pageID,title:document.title)
        if changed && revision == previousRevision { revision &+= 1 }
    }
    func record(_ id: String, title: String) {
        let clean = title.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
        let value = clean.isEmpty ? "Untitled page" : clean
        let changed = titles[id]?.0 != value
        if titles.count >= 256, titles[id] == nil, let oldest = titles.min(by: { $0.value.1 < $1.value.1 })?.key { titles.removeValue(forKey:oldest); bodies.removeValue(forKey:oldest) }
        titles[id] = (value,Date())
        if changed { revision &+= 1 }
    }
    func clear() {
        epoch = UUID()
        jobs.values.forEach { $0.cancel() }; jobs = [:]; attempts = [:]; titles = [:]; bodies = [:]
        revision &+= 1
    }
    func prefetch(_ links: [NotionPageLink], includeBody: Bool = false, connection: NotionConnection? = nil, service: NotionPageService = .shared) {
        guard !links.isEmpty else { return }
        let connection = connection ?? .shared
        guard let token = connection.token else { return }
        let generation = connection.generation, requestEpoch = epoch
        for link in Set(links) {
            guard jobs[link.id] == nil,
                  (includeBody ? bodies[link.id]?.1 : titles[link.id]?.1).map({ Date().timeIntervalSince($0) >= 300 }) ?? true,
                  attempts[link.id].map({ Date().timeIntervalSince($0) >= 60 }) ?? true else { continue }
            // Bound bookkeeping even when scrolling across many unique links.
            if attempts.count >= 512 { attempts = attempts.filter { Date().timeIntervalSince($0.value) < 60 } }
            attempts[link.id] = Date()
            jobs[link.id] = Task { [weak self] in
                do {
                    if includeBody {
                        let document = try await service.cardDocument(link,token:token,credentialID:generation)
                        guard let self, !Task.isCancelled, self.epoch == requestEpoch, connection.generation == generation else { return }
                        self.record(document)
                    } else {
                        let title = try await service.pageTitle(link,token:token,credentialID:generation)
                        guard let self, !Task.isCancelled, self.epoch == requestEpoch, connection.generation == generation else { return }
                        self.record(link.id,title:title)
                    }
                } catch { /* A private or unavailable page keeps its quiet fallback label. */ }
                guard let self, self.epoch == requestEpoch else { return }
                self.jobs.removeValue(forKey:link.id)
            }
        }
    }
}

@MainActor enum NotionBrand {
    static let image: NSImage = {
        if let url = Bundle.main.url(forResource:"NotionLogo",withExtension:"png"), let image = NSImage(contentsOf:url) { return image }
        return NSImage(systemSymbolName:"doc",accessibilityDescription:"Notion page") ?? NSImage(size:NSSize(width:24,height:24))
    }()
    private static let tinted = NSCache<NSString,NSImage>()
    static func draw(in rect: NSRect, color: NSColor) {
        guard rect.width > 0, rect.height > 0 else { return }
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        let key = "\(rgb)-\(rect.width)-\(rect.height)" as NSString
        let icon: NSImage
        if let cached = tinted.object(forKey:key) { icon = cached }
        else {
            icon = NSImage(size:rect.size)
            icon.lockFocus()
            color.setFill(); NSRect(origin:.zero,size:rect.size).fill()
            image.draw(in:NSRect(origin:.zero,size:rect.size),from:.zero,operation:.destinationIn,fraction:1)
            icon.unlockFocus()
            tinted.countLimit = 64; tinted.setObject(icon,forKey:key)
        }
        icon.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
    }
}
