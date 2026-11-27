import SwiftUI
import AppKit

@MainActor final class NotionConnection: ObservableObject {
    static let shared = NotionConnection()
    @Published private(set) var generation = UUID()
    @Published private(set) var connecting = false
    @Published private(set) var error: String?
    private(set) var token: String?
    private let storage: NotionCredentialStorage
    private let service: NotionPageService
    var connected: Bool { token != nil }
    init(storage: NotionCredentialStorage = NotionKeychain(), service: NotionPageService = .shared) {
        self.storage = storage; self.service = service; token = storage.read()
    }
    func connect(_ input: String) async {
        guard !connecting else { return }
        let value = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (16...512).contains(value.count), value.rangeOfCharacter(from:.whitespacesAndNewlines) == nil else { error = "Paste a valid Notion access token."; return }
        connecting = true; error = nil
        defer { connecting = false }
        do {
            try await service.validate(token:value)
            guard NotionEditingRegistry.canClose(all:true) else { return }
            try storage.save(value)
            await service.clearCache()
            token = value; generation = UUID()
            NotionCardTitles.shared.clear()
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
    func disconnect() {
        guard NotionEditingRegistry.canClose(all:true) else { return }
        do {
            try storage.remove(); token = nil; error = nil; generation = UUID()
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
    weak var window: NSWindow?
    private var requestID = UUID()
    private let service: NotionPageService
    init(service: NotionPageService = .shared) { self.service = service; NotionEditingRegistry.register(self) }
    func load(_ link: NotionPageLink, connection: NotionConnection, force: Bool = false) async {
        if edit?.changed == true || saving { return }
        edit = nil; editError = nil; status = nil
        let request = UUID(); requestID = request
        document = nil; error = nil; loading = false
        guard let token = connection.token else { return }
        let credentialID = connection.generation
        loading = true
        defer { if requestID == request { loading = false } }
        do {
            let loaded = try await service.load(link,token:token,credentialID:credentialID,force:force)
            guard !Task.isCancelled, requestID == request, connection.generation == credentialID else { return }
            document = loaded
            NotionCardTitles.shared.record(loaded)
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled, requestID == request, connection.generation == credentialID else { return }
            self.error = error.localizedDescription
        }
    }
    func beginEdit(_ block: NotionPreviewBlock) {
        guard block.canEdit, !saving, edit?.changed != true else { return }
        edit = NotionBlockDraft(block); editError = nil; status = nil
    }
    func discardEdit() { guard !saving else { return }; edit = nil; editError = nil }
    func saveEdit(connection: NotionConnection) async {
        guard !saving, let edit, edit.changed, let token = connection.token, let document else { return }
        saving = true; editError = nil
        defer { saving = false }
        do {
            let saved = try await service.update(edit.update(),token:token)
            self.document = NotionPreviewDocument(pageID:document.pageID,title:document.title,emoji:document.emoji,blocks:document.blocks.map { $0.id == saved.id ? saved : $0 },truncated:document.truncated,fetchedAt:Date())
            if let updated = self.document { NotionCardTitles.shared.record(updated) }
            self.edit = nil; status = "Saved to Notion"
        } catch { editError = error.localizedDescription }
    }
}

struct NotionConnectionSetup: View {
    @ObservedObject var connection: NotionConnection
    @State private var token = ""
    @AppStorage("SunshineNotionTasksDataSourceID") private var tasksDataSourceID = ""
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Connect Sunshine to Notion").appFont(size:11,weight:.medium)
            Text("Create an access token in Notion and paste it here. It stays in this Mac’s Keychain.")
                .appFont(size:10).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            TextField("Tasks data-source ID (optional)",text:$tasksDataSourceID).textFieldStyle(.roundedBorder).appFont(size:11)
            Text("Required only for creating tasks. Use a data-source ID shared with your Notion integration.").appFont(size:9).foregroundStyle(.secondary)
            Link("Get a Notion access token ↗",destination:URL(string:"https://www.notion.so/developers/tokens")!).appFont(size:10)
            HStack(spacing:8) {
                SecureField("Notion access token",text:$token).textFieldStyle(.roundedBorder).privacySensitive()
                    .onSubmit { connect() }
                Button(connection.connecting ? "Connecting…" : "Connect") { connect() }
                    .disabled(connection.connecting || token.isEmpty)
            }.appFont(size:11)
            if let error = connection.error { Text(error).appFont(size:10).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
            Text("An integration token also works; share the linked page with that integration.")
                .appFont(size:9).foregroundStyle(.tertiary).fixedSize(horizontal:false,vertical:true)
        }.padding(10).background(Color.primary.opacity(0.025),in:RoundedRectangle(cornerRadius:7))
    }
    private func connect() {
        let value = token
        Task { await connection.connect(value); if connection.connected { token = "" } }
    }
}

@MainActor struct NotionInlinePreview: View {
    let link: NotionPageLink
    @ObservedObject var connection: NotionConnection
    @StateObject private var preview = NotionPreviewModel()
    @State private var expanded = false
    @State private var editing = false
    @State private var showConnection = false
    @State private var refreshID = 0
    var embedded = false
    init(link: NotionPageLink, connection: NotionConnection? = nil, model: NotionPreviewModel? = nil, embedded: Bool = false) {
        self.embedded = embedded
        self.link = link; self.connection = connection ?? .shared
        _preview = StateObject(wrappedValue:model ?? NotionPreviewModel())
    }
    private var loadKey: String { link.id+connection.generation.uuidString+String(refreshID) }
    private var readerHeight: CGFloat {
        let available = (NSScreen.main?.visibleFrame.height ?? 900)*0.38
        let estimated = (preview.document?.blocks ?? []).reduce(CGFloat(22)) { height,block in
            let lines = block.plainText.split(separator:"\n",omittingEmptySubsequences:false).reduce(0) { $0+max(1,Int(ceil(Double($1.count)/48))) }
            return height+CGFloat(lines)*AppTextSize.points(16)+AppTextSize.points(7)
        }
        return min(expanded || preview.edit != nil ? available : AppTextSize.points(200),max(preview.edit != nil ? AppTextSize.points(300) : AppTextSize.points(40),estimated))
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            Link(destination:link.url) {
            HStack(spacing:8) {
                Text("N").font(.system(size:AppTextSize.points(17),weight:.bold,design:.serif))
                    .frame(width:AppTextSize.points(24),height:AppTextSize.points(24))
                    .overlay(RoundedRectangle(cornerRadius:3).strokeBorder(Color.primary.opacity(0.65),lineWidth:0.8))
                VStack(alignment:.leading,spacing:2) {
                    Text(preview.document.map { ($0.emoji.map { $0+" " } ?? "")+$0.title } ?? "Notion page")
                        .appFont(size:12,weight:.medium).lineLimit(2)
                    Text(editing ? "Linked page · select text to edit" : "Linked Notion page").appFont(size:9).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                Image(systemName:"arrow.up.right").appFont(size:11).foregroundStyle(Color.accentColor)
            }.foregroundStyle(.primary).padding(11).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("Open " + (preview.document?.title ?? "page") + " in Notion")
                .appHelp("Open the linked page in Notion")
            Divider()
            if !connection.connected {
                VStack(alignment:.leading,spacing:8) {
                    Text("Connect Notion to see this page here.").appFont(size:11).foregroundStyle(.secondary)
                    if !showConnection { Button("Connect Notion…") { showConnection = true }.buttonStyle(.borderless).appFont(size:11) }
                }.padding(11)
            } else if preview.loading {
                HStack(spacing:8) { ProgressView().controlSize(.mini); Text("Loading page…").appFont(size:11).foregroundStyle(.secondary) }.padding(11)
            } else if let error = preview.error {
                VStack(alignment:.leading,spacing:8) {
                    Text(error).appFont(size:10).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    HStack { Button("Retry") { refreshID += 1 }; Button("Connection…") { showConnection.toggle() } }.buttonStyle(.borderless).appFont(size:10)
                }.padding(11)
            } else if let document = preview.document {
                if document.blocks.isEmpty {
                    Text("This page has no previewable text. Open it in Notion to see the full page.")
                        .appFont(size:11).foregroundStyle(.secondary).padding(11).fixedSize(horizontal:false,vertical:true)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(alignment:.leading,spacing:7) {
                            ForEach(document.blocks) { block in
                                if preview.edit?.original.id == block.id {
                                    NotionBlockEditForm(preview:preview,connection:connection)
                                } else if editing && block.canEdit {
                                    Button { preview.beginEdit(block) } label: {
                                        HStack(alignment:.top,spacing:6) {
                                            if block.plainText.isEmpty { Text("Empty paragraph").appFont(size:11).foregroundStyle(.tertiary).frame(maxWidth:.infinity,alignment:.leading) }
                                            else { NotionBlockPreview(block:block).textSelection(.disabled) }
                                            Image(systemName:"pencil").appFont(size:9).foregroundStyle(.tertiary)
                                        }.padding(4).contentShape(Rectangle())
                                    }.buttonStyle(.plain).disabled(preview.edit != nil || preview.saving)
                                        .accessibilityLabel("Edit "+block.plainText)
                                } else { NotionBlockPreview(block:block) }
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(11)
                    }.frame(height:readerHeight).textSelection(.enabled)
                        .accessibilityLabel("Notion page content")
                }
                if document.truncated {
                    Text("Showing up to 1,000 blocks and six nesting levels. Open in Notion for the rest.")
                        .appFont(size:9).foregroundStyle(.secondary).padding(.horizontal,11).fixedSize(horizontal:false,vertical:true)
                }
                HStack {
                    if !document.blocks.isEmpty {
                        Button(expanded ? "Smaller preview" : "Expand preview") { expanded.toggle() }.buttonStyle(.borderless)
                    }
                    Spacer()
                    Button(editing ? "Done" : "Edit page") {
                        if editing {
                            guard NotionEditingRegistry.canClose(window:preview.window) else { return }
                            preview.discardEdit(); editing = false
                        } else { editing = true; expanded = true }
                    }.buttonStyle(.borderless).disabled(preview.saving || !document.blocks.contains(where: \.canEdit))
                    Button { refreshID += 1 } label: { Label("Refresh",systemImage:"arrow.clockwise") }.buttonStyle(.borderless).disabled(preview.edit != nil || preview.saving)
                    Button("Connection…") { showConnection.toggle() }.buttonStyle(.borderless).disabled(preview.edit != nil || preview.saving)
                }.appFont(size:9).foregroundStyle(.secondary).padding(11)
                if let status = preview.status { Text(status).appFont(size:9).foregroundStyle(.secondary).padding(.horizontal,11).padding(.bottom,8) }
                if editing { Text("Edit a paragraph, heading, list item, or checkbox. Images and complex content open in Notion.").appFont(size:9).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,11).padding(.bottom,10) }
            }
            if showConnection {
                VStack(alignment:.leading,spacing:8) {
                    if connection.connected {
                        HStack {
                            Text("Notion connected on this Mac").appFont(size:10).foregroundStyle(.secondary)
                            Spacer()
                            Button("Disconnect") { connection.disconnect() }.buttonStyle(.borderless).appFont(size:10)
                        }
                    } else { NotionConnectionSetup(connection:connection) }
                    Button("Hide connection settings") { showConnection = false }.buttonStyle(.borderless).appFont(size:9)
                }.padding(10)
            }
        }.background(Color.primary.opacity(embedded ? 0 : 0.025),in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Color.primary.opacity(embedded ? 0 : 0.09),lineWidth:0.5))
            .background(NotionEditorWindowProbe { preview.window = $0 }.frame(width:0,height:0))
            .task(id:loadKey) { await preview.load(link,connection:connection,force:refreshID > 0) }
            .onChange(of:connection.generation) { _,_ in showConnection = false }
    }

}

private struct NotionBlockEditForm: View {
    @ObservedObject var preview: NotionPreviewModel
    let connection: NotionConnection
    @StateObject private var actions = RichNotesActions()
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:13) {
                Button { actions.fontTrait(.boldFontMask) } label: { Text("B").bold() }.accessibilityLabel("Bold")
                Button { actions.fontTrait(.italicFontMask) } label: { Text("I").italic() }.accessibilityLabel("Italic")
                Spacer()
                Text("Notion text").foregroundStyle(.tertiary)
            }.buttonStyle(.plain).appFont(size:10).disabled(preview.saving)
            NotionNativeBlockEditor(value:Binding(get:{ preview.edit?.text ?? NSAttributedString(string:"") },set:{ preview.edit?.text = $0 }),actions:actions,enabled:!preview.saving)
                .frame(height:AppTextSize.points(140))
            if preview.edit?.original.type == "to_do" {
                Toggle("Completed",isOn:Binding(get:{ preview.edit?.checked ?? false },set:{ preview.edit?.checked = $0 })).toggleStyle(.checkbox).appFont(size:11).disabled(preview.saving)
            }
            if let error = preview.editError { Text(error).appFont(size:10).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Button("Discard") { preview.discardEdit() }.disabled(preview.saving)
                Spacer()
                Button(preview.saving ? "Saving…" : "Save to Notion") { Task { await preview.saveEdit(connection:connection) } }
                    .buttonStyle(.borderedProminent).disabled(preview.saving || preview.edit?.changed != true)
            }.appFont(size:10)
        }.padding(9).background(Color.primary.opacity(0.035),in:RoundedRectangle(cornerRadius:7))
    }
}

private struct NotionBlockPreview: View {
    let block: NotionPreviewBlock
    private var richText: AttributedString {
        var result = AttributedString()
        for span in block.text {
            var value = AttributedString(span.plainText)
            var intent: InlinePresentationIntent = []
            if span.annotations?.bold == true { intent.insert(.stronglyEmphasized) }
            if span.annotations?.italic == true { intent.insert(.emphasized) }
            if span.annotations?.code == true { intent.insert(.code) }
            value.inlinePresentationIntent = intent
            if let href = span.href, let url = URL(string:href), ["https","http"].contains(url.scheme?.lowercased() ?? "") { value.link = url }
            result.append(value)
        }
        return result
    }
    private var prefix: String? {
        switch block.type {
        case "bulleted_list_item": return "•"
        case "numbered_list_item": return "\(block.number)."
        case "to_do": return block.checked ? "☑" : "☐"
        case "quote": return "│"
        case "callout": return "›"
        case "toggle": return "▾"
        default: return nil
        }
    }
    var body: some View {
        Group {
            if block.type == "divider" { Divider().padding(.vertical,3) }
            else {
                HStack(alignment:.top,spacing:6) {
                    if let prefix { Text(prefix).foregroundStyle(.secondary) }
                    Text(richText).frame(maxWidth:.infinity,alignment:.leading)
                        .font(.system(size:AppTextSize.points(block.type == "heading_1" ? 15 : block.type.hasPrefix("heading_") ? 12 : 11),weight:block.type.hasPrefix("heading_") ? .semibold : .regular,design:block.type == "code" ? .monospaced : .default))
                }.fixedSize(horizontal:false,vertical:true)
                    .padding(.leading,CGFloat(block.depth)*AppTextSize.points(10))
                    .padding(.vertical,block.type.hasPrefix("heading_") ? 3 : 0)
            }
        }.appFont(size:11)
    }
}

struct NotionLinkHint: View {
    var body: some View {
        Text("To preview this page, use Notion’s Copy link command and paste the full page URL, including its page ID.")
            .appFont(size:10).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
}
