import Foundation
import AppKit

final class NotionFixtureProtocol: URLProtocol {
    static let lock = NSLock()
    static var route: ((URLRequest) throws -> (Int,Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = Self.lock.withLock { Self.route }
            let (status,data) = try handler!(request)
            let response = HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self,didFailWithError:error) }
    }
    static func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data(), buffer = [UInt8](repeating:0,count:4096)
        while true {
            let count = stream.read(&buffer,maxLength:buffer.count)
            if count <= 0 { break }
            result.append(contentsOf:buffer.prefix(count))
        }
        return result
    }
    override func stopLoading() {}
}
final class NotionMemoryCredentials: NotionCredentialStorage {
    var value: String?
    var writes = 0
    func read() -> String? { value }
    func save(_ value: String) throws { self.value = value; writes += 1 }
    func remove() throws { value = nil }
}
@MainActor enum NotionPreviewTests {
    static func run() async throws -> Int {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            let ok = condition(); if !ok { FileHandle.standardError.write(Data(("FAILED: "+label+"\n").utf8)) }
            precondition(ok,label); count += 1
        }
        let compact = "11111111222233334444555555555555"
        let pageID = "11111111-2222-3333-4444-555555555555"
        let link = NotionPageLink.parse("https://www.notion.so/Party-"+compact+"?source=copy_link")!
        check(link.id == pageID, "Notion links accept titled page URLs and normalize the page ID")
        for url in ["https://www.notion.so/"+pageID,"https://team.notion.site/Party-"+compact,"https://notion.so/workspace?p="+compact] {
            check(NotionPageLink.parse(url)?.id == pageID, "Notion links accept supported page URL forms")
        }
        for url in ["http://notion.so/"+compact,"https://notion.so.evil.example/"+compact,"https://example.com/"+compact,"https://user:password@notion.so/"+compact,"https://notion.so/not-a-page",""] {
            check(NotionPageLink.parse(url) == nil, "Invalid or spoofed Notion links do not start authenticated requests")
        }
        for url in ["https://app.notion.com/p/sample/Project-notes-"+compact,"https://app.notion.com/p/"+pageID,"https://www.notion.com/Party-"+compact,"https://notion.com/Party-"+compact,"https://app.notion.com/p/sample/Party-"+compact+"?pvs=4#section","https://app.notion.com/p/sample/Party-"+compact+"?p=invalid"] {
            check(NotionPageLink.parse(url)?.id == pageID, "Current notion.com page URLs open the same inline preview")
        }
        check(NotionPageLink.isNotionURL("https://app.notion.com/p/sample/custom-slug") && NotionPageLink.parse("https://app.notion.com/p/sample/custom-slug") == nil, "Notion URLs without a page ID show a helpful fallback instead of silently disappearing")
        check(NotionPageLink.parse("https://app.notion.com.evil.example/p/"+compact) == nil && !NotionPageLink.isNotionURL("https://app.notion.com.evil.example/p/"+compact), "New Notion host support rejects lookalike domains")
        let locationURL = "https://app.notion.com/p/sample/Project-notes-"+compact
        check(NotionPageLink.linkedPage(url:"",location:locationURL) == link, "Notion page previews recognize the location field")
        check(NotionPageLink.linkedPage(url:"https://example.com/meeting",location:locationURL) == link, "A Notion location works alongside an unrelated event URL")
        check(NotionPageLink.linkedPage(url:link.url.absoluteString,location:locationURL) == link, "The same page in both fields resolves to a single preview")
        check(NotionPageLink.linkedPage(url:link.url.absoluteString,location:"Community garden") == link, "A physical location does not interfere with the linked Notion page")
        check(NotionPageLink.linkedPage(url:"",location:"Community garden") == nil, "Ordinary addresses do not create Notion previews")
        check(link.url.absoluteString == "https://www.notion.so/"+compact, "Opening Notion uses a canonical URL without copied query parameters")
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [NotionFixtureProtocol.self]
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel(); NotionFixtureProtocol.lock.withLock { NotionFixtureProtocol.route = nil } }
        let service = NotionPageService(session:session,spacing:0)
        let token = "test-only-notion-token"
        let nested = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        func text(_ value: String) -> [String:Any] { ["plain_text":value,"annotations":["bold":true]] }
        func block(_ id: String, _ type: String, _ value: String, children: Bool = false) -> [String:Any] {
            ["id":id,"type":type,"has_children":children,type:["rich_text":[text(value)],"checked":true]]
        }
        var requests = 0
        NotionFixtureProtocol.lock.withLock {
            NotionFixtureProtocol.route = { request in
                check(request.httpMethod == "GET" && request.url?.host == "api.notion.com", "Notion preview only reads from the official API")
                check(request.value(forHTTPHeaderField:"Authorization") == "Bearer "+token && request.value(forHTTPHeaderField:"Notion-Version") == "2025-09-03", "Notion requests keep authentication in headers and pin the API version")
                requests += 1
                let path = request.url!.path
                var result: [String:Any]
                if path == "/v1/users/me" { result = ["object":"user","id":"sample-user"] }
                else if path == "/v1/pages/"+pageID {
                    result = ["properties":["Name":["title":[text("Garden party")]]],"icon":["emoji":"🌳"]]
                } else if path == "/v1/blocks/"+nested+"/children" {
                    result = ["results":[block("nested-checkbox","to_do","Pick a date"),block("nested-paragraph","paragraph","A longer paragraph that is preserved in full.")],"has_more":false]
                } else if request.url!.query?.contains("start_cursor=next-batch") == true {
                    result = ["results":[block("number-one","numbered_list_item","Invite friends"),block("number-two","numbered_list_item","Make the reel"),block("last-paragraph","paragraph","Final page of content")],"has_more":false]
                } else {
                    result = ["results":[block("heading","heading_1","Party plan"),block(nested,"bulleted_list_item","Ideas",children:true)],"has_more":true,"next_cursor":"next-batch"]
                }
                return (200,try JSONSerialization.data(withJSONObject:result))
            }
        }
        let credentialID = UUID()
        let beforeMetadata = requests
        let cardTitle = try await service.pageTitle(link,token:token,credentialID:credentialID)
        check(cardTitle == "Garden party" && requests == beforeMetadata+1, "Card title lookup fetches only metadata, without loading page blocks")
        let document = try await service.load(link,token:token,credentialID:credentialID)
        check(document.title == "Garden party" && document.emoji == "🌳", "Notion preview reads page title and emoji")
        check(document.blocks.map(\.plainText) == ["Party plan","Ideas","Pick a date","A longer paragraph that is preserved in full.","Invite friends","Make the reel","Final page of content"], "Long previews paginate and preserve nested blocks in reading order")
        check(document.blocks[2].depth == 1 && document.blocks[2].checked && document.blocks[2].type == "to_do", "Nested checkboxes retain their checked state and indentation")
        check(document.blocks[4].number == 1 && document.blocks[5].number == 2, "Numbered lists retain their sequence")
        check(document.blocks.first?.text.first?.annotations?.bold == true && !document.truncated, "Rich-text emphasis survives decoding without truncating normal pages")
        let beforeCache = requests
        _ = try await service.load(link,token:token,credentialID:credentialID)
        check(requests == beforeCache, "Opening the same preview reuses its one-minute memory cache")
        _ = try await service.load(link,token:token,credentialID:credentialID,force:true)
        check(requests > beforeCache, "Refresh fetches the latest Notion page instead of reusing cached content")
        let storage = NotionMemoryCredentials()
        let connection = NotionConnection(storage:storage,service:service)
        await connection.connect(token)
        check(connection.connected && storage.value == token && storage.writes == 1, "Connection validates the token before saving it through credential storage")
        let labels = NotionCardTitles()
        check(labels.title(for:link) == "Notion page", "Unloaded card labels never expose raw page IDs")
        let beforeLabels = requests
        labels.prefetch([link,link],connection:connection,service:service)
        labels.prefetch([link],connection:connection,service:service)
        for _ in 0..<200 {
            if labels.title(for:link) == "Garden party" { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        check(labels.title(for:link) == "Garden party" && requests == beforeLabels+1, "Repeated card requests coalesce into one metadata fetch")
        labels.prefetch([link],connection:connection,service:service)
        check(requests == beforeLabels+1, "Scrolling reuses cached card titles")
        labels.record(link.id,title:" Updated\npage ")
        check(labels.title(for:link) == "Updated page", "Preview refreshes update clean single-line card titles")
        labels.record(document)
        check(labels.body(for:link).contains("1. Invite friends") && labels.body(for:link).contains("2. Make the reel"), "Card bodies preserve numbered Notion lists")
        check(labels.body(for:link).contains("  ☑ Pick a date") && labels.body(for:link).contains("• Ideas"), "Card bodies preserve nested lists and checkbox states")
        check(labels.notes(local:"<p>Local event notes</p>",link:link).contains("Local event notes") && labels.notes(local:"",link:link).contains("Party plan"), "Notion body previews keep local event notes and work without local notes")
        let revision = labels.revision
        var changedBlocks = document.blocks
        changedBlocks.append(NotionPreviewBlock(id:"new-line",type:"paragraph",text:[NotionRichText("New page text")],depth:0,checked:false,number:0))
        labels.record(NotionPreviewDocument(pageID:document.pageID,title:document.title,emoji:document.emoji,blocks:changedBlocks,truncated:false,fetchedAt:Date()))
        check(labels.revision > revision && labels.body(for:link).contains("New page text"), "A changed body repaints cards even when its page title is unchanged")
        labels.clear()
        check(labels.title(for:link) == "Notion page" && labels.body(for:link).isEmpty, "Clearing connection metadata removes private page titles and bodies")
        let bodyLabels = NotionCardTitles()
        bodyLabels.prefetch([link,link],includeBody:true,connection:connection,service:service)
        for _ in 0..<200 {
            if !bodyLabels.body(for:link).isEmpty { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        check(bodyLabels.body(for:link).contains("Invite friends"), "Card bodies load in the background without opening an event editor")
        let beforeBodyReuse = requests
        bodyLabels.prefetch([link],includeBody:true,connection:connection,service:service)
        check(requests == beforeBodyReuse, "Repeated card renders reuse cached page bodies")
        let preview = NotionPreviewModel(service:service)
        await preview.load(link,connection:connection)
        check(preview.document?.title == document.title && !preview.loading && preview.error == nil, "The preview model displays a fully loaded document")
        check(NotionCardTitles.shared.body(for:link).contains("Invite friends"), "Opening a full page immediately refreshes the event rectangle body")
        connection.disconnect()
        await preview.load(link,connection:connection)
        check(!connection.connected && storage.value == nil && preview.document == nil, "Disconnect clears credentials and removes private page content from the reader")
        check(NotionCardTitles.shared.body(for:link).isEmpty, "Disconnect removes private page bodies from calendar cards")
        NotionFixtureProtocol.lock.withLock { NotionFixtureProtocol.route = { _ in (401,Data("{}".utf8)) } }
        await connection.connect(token)
        check(!connection.connected && storage.value == nil && connection.error != nil && storage.writes == 1, "Invalid tokens are never saved")
        NotionFixtureProtocol.lock.withLock { NotionFixtureProtocol.route = { _ in (404,Data("{}".utf8)) } }
        do { _ = try await service.load(link,token:token,credentialID:UUID(),force:true); check(false,"Inaccessible pages must fail") }
        catch { check(error.localizedDescription.contains("access"), "Missing/private pages explain connection access rather than claiming the event was deleted") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notion-bank-tests-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let bank = EventBankStore(folder:folder,watch:false)
        let task = BankTask(title:"Plan party",minutes:90,calendarID:"work",calendarTitle:"Work",account:"Preview",notes:"Local notes stay separate",url:link.url.absoluteString)
        try bank.save(task)
        check(EventBankStore(folder:folder,watch:false).tasks.first?.url == task.url, "Notion page links survive bank storage and reloading")
        let data = try JSONEncoder().encode(task)
        var legacy = try JSONSerialization.jsonObject(with:data) as! [String:Any]; legacy.removeValue(forKey:"url")
        let decoded = try JSONDecoder().decode(BankTask.self,from:JSONSerialization.data(withJSONObject:legacy))
        check(decoded.url == nil && decoded.notes == task.notes, "Existing bank records without a URL remain backward compatible")
        let model = CalendarModel(bank:bank,reconnectIfAuthorized:false)
        let original = model.palettePreviewEvents.first!
        model.edit(original); var draft = model.draft!; draft.url = link.url.absoluteString; draft.notes = "Keep event notes"
        check(model.save(draft), "Linked events save normally")
        model.draft = nil
        model.edit(model.entries.first(where:{$0.id == original.id})!)
        check(model.draft?.url == draft.url && model.draft?.notes == "Keep event notes", "Reopening a linked event preserves its page URL and local notes")
        let locationDraft = model.draft!
        var inLocation = locationDraft
        inLocation.url = "https://example.com/meeting"; inLocation.location = locationURL
        check(model.save(inLocation), "An event saves a Notion location alongside its normal URL")
        model.draft = nil; model.edit(model.entries.first(where:{$0.id == original.id})!)
        check(model.draft?.location == locationURL && model.draft?.url == "https://example.com/meeting", "Notion location detection preserves both original fields after saving")
        check(NotionPageLink.linkedPage(url:model.draft!.url,location:model.draft!.location) == link, "A reopened event still resolves the page from its location")
        _ = model.save(locationDraft)
        model.draft = nil
        check(model.moveEventsToBank([original.id]), "Linked calendar events can move into the bank")
        check(bank.tasks.contains { $0.title == original.title && $0.url == draft.url && $0.notes == draft.notes }, "Moving to the bank preserves the Notion link separately from notes")
        model.undo()
        check(model.entries.contains { $0.id == original.id && $0.url == draft.url }, "Undoing the bank transfer restores the linked event")
        return count
    }
}
