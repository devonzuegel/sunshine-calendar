import Foundation
import Security

struct NotionPageLink: Equatable, Hashable {
    let id: String
    var url: URL { URL(string:"https://www.notion.so/"+id.replacingOccurrences(of:"-",with:""))! }
    private static func notionURL(_ text: String) -> URL? {
        guard text.utf16.count <= 4096, let url = URL(string:text.trimmingCharacters(in:.whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              ["notion.so","notion.site","notion.com","www.notion.com","app.notion.com"].contains(host) || host.hasSuffix(".notion.so") || host.hasSuffix(".notion.site"),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url
    }
    static func isNotionURL(_ text: String) -> Bool { notionURL(text) != nil }
    static func linkedPage(url: String, location: String) -> Self? {
        // Keep an explicitly linked page first; location is an independent
        // fallback, so a normal event URL need not be replaced or moved.
        parse(url) ?? parse(location)
    }
    static func parse(_ text: String) -> Self? {
        guard let url = notionURL(text) else { return nil }
        let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{ $0.name == "p" })?.value
        let candidates = [query,url.lastPathComponent].compactMap { $0 }
        let pattern = #"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32})$"#
        for candidate in candidates {
            guard let range = candidate.range(of:pattern,options:.regularExpression) else { continue }
            let compact = candidate[range].replacingOccurrences(of:"-",with:"")
            let value = String(compact.prefix(8))+"-"+String(compact.dropFirst(8).prefix(4))+"-"+String(compact.dropFirst(12).prefix(4))+"-"+String(compact.dropFirst(16).prefix(4))+"-"+String(compact.suffix(12))
            if let uuid = UUID(uuidString:value) { return Self(id:uuid.uuidString.lowercased()) }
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
        let values = try decoder.container(keyedBy:CodingKeys.self)
        plainText = try values.decodeIfPresent(String.self,forKey:.plainText) ?? values.decodeIfPresent(TextValue.self,forKey:.text)?.content ?? ""
        kind = try values.decodeIfPresent(String.self,forKey:.type) ?? "text"
        href = try values.decodeIfPresent(String.self,forKey:.href) ?? values.decodeIfPresent(TextValue.self,forKey:.text)?.link?.url
        annotations = try values.decodeIfPresent(Annotations.self,forKey:.annotations)
    }
    init(_ text: String) { plainText = text }
}
struct NotionPreviewBlock: Identifiable, Equatable {
    let id: String
    let type: String
    let text: [NotionRichText]
    let depth: Int
    let checked: Bool
    let number: Int
    var lastEdited: String? = nil
    var canEdit: Bool {
        ["paragraph","heading_1","heading_2","heading_3","bulleted_list_item","numbered_list_item","to_do","quote","callout","code","toggle"].contains(type)
            && text.allSatisfy { $0.kind == "text" && ($0.annotations?.color == nil || $0.annotations?.color == "default") && ($0.href == nil || ["https","http"].contains(URL(string:$0.href!)?.scheme?.lowercased() ?? "")) }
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
    case connection, access, rateLimit, unavailable, malformed, keychain, writeAccess, conflict, tooLong, unsupportedEdit, createAccess, creationUncertain
    var errorDescription: String? {
        switch self {
        case .createAccess: return "This connection can’t create tasks. Give it access to All Tasks and enable Insert content in Notion."
        case .creationUncertain: return "Notion may have created the task, but its response didn’t arrive. Check All Tasks and paste the page’s link here before creating another."
        case .connection: return "Notion didn’t accept this token. Connect again with a valid access token."
        case .access: return "This page isn’t accessible to the Notion connection. Check its access, or share the page with your integration."
        case .rateLimit: return "Notion is busy. Try refreshing the preview shortly."
        case .unavailable: return "Couldn’t reach Notion. Check your connection and try again."
        case .malformed: return "Notion returned a page format Sunshine couldn’t read. Open the page in Notion."
        case .unsupportedEdit: return "This formatting can’t be saved here. Remove attached objects and use web links, or edit this content in Notion."
        case .writeAccess: return "This connection can read the page but can’t edit it. Enable Update content access for the connection in Notion, then try again."
        case .conflict: return "This text changed in Notion after it loaded. Your edits are still here. Copy them before discarding and refreshing the page."
        case .tooLong: return "This text is too large to save as one Notion block. Split it into smaller paragraphs in Notion."
        case .keychain: return "Couldn’t save the connection in your Mac’s Keychain. Please try again."
        }
    }
}
protocol NotionCredentialStorage {
    func read() -> String?
    func save(_ value: String) throws
    func remove() throws
}
struct NotionKeychain: NotionCredentialStorage {
    func read() -> String? {
        guard let result = try? NotionKeychainTransport.perform("read"), result.0 == errSecSuccess else { return nil }
        return result.1
    }
    func save(_ value: String) throws {
        let result = try NotionKeychainTransport.perform("save",token:value)
        guard result.0 == errSecSuccess else { throw NotionPreviewError.keychain }
    }
    func remove() throws {
        let result = try NotionKeychainTransport.perform("remove")
        guard result.0 == errSecSuccess || result.0 == errSecItemNotFound else { throw NotionPreviewError.keychain }
    }
}

private struct NotionKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
private struct NotionRawBlock: Decodable {
    struct Content: Decodable {
        var rich_text: [NotionRichText]?
        var caption: [NotionRichText]?
        var title: String?
        var checked: Bool?
        var cells: [[NotionRichText]]?
        var url: String?
        var expression: String?
    }
    let id: String
    let type: String
    let hasChildren: Bool
    let lastEdited: String?
    let content: Content?
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:NotionKey.self)
        id = try values.decode(String.self,forKey:NotionKey("id"))
        type = try values.decode(String.self,forKey:NotionKey("type"))
        hasChildren = try values.decodeIfPresent(Bool.self,forKey:NotionKey("has_children")) ?? false
        lastEdited = try values.decodeIfPresent(String.self,forKey:NotionKey("last_edited_time"))
        content = try? values.decode(Content.self,forKey:NotionKey(type))
    }
    func preview(depth: Int, number: Int) -> NotionPreviewBlock? {
        if ["column_list","column","table"].contains(type) { return nil }
        var text = content?.rich_text ?? []
        if type == "child_page" { text = [NotionRichText(content?.title ?? "Linked page")] }
        if type == "table_row" {
            let row = (content?.cells ?? []).map { $0.map(\.plainText).joined() }.joined(separator:"  ·  ")
            text = [NotionRichText(row)]
        }
        if type == "equation" { text = [NotionRichText(content?.expression ?? "Equation")] }
        if text.isEmpty, let caption = content?.caption, !caption.isEmpty { text = caption }
        if text.isEmpty, let url = content?.url { text = [NotionRichText(url)] }
        let supported = ["paragraph","heading_1","heading_2","heading_3","bulleted_list_item","numbered_list_item","to_do","quote","callout","code","toggle","divider","child_page","table_row","equation"]
        if !supported.contains(type) { text.insert(NotionRichText("["+type.replacingOccurrences(of:"_",with:" ").capitalized+"] "),at:0) }
        if text.isEmpty && type != "divider" && !["paragraph","heading_1","heading_2","heading_3","bulleted_list_item","numbered_list_item","to_do","quote","callout","code","toggle"].contains(type) { return nil }
        return NotionPreviewBlock(id:id,type:type,text:text,depth:min(depth,6),checked:content?.checked ?? false,number:number,lastEdited:lastEdited)
    }
}
private struct NotionBlockPage: Decodable {
    let results: [NotionRawBlock]
    let has_more: Bool
    let next_cursor: String?
}
private struct NotionPageMetadata: Decodable {
    struct Property: Decodable { var title: [NotionRichText]? }
    struct Icon: Decodable { var emoji: String? }
    let properties: [String:Property]
    let icon: Icon?
    var title: String { properties.values.compactMap(\.title).first?.map(\.plainText).joined() ?? "Notion page" }
}
private final class NotionNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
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
protocol NotionPageSearching {
    func searchPages(query: String, cursor: String?, token: String) async throws -> NotionPageSearchBatch
}
actor NotionPageService: NotionPageSearching {
    static let shared = NotionPageService()
    private let session: URLSession
    private var cache: [String:NotionPreviewDocument] = [:]
    private var cacheEpoch = 0
    private var writingBlocks = Set<String>()
    private var lastRequest = Date.distantPast
    private let spacing: TimeInterval
    init(session: URLSession? = nil, spacing: TimeInterval = 0.35) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = session ?? URLSession(configuration:config,delegate:NotionNoRedirect(),delegateQueue:nil)
        self.spacing = spacing
    }
    func clearCache() { cache = [:]; cacheEpoch += 1 }
    func validate(token: String) async throws { _ = try await request("users/me",token:token) }
    func searchPages(query: String, cursor: String? = nil, token: String) async throws -> NotionPageSearchBatch {
        let query = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard query.utf16.count <= 1000 else { throw NotionPreviewError.tooLong }
        var parameters: [String:Any] = ["filter":["property":"object","value":"page"],
            "sort":["direction":"descending","timestamp":"last_edited_time"],"page_size":20]
        if !query.isEmpty { parameters["query"] = query }
        if let cursor { parameters["start_cursor"] = cursor }
        let data = try await request("search",token:token,method:"POST",body:JSONSerialization.data(withJSONObject:parameters))
        try Task.checkCancellation()
        guard let response = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let pages = response["results"] as? [[String:Any]] else { throw NotionPreviewError.malformed }
        let destination = Self.tasksDataSourceID.replacingOccurrences(of:"-",with:"").lowercased()
        var seen = Set<String>()
        let results = pages.compactMap { page -> NotionPageSearchResult? in
            guard page["object"] as? String == "page", page["archived"] as? Bool != true,
                  page["is_archived"] as? Bool != true, page["in_trash"] as? Bool != true,
                  let rawID = page["id"] as? String, let id = UUID(uuidString:rawID)?.uuidString.lowercased(),
                  seen.insert(id).inserted else { return nil }
            let properties = page["properties"] as? [String:[String:Any]] ?? [:]
            let runs = properties.values.first(where:{ $0["type"] as? String == "title" || $0["title"] != nil })?["title"] as? [[String:Any]] ?? []
            let title = runs.map { $0["plain_text"] as? String ?? ($0["text"] as? [String:Any])?["content"] as? String ?? "" }.joined().trimmingCharacters(in:.whitespacesAndNewlines)
            let parent = page["parent"] as? [String:Any] ?? [:]
            let parentID = (parent["data_source_id"] as? String ?? "").replacingOccurrences(of:"-",with:"").lowercased()
            let icon = page["icon"] as? [String:Any]
            return NotionPageSearchResult(link:NotionPageLink(id:id),title:title.isEmpty ? "Untitled" : title,
                emoji:icon?["emoji"] as? String,inTasks:!destination.isEmpty && parentID == destination)
        }
        return NotionPageSearchBatch(results:results,nextCursor:response["has_more"] as? Bool == true ? response["next_cursor"] as? String : nil)
    }

    private func request(_ path: String, cursor: String? = nil, token: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        try Task.checkCancellation()
        let slot = max(Date(),lastRequest.addingTimeInterval(spacing)); lastRequest = slot
        let wait = slot.timeIntervalSinceNow
        if wait > 0 { try await Task.sleep(nanoseconds:UInt64(wait*1_000_000_000)) }
        var url = URLComponents(string:"https://api.notion.com/v1/"+path)!
        if path.hasSuffix("/children") {
            url.queryItems = [URLQueryItem(name:"page_size",value:"100")]
            if let cursor { url.queryItems!.append(URLQueryItem(name:"start_cursor",value:cursor)) }
        }
        var request = URLRequest(url:url.url!); request.timeoutInterval = 15
        request.httpMethod = method; request.httpBody = body
        if body != nil { request.setValue("application/json",forHTTPHeaderField:"Content-Type") }
        request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        request.setValue("2025-09-03",forHTTPHeaderField:"Notion-Version")
        for attempt in 0..<3 {
            let data: Data; let response: URLResponse
            do { (data,response) = try await session.data(for:request) }
            catch { if Task.isCancelled { throw CancellationError() }; throw NotionPreviewError.unavailable }
            guard let response = response as? HTTPURLResponse else { throw NotionPreviewError.unavailable }
            switch response.statusCode {
            case 200..<300:
                guard data.count <= 4_000_000 else { throw NotionPreviewError.malformed }
                return data
            case 401: throw NotionPreviewError.connection
            case 403: throw method == "PATCH" ? NotionPreviewError.writeAccess : (method == "POST" && path == "pages" ? NotionPreviewError.createAccess : NotionPreviewError.access)
            case 404: throw NotionPreviewError.access
            case 409: throw NotionPreviewError.conflict
            case 429:
                guard attempt < 2 else { throw NotionPreviewError.rateLimit }
                let delay = min(10,max(1,Double(response.value(forHTTPHeaderField:"Retry-After") ?? "1") ?? 1))
                try await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000))
            default: throw NotionPreviewError.unavailable
            }
        }
        throw NotionPreviewError.unavailable
    }
    private final class Budget {
        var blocks = 0; var requests = 0; var truncated = false; var visited = Set<String>()
        let maxBlocks: Int; let maxRequests: Int; let maxDepth: Int
        init(maxBlocks: Int = 1000, maxRequests: Int = 50, maxDepth: Int = 6) {
            self.maxBlocks = maxBlocks; self.maxRequests = maxRequests; self.maxDepth = maxDepth
        }
    }
    private func children(_ id: String, token: String, depth: Int, budget: Budget) async throws -> [NotionPreviewBlock] {
        guard depth <= budget.maxDepth, budget.blocks < budget.maxBlocks, budget.requests < budget.maxRequests, budget.visited.insert(id).inserted else { budget.truncated = true; return [] }
        var result: [NotionPreviewBlock] = [], cursor: String?, cursors = Set<String>(), number = 0
        repeat {
            guard budget.requests < budget.maxRequests else { budget.truncated = true; break }
            budget.requests += 1
            let data = try await request("blocks/"+id+"/children",cursor:cursor,token:token)
            let page: NotionBlockPage
            do { page = try JSONDecoder().decode(NotionBlockPage.self,from:data) } catch { throw NotionPreviewError.malformed }
            for block in page.results {
                guard budget.blocks < budget.maxBlocks else { budget.truncated = true; break }
                budget.blocks += 1
                number = block.type == "numbered_list_item" ? number+1 : 0
                if let preview = block.preview(depth:depth,number:number) { result.append(preview) }
                if block.hasChildren && block.type != "child_page" && block.type != "child_database" {
                    result += try await children(block.id,token:token,depth:depth+1,budget:budget)
                }
            }
            if !page.has_more { break }
            guard budget.blocks < budget.maxBlocks, let next = page.next_cursor, cursors.insert(next).inserted else { budget.truncated = true; break }
            cursor = next
        } while true
        return result
    }
    // Cards need only metadata, never the page's entire block tree.
    // This non-secret destination is configured locally, never baked into the app.
    static var tasksDataSourceID: String { UserDefaults.standard.string(forKey:"SunshineNotionTasksDataSourceID") ?? "" }
    func createTask(title: String, notes: String, token: String) async throws -> NotionPageLink {
        let title = title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty, title.utf16.count <= 2000, notes.utf16.count <= 150_000 else { throw NotionPreviewError.tooLong }
        let destination = Self.tasksDataSourceID.trimmingCharacters(in:.whitespacesAndNewlines)
        guard UUID(uuidString:destination) != nil || (destination.count == 32 && destination.allSatisfy(\.isHexDigit)) else { throw NotionPreviewError.createAccess }
        let schemaData = try await request("data_sources/"+destination,token:token)
        guard let schema = try JSONSerialization.jsonObject(with:schemaData) as? [String:Any],
              let properties = schema["properties"] as? [String:[String:Any]],
              let titleProperty = properties.first(where:{ $0.value["type"] as? String == "title" })?.key else { throw NotionPreviewError.malformed }
        var children: [[String:Any]] = []
        // Scalar-safe chunks stay below Notion's 2,000 UTF-16-unit text limit.
        var chunk = ""
        func appendChunk() {
            guard !chunk.isEmpty else { return }
            children.append(["object":"block","type":"paragraph","paragraph":["rich_text":[["type":"text","text":["content":chunk]]]]])
            chunk = ""
        }
        for scalar in notes.unicodeScalars {
            if chunk.utf16.count+scalar.utf16.count > 1800 { appendChunk() }
            chunk.unicodeScalars.append(scalar)
        }
        appendChunk()
        let body = try JSONSerialization.data(withJSONObject:[
            "parent":["type":"data_source_id","data_source_id":destination],
            "properties":[titleProperty:["title":[["type":"text","text":["content":title]]]]],
            "children":children
        ])
        let response: Data
        do { response = try await request("pages",token:token,method:"POST",body:body) }
        catch let error as NotionPreviewError {
            switch error {
            case .connection,.createAccess,.access,.rateLimit: throw error
            default: throw NotionPreviewError.creationUncertain
            }
        } catch { throw NotionPreviewError.creationUncertain }
        guard let page = try? JSONSerialization.jsonObject(with:response) as? [String:Any],
              let id = page["id"] as? String, let uuid = UUID(uuidString:id) else { throw NotionPreviewError.creationUncertain }
        return NotionPageLink(id:uuid.uuidString.lowercased())
    }
    func cardDocument(_ link: NotionPageLink, token: String, credentialID: UUID) async throws -> NotionPreviewDocument {
        if let document = cache[credentialID.uuidString+link.id], Date().timeIntervalSince(document.fetchedAt) < 60 { return document }
        let data = try await request("pages/"+link.id,token:token)
        let metadata = try JSONDecoder().decode(NotionPageMetadata.self,from:data)
        let budget = Budget(maxBlocks:100,maxRequests:6,maxDepth:3)
        let blocks = try await children(link.id,token:token,depth:0,budget:budget)
        try Task.checkCancellation()
        // A card excerpt must never replace the full editor document cache.
        return NotionPreviewDocument(pageID:link.id,title:metadata.title,emoji:metadata.icon?.emoji,blocks:blocks,truncated:budget.truncated,fetchedAt:Date())
    }
    func pageTitle(_ link: NotionPageLink, token: String, credentialID: UUID) async throws -> String {
        if let document = cache[credentialID.uuidString+link.id], Date().timeIntervalSince(document.fetchedAt) < 60 { return document.title }
        let data = try await request("pages/"+link.id,token:token)
        return try JSONDecoder().decode(NotionPageMetadata.self,from:data).title
    }
    func load(_ link: NotionPageLink, token: String, credentialID: UUID, force: Bool = false) async throws -> NotionPreviewDocument {
        let key = credentialID.uuidString+link.id
        let epoch = cacheEpoch
        if !force, let cached = cache[key], Date().timeIntervalSince(cached.fetchedAt) < 60 { return cached }
        let metadata: NotionPageMetadata
        let data = try await request("pages/"+link.id,token:token)
        do { metadata = try JSONDecoder().decode(NotionPageMetadata.self,from:data) } catch { throw NotionPreviewError.malformed }
        let budget = Budget()
        let blocks = try await children(link.id,token:token,depth:0,budget:budget)
        try Task.checkCancellation()
        let document = NotionPreviewDocument(pageID:link.id,title:metadata.title,emoji:metadata.icon?.emoji,blocks:blocks,truncated:budget.truncated,fetchedAt:Date())
        if epoch == cacheEpoch {
            if cache.count >= 24 { cache = [:] }
            cache[key] = document
        }
        return document
    }
    func update(_ change: NotionBlockUpdate, token: String) async throws -> NotionPreviewBlock {
        let original = change.original
        guard original.canEdit, UUID(uuidString:original.id) != nil else { throw NotionPreviewError.malformed }
        guard writingBlocks.insert(original.id).inserted else { throw NotionPreviewError.conflict }
        defer { writingBlocks.remove(original.id) }
        let data = try await request("blocks/"+original.id,token:token)
        let current: NotionPreviewBlock
        do {
            let raw = try JSONDecoder().decode(NotionRawBlock.self,from:data)
            guard let value = raw.preview(depth:original.depth,number:original.number) else { throw NotionPreviewError.malformed }
            current = value
        } catch { throw NotionPreviewError.malformed }
        guard current.id == original.id, current.type == original.type, current.canEdit else { throw NotionPreviewError.conflict }
        // If a prior save succeeded but its response was lost, do not write
        // again. Compare normalized rich text, not just its visible string.
        if try NotionBlockUpdate.normalized(current.text) == change.richText && current.checked == change.checked { return current }
        guard current.text == original.text, current.checked == original.checked,
              original.lastEdited == nil || current.lastEdited == original.lastEdited else { throw NotionPreviewError.conflict }
        guard let runs = try JSONSerialization.jsonObject(with:change.richText) as? [[String:Any]], runs.count <= 100 else { throw NotionPreviewError.tooLong }
        var content: [String:Any] = ["rich_text":runs]
        if original.type == "to_do" { content["checked"] = change.checked }
        let body = try JSONSerialization.data(withJSONObject:[original.type:content])
        guard body.count <= 500_000 else { throw NotionPreviewError.tooLong }
        let saved = try await request("blocks/"+original.id,token:token,method:"PATCH",body:body)
        // Even if the response is malformed, a PATCH may have succeeded.
        clearCache()
        do {
            let raw = try JSONDecoder().decode(NotionRawBlock.self,from:saved)
            guard let value = raw.preview(depth:original.depth,number:original.number), value.id == original.id, value.type == original.type else { throw NotionPreviewError.malformed }
            return value
        } catch { throw NotionPreviewError.malformed }
    }

}
