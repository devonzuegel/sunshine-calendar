import Foundation

@MainActor enum NotionTaskCreationTests {
    static func run() async throws -> Int {
        var checks = 0
        let previousDestination = UserDefaults.standard.object(forKey:"SunshineNotionTasksDataSourceID")
        UserDefaults.standard.set("11111111-2222-3333-4444-555555555555",forKey:"SunshineNotionTasksDataSourceID")
        defer { UserDefaults.standard.set(previousDestination,forKey:"SunshineNotionTasksDataSourceID") }
        func check(_ value: @autoclosure () -> Bool, _ label: String) {
        let valid = value(); if !valid { FileHandle.standardError.write(Data(("FAILED: "+label+"\n").utf8)) }
            precondition(valid,label); checks += 1
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [NotionFixtureProtocol.self]
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel(); NotionFixtureProtocol.lock.withLock { NotionFixtureProtocol.route = nil } }
        let service = NotionPageService(session:session,spacing:0)
        let credentials = NotionMemoryCredentials(); credentials.value = "test-only-create-token"
        let connection = NotionConnection(storage:credentials,service:service)
        let pageID = "11111111-2222-3333-4444-555555555555"
        var posts = 0, status = 200
        var payload: [String:Any] = [:]
        // Search is metadata-only, uses the connected token, and never creates a page.
        var searchRequests = 0
        let searchID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        NotionFixtureProtocol.lock.withLock {
            NotionFixtureProtocol.route = { request in
                searchRequests += 1
                check(request.httpMethod == "POST" && request.url?.path == "/v1/search", "Page search uses Notion's read-only search endpoint")
                check(request.value(forHTTPHeaderField:"Authorization") == "Bearer test-only-search-token", "Search uses the supplied connection rather than another account")
                let body = try JSONSerialization.jsonObject(with:NotionFixtureProtocol.body(request)) as! [String:Any]
                check((body["filter"] as? [String:String])?["value"] == "page" && body["query"] as? String == "Garden", "Search trims the query and excludes data sources")
                check(body["start_cursor"] as? String == "next-page" && body["page_size"] as? Int == 20, "Search forwards pagination and limits each metadata batch")
                let page: [String:Any] = ["object":"page","id":searchID,"parent":["data_source_id":NotionPageService.tasksDataSourceID],"icon":["type":"emoji","emoji":"🌿"],"properties":["Name":["type":"title","title":[["plain_text":"Garden "],["text":["content":"dinner"]]]]]]
                var archived = page; archived["id"] = "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee"; archived["archived"] = true
                var trashed = page; trashed["id"] = "cccccccc-bbbb-cccc-dddd-eeeeeeeeeeee"; trashed["in_trash"] = true
                return (200,try JSONSerialization.data(withJSONObject:["results":[page,page,archived,trashed,["object":"data_source","id":searchID]],"has_more":true,"next_cursor":"second-page"]))
            }
        }
        let batch = try await service.searchPages(query:" Garden ",cursor:"next-page",token:"test-only-search-token")
        check(batch.results.count == 1 && batch.results.first?.title == "Garden dinner" && batch.results.first?.emoji == "🌿" && batch.results.first?.inTasks == true, "Search joins title runs, identifies Tasks, deduplicates and excludes deleted pages")
        check(batch.nextCursor == "second-page" && searchRequests == 1, "Search returns pagination without loading page bodies or writing pages")
        let fakeSearch = NotionSearchFixture()
        let searchModel = NotionPageSearchModel(service:fakeSearch)
        let old = Task { await searchModel.search(query:"old",token:"test",debounce:0) }
        while !(await fakeSearch.startedOld) { await Task.yield() }
        await searchModel.search(query:"new",token:"test",debounce:0)
        await old.value
        check(searchModel.results.first?.title == "new" && !searchModel.loading, "A slower previous search cannot overwrite the latest results")
        await searchModel.loadMore(query:"new",token:"test")
        check(searchModel.results.count == 2 && searchModel.nextCursor == nil, "More results append without duplicating existing pages or repeating a cursor")
        let beforeNoToken = await fakeSearch.calls
        await searchModel.search(query:"private",token:nil,debounce:0)
        let afterNoToken = await fakeSearch.calls
        check(searchModel.results.isEmpty && searchModel.error == nil && beforeNoToken == afterNoToken, "Disconnected search clears old account results and never sends a request")
        let cancelled = Task { await searchModel.search(query:"cancelled",token:"test",debounce:1_000_000_000) }
        cancelled.cancel(); await cancelled.value
        let afterCancel = await fakeSearch.calls
        check(afterCancel == afterNoToken && !searchModel.loading, "Cancelled debounce never reaches the network")
        // Restore the explicit-create route before testing writes below.
        NotionFixtureProtocol.lock.withLock {
            NotionFixtureProtocol.route = { request in
                check(request.url?.host == "api.notion.com" && request.value(forHTTPHeaderField:"Authorization") == "Bearer test-only-create-token", "Creation uses only the official API and injected test credentials")
                if request.httpMethod == "GET" {
                    check(request.url?.path == "/v1/data_sources/"+NotionPageService.tasksDataSourceID, "Creation validates the intended Tasks schema first")
                    return (200,try JSONSerialization.data(withJSONObject:["properties":["Task":["type":"title"]]]))
                }
                posts += 1
                check(request.httpMethod == "POST" && request.url?.path == "/v1/pages", "Only an explicit create request writes a new page")
                payload = try JSONSerialization.jsonObject(with:NotionFixtureProtocol.body(request)) as! [String:Any]
                return (status,try JSONSerialization.data(withJSONObject:["id":pageID]))
            }
        }
        let model = NotionTaskCreationModel(service:service)
        let note = "Follow up with Maya.\nKeep this second line."
        let first = Task { await model.create(title:" Maya follow-ups ",notes:note,connection:connection) }
        let second = Task { await model.create(title:"Maya follow-ups",notes:note,connection:connection) }
        let created = await first.value; _ = await second.value
        check(created?.id == pageID && posts == 1, "Duplicate clicks produce one Notion task")
        check((payload["parent"] as? [String:String])?["data_source_id"] == NotionPageService.tasksDataSourceID, "Tasks are created in the verified All Tasks data source")
        let properties = payload["properties"] as! [String:[String:Any]]
        let titleRuns = properties["Task"]!["title"] as! [[String:Any]]
        check((titleRuns[0]["text"] as? [String:String])?["content"] == "Maya follow-ups", "Event title uses the database's actual title property")
        let children = payload["children"] as! [[String:Any]]
        let paragraph = children[0]["paragraph"] as! [String:Any]
        check(((paragraph["rich_text"] as! [[String:Any]])[0]["text"] as? [String:String])?["content"] == note, "Event notes preserve their line breaks")
        let beforeReuse = posts
        _ = await model.create(title:"Maya follow-ups",notes:note,connection:connection)
        check(posts == beforeReuse && !model.creating, "A successful creation reuses its page rather than creating again")
        var url = "https://example.com/original", notes = "Existing note"
        NotionTaskLinking.attach(created!,to:&url,notes:&notes)
        check(url == created!.url.absoluteString && notes.contains("Existing note") && notes.contains("https://example.com/original"), "Linking preserves any existing URL in event notes")
        var html = "<p>Existing rich text</p>", prior = "https://example.com/?a=1&b=2"
        NotionTaskLinking.attach(created!,to:&prior,notes:&html)
        check(html.contains("a=1&amp;b=2") && html.hasPrefix("<p>Existing rich text</p>"), "Existing rich notes and URLs are preserved safely")
        status = 500
        let uncertain = NotionTaskCreationModel(service:service)
        _ = await uncertain.create(title:"Uncertain response",notes:"",connection:connection)
        let beforeRetry = posts
        _ = await uncertain.create(title:"Uncertain response",notes:"",connection:connection)
        check(uncertain.uncertain && posts == beforeRetry && uncertain.created == nil, "An ambiguous creation response cannot trigger a duplicate retry")
        status = 403
        let denied = NotionTaskCreationModel(service:service)
        _ = await denied.create(title:"No permission",notes:"",connection:connection)
        check(!denied.uncertain && denied.error?.contains("Insert content") == true, "Missing creation permissions explain how to enable access")
        return checks
    }
}

private actor NotionSearchFixture: NotionPageSearching {
    var startedOld = false
    var calls = 0
    func searchPages(query: String, cursor: String?, token: String) async throws -> NotionPageSearchBatch {
        calls += 1
        if query == "old" { startedOld = true; try await Task.sleep(nanoseconds:80_000_000) }
        let first = NotionPageSearchResult(link:NotionPageLink(id:"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),title:query,emoji:nil,inTasks:false)
        let second = NotionPageSearchResult(link:NotionPageLink(id:"bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee"),title:"another",emoji:nil,inTasks:false)
        return NotionPageSearchBatch(results:cursor == nil ? [first] : [first,second],nextCursor:"more")
    }
}
