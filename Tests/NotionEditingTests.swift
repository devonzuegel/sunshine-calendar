import Foundation
import AppKit

@MainActor enum NotionEditingTests {
    static func run() async throws -> Int {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            let ok = condition(); if !ok { FileHandle.standardError.write(Data(("FAILED: "+label+"\n").utf8)) }
            precondition(ok,label); count += 1
        }
        let pageID = "11111111-2222-3333-4444-555555555555"
        let blockID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        let childID = "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee"
        let link = NotionPageLink.parse("https://app.notion.com/p/sample/"+pageID)!
        let spans: [[String:Any]] = [
            ["type":"text","plain_text":"Hello ","annotations":["bold":true,"color":"default"]],
            ["type":"text","plain_text":"world","href":"https://example.com/plan","annotations":["italic":true,"underline":true,"strikethrough":true,"color":"default"]]
        ]
        var raw: [String:Any] = ["id":blockID,"type":"paragraph","has_children":true,"last_edited_time":"v1","paragraph":["rich_text":spans,"color":"default"]]
        let child: [String:Any] = ["id":childID,"type":"paragraph","has_children":false,"paragraph":["rich_text":[["plain_text":"Leave this nested content alone"]]]]
        var patchCount = 0, successfulWrites = 0, denyWrite = false, malformedReceipt = false
        NotionFixtureProtocol.lock.withLock {
            NotionFixtureProtocol.route = { request in
                check(request.url?.host == "api.notion.com", "Editing only sends credentials and content to the official Notion API")
                let path = request.url!.path
                var object: [String:Any]
                if request.httpMethod == "PATCH" {
                    patchCount += 1
                    check(path == "/v1/blocks/"+blockID, "Saving edits targets the selected block, never the whole page")
                    let payload = try JSONSerialization.jsonObject(with:NotionFixtureProtocol.body(request)) as! [String:Any]
                    let type = raw["type"] as! String
                    check(Set(payload.keys) == [type] && (payload[type] as? [String:Any])?["children"] == nil, "The save payload cannot replace child blocks or unrelated page content")
                    if denyWrite { return (403,Data("{}".utf8)) }
                    var content = raw[type] as! [String:Any]
                    for (key,value) in payload[type] as! [String:Any] { content[key] = value }
                    raw[type] = content; successfulWrites += 1; raw["last_edited_time"] = "saved-\(successfulWrites)"
                    if malformedReceipt { malformedReceipt = false; return (200,Data("{}".utf8)) }
                    object = raw
                } else if path == "/v1/blocks/"+blockID { object = raw }
                else if path == "/v1/pages/"+pageID { object = ["properties":["title":["title":[["plain_text":"Plan"]]]]] }
                else if path == "/v1/blocks/"+pageID+"/children" { object = ["results":[raw],"has_more":false] }
                else if path == "/v1/blocks/"+blockID+"/children" { object = ["results":[child],"has_more":false] }
                else { object = ["object":"user"] }
                return (200,try JSONSerialization.data(withJSONObject:object))
            }
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [NotionFixtureProtocol.self]
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel(); NotionFixtureProtocol.lock.withLock { NotionFixtureProtocol.route = nil } }
        let service = NotionPageService(session:session,spacing:0)
        let credentials = NotionMemoryCredentials(); credentials.value = "test-only-notion-token"
        let connection = NotionConnection(storage:credentials,service:service)
        let preview = NotionPreviewModel(service:service)
        await preview.load(link,connection:connection)
        let original = preview.document!.blocks[0]
        check(original.canEdit && original.lastEdited == "v1", "Editable text keeps its original Notion modification marker")
        let attributed = NotionTextEditing.attributed(original)
        let roundtrip = try JSONSerialization.jsonObject(with:NotionTextEditing.payload(attributed)) as! [[String:Any]]
        check(roundtrip.map { ($0["text"] as! [String:Any])["content"] as! String }.joined() == "Hello world", "Inline editor retains the complete paragraph text")
        check((roundtrip[0]["annotations"] as! [String:Any])["bold"] as? Bool == true && (roundtrip.last!["annotations"] as! [String:Any])["italic"] as? Bool == true, "Bold and italic survive the native editor round trip")
        check((roundtrip.last!["annotations"] as! [String:Any])["underline"] as? Bool == true && (roundtrip.last!["annotations"] as! [String:Any])["strikethrough"] as? Bool == true && ((roundtrip.last!["text"] as! [String:Any])["link"] as! [String:String])["url"] == "https://example.com/plan", "Editing preserves underline, strikethrough, and existing hyperlinks")
        let literal = "*literal* <p>not HTML</p> 🌞"
        let literalRuns = try JSONSerialization.jsonObject(with:NotionTextEditing.payload(NSAttributedString(string:literal))) as! [[String:Any]]
        check((literalRuns[0]["text"] as! [String:Any])["content"] as? String == literal, "Notion editing never interprets literal Markdown or HTML as different text")
        let long = String(repeating:"🌞",count:3000)
        let longRuns = try JSONSerialization.jsonObject(with:NotionTextEditing.payload(NSAttributedString(string:long))) as! [[String:Any]]
        let chunks = longRuns.map { ($0["text"] as! [String:Any])["content"] as! String }
        check(chunks.joined() == long && chunks.allSatisfy { $0.utf16.count <= 1800 }, "Long Unicode text is chunked without splitting scalar values or exceeding Notion limits")
        var special = original.text[0]; special.kind = "mention"
        check(!NotionPreviewBlock(id:blockID,type:"paragraph",text:[special],depth:0,checked:false,number:0).canEdit, "Mention blocks remain intact instead of being flattened to plain text")
        special = original.text[0]; special.annotations?.color = "red"
        check(!NotionPreviewBlock(id:blockID,type:"paragraph",text:[special],depth:0,checked:false,number:0).canEdit, "Unsupported colored text is preserved for editing in Notion")
        check(!NotionPreviewBlock(id:blockID,type:"image",text:[],depth:0,checked:false,number:0).canEdit, "Image blocks cannot be replaced by a text save")
        preview.beginEdit(original)
        check(preview.edit?.changed == false && patchCount == 0, "Entering editing mode does not send writes")
        let edited = NSMutableAttributedString(attributedString:preview.edit!.text)
        edited.replaceCharacters(in:NSRange(location:0,length:5),with:"Goodbye")
        preview.edit?.text = edited
        check(preview.edit?.changed == true && patchCount == 0, "Typing stays local until Save to Notion is clicked")
        await preview.load(link,connection:connection,force:true)
        check(preview.edit?.text.string == "Goodbye world", "Refreshing cannot silently replace an unsaved Notion draft")
        await preview.saveEdit(connection:connection)
        if preview.edit != nil { FileHandle.standardError.write(Data(("Notion fixture save result: "+(preview.editError ?? "No error")+"; PATCH attempts: "+String(patchCount)+"\n").utf8)) }
        check(preview.edit == nil && preview.status == "Saved to Notion" && successfulWrites == 1, "An explicit save updates Notion and exits the block editor")
        check(preview.document!.blocks[0].plainText == "Goodbye world" && preview.document!.blocks[1].plainText == "Leave this nested content alone", "Saving changes only the edited block while retaining nested page content")
        preview.beginEdit(preview.document!.blocks[0])
        preview.edit?.text = NSAttributedString(string:"My pending change")
        raw["last_edited_time"] = "changed-remotely"
        let beforeConflict = patchCount
        await preview.saveEdit(connection:connection)
        check(patchCount == beforeConflict && preview.edit?.text.string == "My pending change" && preview.editError?.contains("changed in Notion") == true, "Concurrent changes are detected before writing and the user's draft stays available")
        preview.discardEdit(); await preview.load(link,connection:connection,force:true)
        preview.beginEdit(preview.document!.blocks[0]); preview.edit?.text = NSAttributedString(string:"Write permission test")
        denyWrite = true
        await preview.saveEdit(connection:connection)
        check(preview.edit != nil && !preview.saving && preview.editError?.contains("Update content") == true, "Read-only connections get an actionable permission error without losing the edit")
        denyWrite = false; preview.discardEdit(); await preview.load(link,connection:connection,force:true)
        preview.beginEdit(preview.document!.blocks[0]); preview.edit?.text = NSAttributedString(string:"Saved despite a lost receipt")
        malformedReceipt = true
        await preview.saveEdit(connection:connection)
        let afterLostReceipt = patchCount
        check(preview.edit != nil, "A lost save receipt retains the local draft")
        await preview.saveEdit(connection:connection)
        check(patchCount == afterLostReceipt && preview.edit == nil, "Retrying an already-applied save reads it back without sending another write")
        raw = ["id":blockID,"type":"to_do","has_children":true,"last_edited_time":"todo-initial","to_do":["rich_text":[["plain_text":"Finish planning"]],"checked":false]]
        await preview.load(link,connection:connection,force:true)
        preview.beginEdit(preview.document!.blocks[0]); preview.edit?.checked = true
        await preview.saveEdit(connection:connection)
        check(preview.document!.blocks[0].checked && preview.document!.blocks[0].plainText == "Finish planning", "Checkbox changes save without changing the task text")
        raw = ["id":blockID,"type":"paragraph","has_children":false,"last_edited_time":"clear-initial","paragraph":["rich_text":[["plain_text":"Clear this text"]]]]
        await preview.load(link,connection:connection,force:true)
        preview.beginEdit(preview.document!.blocks[0]); preview.edit?.text = NSAttributedString(string:"")
        await preview.saveEdit(connection:connection)
        check(preview.edit == nil && preview.document!.blocks[0].plainText.isEmpty, "Clearing a paragraph is saved as an empty block without deleting it")
        return count
    }
}
