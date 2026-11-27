import Foundation
import Security

// Ported from the Mac app's NotionPreviewSupport.swift / NotionBlockEditing.swift.

struct NotionPageLink: Equatable, Hashable {
    let id: String
    var url: URL { URL(string: "https://www.notion.so/" + id.replacingOccurrences(of: "-", with: ""))! }
    /// Opens in the Notion app when it is installed.
    var appURL: URL { URL(string: "notion://www.notion.so/" + id.replacingOccurrences(of: "-", with: ""))! }
    private static func notionURL(_ text: String) -> URL? {
        guard text.utf16.count <= 4096, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              ["notion.so", "notion.site", "notion.com", "www.notion.com", "app.notion.com"].contains(host) || host.hasSuffix(".notion.so") || host.hasSuffix(".notion.site"),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url
    }
    static func isNotionURL(_ text: String) -> Bool { notionURL(text) != nil }
    static func linkedPage(url: String, location: String) -> Self? {
        // An explicitly linked page wins; the location is an independent fallback.
        parse(url) ?? parse(location)
    }
    static func parse(_ text: String) -> Self? {
        guard let url = notionURL(text) else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "p" })?.value
        let candidates = [query, url.lastPathComponent].compactMap { $0 }
        let pattern = #"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32})$"#
        for candidate in candidates {
            guard let range = candidate.range(of: pattern, options: .regularExpression) else { continue }
            let compact = candidate[range].replacingOccurrences(of: "-", with: "")
            let value = String(compact.prefix(8)) + "-" + String(compact.dropFirst(8).prefix(4)) + "-" + String(compact.dropFirst(12).prefix(4)) + "-" + String(compact.dropFirst(16).prefix(4)) + "-" + String(compact.suffix(12))
            if let uuid = UUID(uuidString: value) { return Self(id: uuid.uuidString.lowercased()) }
        }
        return nil
    }
}

struct NotionRichText: Decodable, Equatable {
    struct Annotations: Decodable, Equatable {
        var bold: Bool?; var italic: Bool?; var strikethrough: Bool?; var underline: Bool?; var code: Bool?; var color: String?
    }
    struct TextValue: Decodable { struct Link: Decodable { var url: String }; var content: String?; var link: Link? }
    var plainText: String
    var kind = "text"
    var href: String?
    var annotations: Annotations?
    enum CodingKeys: String, CodingKey { case plainText = "plain_text", href, annotations, text, type }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        plainText = try values.decodeIfPresent(String.self, forKey: .plainText) ?? values.decodeIfPresent(TextValue.self, forKey: .text)?.content ?? ""
        kind = try values.decodeIfPresent(String.self, forKey: .type) ?? "text"
        href = try values.decodeIfPresent(String.self, forKey: .href) ?? values.decodeIfPresent(TextValue.self, forKey: .text)?.link?.url
        annotations = try values.decodeIfPresent(Annotations.self, forKey: .annotations)
    }
    init(_ text: String) { plainText = text }
}

struct NotionPreviewBlock: Identifiable, Equatable {
    static let editableTypes: Set<String> = ["paragraph", "heading_1", "heading_2", "heading_3", "bulleted_list_item", "numbered_list_item", "to_do", "quote", "callout", "code", "toggle"]
    let id: String
    let type: String
    let text: [NotionRichText]
    let depth: Int
    let checked: Bool
    let number: Int
    var lastEdited: String? = nil
    /// Only plain text runs with default colors and web links can round-trip
    /// through the editor without losing mentions, equations or colors.
    var canEdit: Bool {
        Self.editableTypes.contains(type)
            && text.allSatisfy { $0.kind == "text" && ($0.annotations?.color == nil || $0.annotations?.color == "default") && ($0.href == nil || ["https", "http"].contains(URL(string: $0.href!)?.scheme?.lowercased() ?? "")) }
    }
    var plainText: String { text.map(\.plainText).joined() }
}

struct NotionPreviewDocument: Equatable {
    let pageID: String
    let title: String
    let emoji: String?
    let blocks: [NotionPreviewBlock]
    let truncated: Bool
    let fetchedAt: Date
}

enum NotionPreviewError: LocalizedError {
    case connection, access, rateLimit, unavailable, malformed, keychain, writeAccess, conflict, tooLong, unsupportedEdit, createAccess, creationUncertain, noTasksDestination
    var errorDescription: String? {
        switch self {
        case .createAccess: return "This connection can’t create tasks. Give it access to your Tasks database and enable Insert content in Notion."
        case .noTasksDestination: return "Add your Tasks data-source ID in Settings › Notion to create tasks."
        case .creationUncertain: return "Notion may have created the task, but its response didn’t arrive. Check your Tasks database and paste the page’s link here before creating another."
        case .connection: return "Notion didn’t accept this token. Connect again with a valid access token."
        case .access: return "This page isn’t accessible to the Notion connection. Check its access, or share the page with your integration."
        case .rateLimit: return "Notion is busy. Try refreshing the preview shortly."
        case .unavailable: return "Couldn’t reach Notion. Check your connection and try again."
        case .malformed: return "Notion returned a page format Sunshine couldn’t read. Open the page in Notion."
        case .unsupportedEdit: return "This formatting can’t be saved here. Remove attached objects and use web links, or edit this content in Notion."
        case .writeAccess: return "This connection can read the page but can’t edit it. Enable Update content access for the connection in Notion, then try again."
        case .conflict: return "This text changed in Notion after it loaded. Your edits are still here. Copy them before discarding and refreshing the page."
        case .tooLong: return "This text is too large to save as one Notion block. Split it into smaller paragraphs in Notion."
        case .keychain: return "Couldn’t save the connection in your iPhone’s Keychain. Please try again."
        }
    }
}

// MARK: - Credentials

protocol NotionCredentialStorage {
    func read() -> String?
    func save(_ value: String) throws
    func remove() throws
}

/// The access token lives only in this device's Keychain: never in preferences,
/// bank records, iCloud Keychain or backups.
struct NotionKeychain: NotionCredentialStorage {
    static let service = "Sunshine Notion"
    static let account = "notion-access-token"
    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }
    func read() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return nil }
        return value
    }
    func save(_ value: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8),
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add.merge(attributes) { $1 }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NotionPreviewError.keychain }
    }
    func remove() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NotionPreviewError.keychain }
    }
}

// MARK: - Search, editing and linking values

struct NotionPageSearchResult: Identifiable, Equatable {
    let link: NotionPageLink
    let title: String
    let emoji: String?
    let inTasks: Bool
    var id: String { link.id }
}

struct NotionPageSearchBatch {
    let results: [NotionPageSearchResult]
    let nextCursor: String?
}

struct NotionBlockUpdate {
    let original: NotionPreviewBlock
    let richText: Data
    let checked: Bool
    static func normalized(_ spans: [NotionRichText]) throws -> Data {
        let runs = spans.map { span -> [String: Any] in
            var text: [String: Any] = ["content": span.plainText]
            if let href = span.href { text["link"] = ["url": href] }
            return ["type": "text", "text": text, "annotations": ["bold": span.annotations?.bold ?? false, "italic": span.annotations?.italic ?? false, "strikethrough": span.annotations?.strikethrough ?? false, "underline": span.annotations?.underline ?? false, "code": span.annotations?.code ?? false, "color": "default"]]
        }
        return try JSONSerialization.data(withJSONObject: runs, options: .sortedKeys)
    }
}

enum NotionTaskLinking {
    /// Puts the page link in the event's URL field, keeping any ordinary link in the notes.
    static func attach(_ link: NotionPageLink, to url: inout String, notes: inout String) {
        let previous = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !previous.isEmpty, NotionPageLink.parse(previous) != link {
            if notes.range(of: "</?[a-z][^>]*>", options: [.regularExpression, .caseInsensitive]) != nil {
                let escaped = previous.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                notes += "<p>Link: " + escaped + "</p>"
            } else { notes += (notes.isEmpty ? "" : "\n\n") + "Link: " + previous }
        }
        url = link.url.absoluteString
    }
}

enum NotionSettings {
    /// The non-secret Tasks destination is configured on each device, never built in.
    static let tasksDataSourceKey = "SunshineNotionTasksDataSourceID"
    static var tasksDataSourceID: String { UserDefaults.standard.string(forKey: tasksDataSourceKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    static func isValidDataSourceID(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return UUID(uuidString: trimmed) != nil || (trimmed.count == 32 && trimmed.allSatisfy(\.isHexDigit))
    }
}
