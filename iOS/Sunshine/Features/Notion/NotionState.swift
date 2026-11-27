import Combine
import SwiftUI
import UIKit

// Ported from the Mac app's NotionPagePreview.swift, NotionTaskCreation.swift,
// NotionCardLabel.swift and NotionBlockEditing.swift (UIKit text instead of AppKit).

@MainActor final class NotionConnection: ObservableObject {
    static let shared = NotionConnection()
    @Published private(set) var generation = UUID()
    @Published private(set) var connecting = false
    @Published var error: String?
    private(set) var token: String?
    private let storage: NotionCredentialStorage
    private let service: NotionPageService
    var connected: Bool { token != nil }

    init(storage: NotionCredentialStorage = NotionKeychain(), service: NotionPageService = .shared) {
        self.storage = storage; self.service = service
        token = storage.read()
    }

    /// Validates the token with Notion before saving it to the Keychain.
    func connect(_ input: String) async {
        guard !connecting else { return }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (16...512).contains(value.count), value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { error = "Paste a valid Notion access token."; return }
        connecting = true; error = nil
        defer { connecting = false }
        do {
            try await service.validate(token: value)
            try storage.save(value)
            NotionEditingRegistry.discardAll()
            await service.clearCache()
            token = value; generation = UUID()
            NotionCardTitles.shared.clear()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    func disconnect() {
        do {
            try storage.remove()
            NotionEditingRegistry.discardAll()
            token = nil; error = nil; generation = UUID()
            NotionCardTitles.shared.clear()
            Task { await service.clearCache() }
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor final class NotionPreviewModel: ObservableObject {
    @Published private(set) var document: NotionPreviewDocument?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published var edit: NotionBlockDraft?
    @Published private(set) var saving = false
    @Published private(set) var editError: String?
    @Published private(set) var status: String?
    private var requestID = UUID()
    private let service: NotionPageService

    init(service: NotionPageService = .shared) {
        self.service = service
        NotionEditingRegistry.register(self)
    }

    var hasUnsavedEdit: Bool { saving || edit?.changed == true }

    func load(_ link: NotionPageLink, connection: NotionConnection, force: Bool = false) async {
        if edit?.changed == true || saving { return }
        edit = nil; editError = nil; status = nil
        let request = UUID(); requestID = request
        error = nil; loading = false
        if document?.pageID != link.id { document = nil }
        guard let token = connection.token else { document = nil; return }
        let credentialID = connection.generation
        loading = true
        defer { if requestID == request { loading = false } }
        do {
            let loaded = try await service.load(link, token: token, credentialID: credentialID, force: force)
            guard !Task.isCancelled, requestID == request, connection.generation == credentialID else { return }
            document = loaded
            NotionCardTitles.shared.record(loaded)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, requestID == request, connection.generation == credentialID else { return }
            self.error = error.localizedDescription
        }
    }

    func beginEdit(_ block: NotionPreviewBlock) {
        guard block.canEdit, !saving, edit?.changed != true else { return }
        edit = NotionBlockDraft(block); editError = nil; status = nil
    }
    func discardEdit() { guard !saving else { return }; edit = nil; editError = nil }
    func forceDiscard() { edit = nil; editError = nil }

    func saveEdit(connection: NotionConnection) async {
        guard !saving, let edit, edit.changed, let token = connection.token, let document else { return }
        saving = true; editError = nil
        defer { saving = false }
        do {
            let saved = try await service.update(edit.update(), token: token)
            self.document = NotionPreviewDocument(pageID: document.pageID, title: document.title, emoji: document.emoji, blocks: document.blocks.map { $0.id == saved.id ? saved : $0 }, truncated: document.truncated, fetchedAt: Date())
            if let updated = self.document { NotionCardTitles.shared.record(updated) }
            self.edit = nil
            status = "Saved to Notion"
            Haptics.success()
        } catch { editError = error.localizedDescription }
    }
}

@MainActor final class NotionTaskCreationModel: ObservableObject {
    @Published private(set) var creating = false
    @Published private(set) var error: String?
    @Published private(set) var uncertain = false
    private(set) var created: NotionPageLink?
    private let service: NotionPageService
    init(service: NotionPageService = .shared) {
        self.service = service
        NotionEditingRegistry.register(self)
    }
    func create(title: String, notes: String, connection: NotionConnection) async -> NotionPageLink? {
        if let created { return created }
        guard !creating, !uncertain else { return nil }
        guard let token = connection.token else { error = "Connect Notion to create a task."; return nil }
        creating = true; error = nil
        defer { creating = false }
        do {
            let link = try await service.createTask(title: title, notes: CalendarNotePreview.plainText(notes), token: token)
            created = link
            NotionCardTitles.shared.record(link.id, title: title)
            return link
        } catch {
            if let value = error as? NotionPreviewError, case .creationUncertain = value { uncertain = true }
            self.error = error.localizedDescription
            return nil
        }
    }
}

@MainActor final class NotionPageSearchModel: ObservableObject {
    @Published private(set) var results: [NotionPageSearchResult] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var nextCursor: String?
    private var requestID = UUID()
    private let service: any NotionPageSearching
    init(service: any NotionPageSearching = NotionPageService.shared) { self.service = service }
    func search(query: String, token: String?, debounce: UInt64 = 300_000_000) async {
        let request = UUID(); requestID = request
        results = []; nextCursor = nil; error = nil; loading = false
        guard let token else { return }
        loading = true
        defer { if requestID == request { loading = false } }
        do {
            if debounce > 0 { try await Task.sleep(nanoseconds: debounce) }
            let batch = try await service.searchPages(query: query, cursor: nil, token: token)
            try Task.checkCancellation()
            guard requestID == request else { return }
            results = batch.results; nextCursor = batch.nextCursor
        } catch is CancellationError {
        } catch { if requestID == request { self.error = error.localizedDescription } }
    }
    func loadMore(query: String, token: String?) async {
        guard !loading, let cursor = nextCursor, let token else { return }
        let request = requestID
        loading = true; error = nil
        defer { if requestID == request { loading = false } }
        do {
            let batch = try await service.searchPages(query: query, cursor: cursor, token: token)
            try Task.checkCancellation()
            guard requestID == request else { return }
            let existing = Set(results.map(\.id))
            results += batch.results.filter { !existing.contains($0.id) }
            nextCursor = batch.nextCursor == cursor ? nil : batch.nextCursor
        } catch is CancellationError {
        } catch { if requestID == request { self.error = error.localizedDescription } }
    }
}

/// Memory-only page titles and excerpts, e.g. for labeling calendar cards.
/// Reading never starts network work; `prefetch` does, for connected users only.
@MainActor final class NotionCardTitles: ObservableObject {
    static let shared = NotionCardTitles()
    @Published private(set) var revision = 0
    private var titles: [String: (String, Date)] = [:]
    private var bodies: [String: (String, Date)] = [:]
    private var attempts: [String: Date] = [:]
    private var jobs: [String: Task<Void, Never>] = [:]
    private var epoch = UUID()
    func title(for link: NotionPageLink) -> String { titles[link.id]?.0 ?? "Notion page" }
    func knownTitle(for link: NotionPageLink) -> String? { titles[link.id]?.0 }
    func body(for link: NotionPageLink) -> String { bodies[link.id]?.0 ?? "" }
    static func excerpt(_ document: NotionPreviewDocument) -> String {
        let lines = document.blocks.compactMap { block -> String? in
            let text = block.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let indent = String(repeating: "  ", count: min(6, block.depth))
            let prefix: String
            switch block.type {
            case "bulleted_list_item": prefix = "• "
            case "numbered_list_item": prefix = "\(max(1, block.number)). "
            case "to_do": prefix = block.checked ? "☑ " : "☐ "
            case "quote": prefix = "› "
            default: prefix = ""
            }
            return indent + prefix + text
        }
        let text = lines.joined(separator: "\n")
        return String(text.prefix(16000)) + ((document.truncated || text.count > 16000) ? "\n…" : "")
    }
    func record(_ document: NotionPreviewDocument) {
        let excerpt = Self.excerpt(document)
        let changed = bodies[document.pageID]?.0 != excerpt
        let previousRevision = revision
        bodies[document.pageID] = (excerpt, Date())
        record(document.pageID, title: document.title)
        if changed && revision == previousRevision { revision &+= 1 }
    }
    func record(_ id: String, title: String) {
        let clean = title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let value = clean.isEmpty ? "Untitled page" : clean
        let changed = titles[id]?.0 != value
        if titles.count >= 256, titles[id] == nil, let oldest = titles.min(by: { $0.value.1 < $1.value.1 })?.key {
            titles.removeValue(forKey: oldest); bodies.removeValue(forKey: oldest)
        }
        titles[id] = (value, Date())
        if changed { revision &+= 1 }
    }
    func clear() {
        epoch = UUID()
        jobs.values.forEach { $0.cancel() }
        jobs = [:]; attempts = [:]; titles = [:]; bodies = [:]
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
            if attempts.count >= 512 { attempts = attempts.filter { Date().timeIntervalSince($0.value) < 60 } }
            attempts[link.id] = Date()
            jobs[link.id] = Task { [weak self] in
                do {
                    if includeBody {
                        let document = try await service.cardDocument(link, token: token, credentialID: generation)
                        guard let self, !Task.isCancelled, self.epoch == requestEpoch, connection.generation == generation else { return }
                        self.record(document)
                    } else {
                        let title = try await service.pageTitle(link, token: token, credentialID: generation)
                        guard let self, !Task.isCancelled, self.epoch == requestEpoch, connection.generation == generation else { return }
                        self.record(link.id, title: title)
                    }
                } catch { /* A private or unavailable page keeps its quiet fallback label. */ }
                guard let self, self.epoch == requestEpoch else { return }
                self.jobs.removeValue(forKey: link.id)
            }
        }
    }
}

/// Tracks Notion work that a dismissal would lose: unsaved block edits,
/// in-flight saves, and task creation.
@MainActor enum NotionEditingRegistry {
    private final class WeakPreview { weak var model: NotionPreviewModel?; init(_ model: NotionPreviewModel) { self.model = model } }
    private final class WeakCreation { weak var model: NotionTaskCreationModel?; init(_ model: NotionTaskCreationModel) { self.model = model } }
    private static var previews: [WeakPreview] = []
    private static var creations: [WeakCreation] = []
    static func register(_ model: NotionPreviewModel) { previews.removeAll { $0.model == nil }; previews.append(WeakPreview(model)) }
    static func register(_ model: NotionTaskCreationModel) { creations.removeAll { $0.model == nil }; creations.append(WeakCreation(model)) }
    /// True while a Notion page has unsaved edits or a Notion request is writing.
    static var hasUnsavedChanges: Bool {
        previews.compactMap(\.model).contains { $0.hasUnsavedEdit } || creations.compactMap(\.model).contains { $0.creating }
    }
    static func discardAll() { previews.compactMap(\.model).forEach { $0.forceDiscard() } }
}

// MARK: - Editing text (UIKit attributed strings ⇄ Notion rich text)

@MainActor enum NotionTextEditing {
    static var baseSize: CGFloat { 16 }
    private static func font(bold: Bool, italic: Bool, code: Bool) -> UIFont {
        let base: UIFont = code ? .monospacedSystemFont(ofSize: baseSize, weight: bold ? .bold : .regular) : .systemFont(ofSize: baseSize, weight: bold ? .bold : .regular)
        guard italic else { return base }
        var traits = base.fontDescriptor.symbolicTraits
        traits.insert(.traitItalic)
        if bold { traits.insert(.traitBold) }
        return base.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: baseSize) } ?? base
    }
    static var typingAttributes: [NSAttributedString.Key: Any] { [.font: UIFont.systemFont(ofSize: baseSize), .foregroundColor: UIColor.label] }

    static func attributed(_ block: NotionPreviewBlock) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        for span in block.text {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(bold: span.annotations?.bold == true, italic: span.annotations?.italic == true, code: span.annotations?.code == true),
                .foregroundColor: UIColor.label
            ]
            if span.annotations?.underline == true { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if span.annotations?.strikethrough == true { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let href = span.href, let url = URL(string: href) { attributes[.link] = url }
            result.append(NSAttributedString(string: span.plainText, attributes: attributes))
        }
        return result
    }

    static func payload(_ value: NSAttributedString) throws -> Data {
        var runs: [[String: Any]] = []
        var invalid = false
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attributes, range, _ in
            if attributes[.attachment] != nil { invalid = true; return }
            let font = attributes[.font] as? UIFont ?? .systemFont(ofSize: baseSize)
            let traits = font.fontDescriptor.symbolicTraits
            let weight = (font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat ?? 0
            let bold = traits.contains(.traitBold) || weight >= UIFont.Weight.semibold.rawValue
            let href = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
            if let href, !["https", "http"].contains(URL(string: href)?.scheme?.lowercased() ?? "") { invalid = true; return }
            let code = traits.contains(.traitMonoSpace) || font.fontName.localizedCaseInsensitiveContains("mono")
            let style: [String: Any] = ["bold": bold, "italic": traits.contains(.traitItalic), "code": code,
                                        "underline": ((attributes[.underlineStyle] as? NSNumber)?.intValue ?? 0) != 0,
                                        "strikethrough": ((attributes[.strikethroughStyle] as? NSNumber)?.intValue ?? 0) != 0, "color": "default"]
            let string = (value.string as NSString).substring(with: range)
            var chunk = "", length = 0
            func append() {
                guard !chunk.isEmpty else { return }
                var text: [String: Any] = ["content": chunk]
                if let href { text["link"] = ["url": href] }
                runs.append(["type": "text", "text": text, "annotations": style])
                chunk = ""; length = 0
            }
            // Split long runs at scalar boundaries, below Notion's 2,000-unit limit.
            for scalar in string.unicodeScalars {
                let size = scalar.value > 0xFFFF ? 2 : 1
                if length + size > 1800 { append() }
                chunk.unicodeScalars.append(scalar); length += size
            }
            append()
        }
        guard !invalid else { throw NotionPreviewError.unsupportedEdit }
        guard runs.count <= 100 else { throw NotionPreviewError.tooLong }
        return try JSONSerialization.data(withJSONObject: runs, options: .sortedKeys)
    }
}

@MainActor struct NotionBlockDraft {
    let original: NotionPreviewBlock
    let initialText: NSAttributedString
    private let initialPayload: Data?
    var text: NSAttributedString
    var checked: Bool
    init(_ block: NotionPreviewBlock) {
        original = block
        initialText = NotionTextEditing.attributed(block)
        initialPayload = try? NotionTextEditing.payload(initialText)
        text = initialText
        checked = block.checked
    }
    /// Compares the Notion payloads, so attribute normalization by the text view
    /// never counts as an edit.
    var changed: Bool { (try? NotionTextEditing.payload(text)) != initialPayload || checked != original.checked }
    func update() throws -> NotionBlockUpdate {
        try NotionBlockUpdate(original: original, richText: NotionTextEditing.payload(text), checked: checked)
    }
}

// MARK: - Branding and opening pages

@MainActor enum NotionBrand {
    static let image: UIImage = {
        if let path = Bundle.main.path(forResource: "NotionLogo", ofType: "png"), let image = UIImage(contentsOfFile: path) {
            return image.withRenderingMode(.alwaysTemplate)
        }
        return UIImage(systemName: "doc.text") ?? UIImage()
    }()
}

struct NotionLogo: View {
    var size: CGFloat = 16
    var body: some View {
        Image(uiImage: NotionBrand.image).renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

@MainActor enum NotionOpener {
    /// Opens the Notion app when installed (notion://), otherwise the web page.
    static func open(_ link: NotionPageLink) {
        let app = link.appURL
        if UIApplication.shared.canOpenURL(app) {
            UIApplication.shared.open(app) { opened in
                if !opened { UIApplication.shared.open(link.url) }
            }
        } else {
            UIApplication.shared.open(link.url)
        }
    }
}
