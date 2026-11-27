import SwiftUI
import AppKit

@MainActor final class NotionTaskCreationModel: ObservableObject {
    @Published private(set) var creating = false
    @Published private(set) var error: String?
    @Published private(set) var uncertain = false
    private(set) var created: NotionPageLink?
    weak var window: NSWindow?
    private let service: NotionPageService
    init(service: NotionPageService = .shared) { self.service = service; NotionEditingRegistry.register(self) }
    func create(title: String, notes: String, connection: NotionConnection) async -> NotionPageLink? {
        if let created { return created }
        guard !creating, !uncertain else { return nil }
        guard let token = connection.token else { error = "Connect Notion to create a task."; return nil }
        creating = true; error = nil
        defer { creating = false }
        do {
            let link = try await service.createTask(title:title,notes:CalendarNotePreview.plainText(notes),token:token)
            created = link
            NotionCardTitles.shared.record(link.id,title:title)
            return link
        } catch {
            if let value = error as? NotionPreviewError, case .creationUncertain = value { uncertain = true }
            self.error = error.localizedDescription
            return nil
        }
    }
}

@MainActor enum NotionTaskLinking {
    static func attach(_ link: NotionPageLink, to url: inout String, notes: inout String) {
        let previous = url.trimmingCharacters(in:.whitespacesAndNewlines)
        if !previous.isEmpty, NotionPageLink.parse(previous) != link {
            // The URL field holds one link. Preserve any existing ordinary URL.
            if notes.range(of:"</?[a-z][^>]*>",options:[.regularExpression,.caseInsensitive]) != nil {
                let escaped = previous.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
                notes += "<p>Link: "+escaped+"</p>"
            } else { notes += (notes.isEmpty ? "" : "\n\n")+"Link: "+previous }
        }
        url = link.url.absoluteString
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
    func search(query: String, token: String?, debounce: UInt64 = 250_000_000) async {
        let request = UUID(); requestID = request
        results = []; nextCursor = nil; error = nil; loading = false
        guard let token else { return }
        loading = true
        defer { if requestID == request { loading = false } }
        do {
            if debounce > 0 { try await Task.sleep(nanoseconds:debounce) }
            let batch = try await service.searchPages(query:query,cursor:nil,token:token)
            try Task.checkCancellation()
            guard requestID == request else { return }
            results = batch.results; nextCursor = batch.nextCursor
        } catch is CancellationError { }
        catch { if requestID == request { self.error = error.localizedDescription } }
    }
    func loadMore(query: String, token: String?) async {
        guard !loading, let cursor = nextCursor, let token else { return }
        let request = requestID
        loading = true; error = nil
        defer { if requestID == request { loading = false } }
        do {
            let batch = try await service.searchPages(query:query,cursor:cursor,token:token)
            try Task.checkCancellation()
            guard requestID == request else { return }
            let existing = Set(results.map(\.id))
            results += batch.results.filter { !existing.contains($0.id) }
            nextCursor = batch.nextCursor == cursor ? nil : batch.nextCursor
        } catch is CancellationError { }
        catch { if requestID == request { self.error = error.localizedDescription } }
    }
}

@MainActor struct NotionTaskCreationAction: View {
    let title: String
    let notes: String
    let onCreated: (NotionPageLink) -> Void
    @ObservedObject var creation: NotionTaskCreationModel
    private struct PickerPresentation: Identifiable {
        let id = UUID()
        let connection: NotionConnection
    }
    @State private var picker: PickerPresentation?
    var body: some View {
        Button {
            // Present the connection and visibility atomically. Separate State
            // writes can build the first popover with an empty optional branch.
            picker = PickerPresentation(connection:NotionConnection.shared)
        } label: {
            HStack(spacing:6) {
                NotionPickerLogo()
                Text(creation.creating ? "Creating in Tasks…" : "Link Notion page").appFont(size:11)
                if creation.creating { ProgressView().controlSize(.mini) }
                else { Image(systemName:"chevron.down").appFont(size:9) }
            }.foregroundStyle(.secondary).padding(.horizontal,10).padding(.vertical,6)
                .background(Color.primary.opacity(0.025),in:Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.09),lineWidth:0.5))
        }.buttonStyle(.plain).disabled(creation.creating)
            .appHelp("Find an existing Notion page or create a new page in Tasks. Save the event to keep its link.")
            .popover(item:$picker,arrowEdge:.top) { presentation in
                NotionPagePicker(title:title,notes:notes,connection:presentation.connection,creation:creation) { link in
                    onCreated(link); picker = nil
                }.fixedSize(horizontal:false,vertical:true)
            }
            .background(NotionEditorWindowProbe { creation.window = $0 }.frame(width:0,height:0))
    }
}

private struct NotionPickerLogo: View {
    var body: some View {
        Image(nsImage:NotionBrand.image).renderingMode(.template).resizable().scaledToFit()
            .frame(width:AppTextSize.points(14),height:AppTextSize.points(14))
    }
}

@MainActor private struct NotionPagePicker: View {
    let title: String
    let notes: String
    @ObservedObject var connection: NotionConnection
    @ObservedObject var creation: NotionTaskCreationModel
    let onLinked: (NotionPageLink) -> Void
    @StateObject private var search = NotionPageSearchModel()
    @State private var query: String
    @State private var showConnection = false
    @State private var selectedID: String?
    @FocusState private var searchFocused: Bool
    init(title: String, notes: String, connection: NotionConnection, creation: NotionTaskCreationModel, onLinked: @escaping (NotionPageLink) -> Void) {
        self.title = title; self.notes = notes; self.connection = connection; self.creation = creation; self.onLinked = onLinked
        _query = State(initialValue:title)
    }
    private var newTitle: String {
        let value = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return value.isEmpty ? title.trimmingCharacters(in:.whitespacesAndNewlines) : value
    }
    private struct SearchKey: Equatable { let query: String; let credential: UUID }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:8) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search pages or type a new title",text:$query).textFieldStyle(.plain).focused($searchFocused)
                    .onSubmit { if let result = search.results.first(where:{ $0.id == selectedID }) { link(result) } }
                    .onKeyPress(keys:[.upArrow,.downArrow]) { press in
                        moveSelection(press.key == .downArrow ? 1 : -1); return .handled
                    }
                if search.loading { ProgressView().controlSize(.mini) }
            }.appFont(size:12).padding(12)
            Divider()
            if !connection.connected || showConnection {
                VStack(alignment:.leading,spacing:8) {
                    NotionConnectionSetup(connection:connection)
                    if connection.connected { Button("Done") { showConnection = false; searchFocused = true }.buttonStyle(.plain) }
                }.padding(8)
            } else {
                Text(query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "RECENT PAGES" : "EXISTING PAGES")
                    .appFont(size:9,weight:.medium).foregroundStyle(.secondary).padding(.horizontal,12).padding(.top,10).padding(.bottom,4)
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:2) {
                        ForEach(search.results) { result in
                            Button { link(result) } label: {
                                HStack(spacing:9) {
                                    if let emoji = result.emoji { Text(emoji).frame(width:AppTextSize.points(18)) }
                                    else { NotionPickerLogo().frame(width:AppTextSize.points(18)) }
                                    VStack(alignment:.leading,spacing:2) {
                                        Text(result.title).appFont(size:12).lineLimit(2)
                                        Text(result.inTasks ? "Tasks" : "Notion page").appFont(size:9).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength:0)
                                    if selectedID == result.id { Image(systemName:"return").appFont(size:9).foregroundStyle(.secondary) }
                                }.padding(.horizontal,10).padding(.vertical,8).frame(maxWidth:.infinity,alignment:.leading)
                                    .contentShape(Rectangle()).background(Color.primary.opacity(selectedID == result.id ? 0.065 : 0),in:RoundedRectangle(cornerRadius:6))
                            }.buttonStyle(.plain).id(result.id).accessibilityLabel("Link "+result.title)
                        }
                        if search.results.isEmpty && !search.loading && search.error == nil {
                            Text("No matching pages").appFont(size:11).foregroundStyle(.secondary).padding(10)
                        }
                        if let error = search.error {
                            Text(error).appFont(size:10).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(10)
                            Button("Retry") { Task { await search.search(query:query,token:connection.token,debounce:0) } }.padding(.horizontal,10)
                        }
                        if search.nextCursor != nil {
                            Button("Show more pages") { Task { await search.loadMore(query:query,token:connection.token) } }
                                .disabled(search.loading).padding(10)
                        }
                    }.padding(.horizontal,4)
                }.frame(height:AppTextSize.points(230))
                    .onChange(of:selectedID) { _,id in if let id { proxy.scrollTo(id,anchor:.center) } }
                }
                Divider()
                Button {
                    Task { if let link = await creation.create(title:newTitle,notes:notes,connection:connection) { onLinked(link) } }
                } label: {
                    HStack(spacing:9) {
                        Image(systemName:"plus").frame(width:AppTextSize.points(18))
                        VStack(alignment:.leading,spacing:2) {
                            Text(creation.creating ? "Creating in Tasks…" : "Create “"+newTitle+"”").appFont(size:12).lineLimit(2)
                            Text("New page in Tasks").appFont(size:9).foregroundStyle(.secondary)
                        }
                        Spacer(minLength:0)
                    }.foregroundStyle(Color.accentColor).padding(12).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(creation.creating || creation.uncertain || newTitle.isEmpty)
                if let error = creation.error { Text(error).appFont(size:10).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,12).padding(.bottom,8) }
                HStack {
                    Text("Searches pages shared with this connection").appFont(size:9).foregroundStyle(.tertiary)
                    Spacer(minLength:4)
                    Button("Connection…") { showConnection = true }.appFont(size:9).buttonStyle(.plain)
                }.padding(.horizontal,12).padding(.bottom,10)
            }
        }.frame(width:AppTextSize.points(340)).disabled(creation.creating)
            .task(id:SearchKey(query:query,credential:connection.generation)) {
                selectedID = nil
                await search.search(query:query,token:connection.token)
                if !Task.isCancelled { selectedID = search.results.first?.id }
            }
            .onAppear { searchFocused = true }
    }
    private func link(_ result: NotionPageSearchResult) {
        NotionCardTitles.shared.record(result.id,title:result.title)
        onLinked(result.link)
    }
    private func moveSelection(_ delta: Int) {
        guard !search.results.isEmpty else { return }
        let index = search.results.firstIndex(where:{ $0.id == selectedID }) ?? (delta > 0 ? -1 : search.results.count)
        selectedID = search.results[max(0,min(search.results.count-1,index+delta))].id
    }
}
