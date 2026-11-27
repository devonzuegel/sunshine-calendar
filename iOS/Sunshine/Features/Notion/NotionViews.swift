import SwiftUI
import UIKit

// MARK: - Block rendering

struct NotionBlockView: View {
    let block: NotionPreviewBlock
    var reader = false

    private var isHeading: Bool { block.type.hasPrefix("heading_") }
    private var font: Font {
        switch block.type {
        case "heading_1": return reader ? .title2.weight(.bold) : .title3.weight(.bold)
        case "heading_2": return reader ? .title3.weight(.semibold) : .headline
        case "heading_3": return reader ? .headline : .subheadline.weight(.semibold)
        case "code": return .system(reader ? .callout : .footnote, design: .monospaced)
        default: return reader ? .body : .subheadline
        }
    }
    private var prefix: String? {
        switch block.type {
        case "bulleted_list_item": return "•"
        case "numbered_list_item": return "\(max(1, block.number))."
        case "to_do": return block.checked ? "☑︎" : "☐"
        case "toggle": return "▸"
        case "child_page": return "📄"
        default: return nil
        }
    }
    private var richText: AttributedString {
        var result = AttributedString()
        for span in block.text {
            var value = AttributedString(span.plainText)
            var intent: InlinePresentationIntent = []
            if span.annotations?.bold == true { intent.insert(.stronglyEmphasized) }
            if span.annotations?.italic == true { intent.insert(.emphasized) }
            if span.annotations?.code == true { intent.insert(.code) }
            if !intent.isEmpty { value.inlinePresentationIntent = intent }
            if span.annotations?.strikethrough == true { value.strikethroughStyle = .single }
            if span.annotations?.underline == true { value.underlineStyle = .single }
            if let href = span.href, let url = URL(string: href), ["https", "http"].contains(url.scheme?.lowercased() ?? "") { value.link = url }
            result.append(value)
        }
        return result
    }

    var body: some View {
        if block.type == "divider" {
            Divider().padding(.vertical, 4).padding(.leading, CGFloat(block.depth) * 14)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let prefix { Text(prefix).font(font).foregroundStyle(.secondary) }
                Text(richText)
                    .font(font)
                    .foregroundStyle(block.type == "to_do" && block.checked ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, block.type == "code" || block.type == "callout" ? 9 : 0)
            .padding(.vertical, block.type == "code" || block.type == "callout" ? 7 : (isHeading ? 3 : 0))
            .background(background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(alignment: .leading) {
                if block.type == "quote" { Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 2.5) }
            }
            .padding(.leading, (block.type == "quote" ? 10 : 0) + CGFloat(block.depth) * 14)
        }
    }
    private var background: Color {
        switch block.type {
        case "code": return Color.primary.opacity(0.05)
        case "callout": return Color.sunshine.opacity(0.1)
        default: return .clear
        }
    }
}

struct NotionLinkHint: View {
    var body: some View {
        Label {
            Text("To preview this page, use Notion’s Copy Link command and paste the full page link, including its page ID.")
                .font(.footnote).foregroundStyle(.secondary)
        } icon: { NotionLogo(size: 16).foregroundStyle(.secondary) }
    }
}

// MARK: - Full-page reader with block editing

struct NotionReaderSheet: View {
    let link: NotionPageLink
    @ObservedObject var connection: NotionConnection
    @ObservedObject var preview: NotionPreviewModel
    @State var editing: Bool
    var onRefresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDiscard = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if let document = preview.document {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let emoji = document.emoji { Text(emoji).font(.largeTitle) }
                            Text(document.title).font(.title.weight(.bold))
                        }
                        .padding(.bottom, 6)
                        if editing {
                            Label("Tap a paragraph, heading, list item or checkbox to edit it. Each block saves to Notion separately from the event.", systemImage: "pencil.line")
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                        }
                        if document.blocks.isEmpty {
                            Text("This page has no previewable text. Open it in Notion to see the full page.").foregroundStyle(.secondary)
                        }
                        ForEach(document.blocks) { block in
                            if preview.edit?.original.id == block.id {
                                NotionBlockEditForm(preview: preview, connection: connection)
                            } else if editing && block.canEdit {
                                Button { preview.beginEdit(block) } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        if block.plainText.isEmpty {
                                            Text("Empty \(block.type == "to_do" ? "checkbox" : "paragraph")").foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                                        } else {
                                            NotionBlockView(block: block, reader: true)
                                        }
                                        Image(systemName: "pencil").font(.caption).foregroundStyle(.tertiary).padding(.top, 3)
                                    }
                                    .padding(6)
                                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(preview.edit != nil || preview.saving)
                                .accessibilityLabel("Edit " + block.plainText)
                            } else {
                                NotionBlockView(block: block, reader: true).textSelection(.enabled)
                            }
                        }
                        if document.truncated {
                            Text("Showing up to 1,000 blocks and six nesting levels. Open in Notion for the rest.")
                                .font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
                        }
                        if let status = preview.status { Label(status, systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.green) }
                    } else if preview.loading {
                        HStack(spacing: 8) { ProgressView(); Text("Loading page…").foregroundStyle(.secondary) }
                    } else if let error = preview.error {
                        Text(error).foregroundStyle(.secondary)
                        Button("Retry", action: onRefresh)
                    }
                }
                .padding(18)
            }
            .navigationTitle("Notion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        if preview.hasUnsavedEdit { confirmDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { NotionOpener.open(link) } label: { Image(systemName: "arrow.up.right.square") }
                        .accessibilityLabel("Open in Notion")
                    Menu {
                        if preview.document?.blocks.contains(where: \.canEdit) == true {
                            Button(editing ? "Stop Editing" : "Edit Page") {
                                if editing { preview.discardEdit() }
                                editing.toggle()
                            }
                            .disabled(preview.hasUnsavedEdit)
                        }
                        Button { onRefresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            .disabled(preview.hasUnsavedEdit)
                        Button { UIPasteboard.general.url = link.url } label: { Label("Copy Link", systemImage: "doc.on.doc") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .confirmationDialog("Discard your Notion edits?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Edits", role: .destructive) { preview.forceDiscard(); dismiss() }
                Button("Keep Editing", role: .cancel) {}
            } message: { Text("Saving the calendar event doesn’t save the linked page. Use Save to Notion to keep them.") }
            .interactiveDismissDisabled(preview.hasUnsavedEdit)
        }
    }
}

struct NotionBlockEditForm: View {
    @ObservedObject var preview: NotionPreviewModel
    @ObservedObject var connection: NotionConnection
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(preview.edit.map { label(for: $0.original.type) } ?? "Text").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("Select text for bold, italic or underline").font(.caption2).foregroundStyle(.tertiary)
            }
            NotionAttributedTextEditor(value: Binding(get: { preview.edit?.text ?? NSAttributedString(string: "") }, set: { preview.edit?.text = $0 }), enabled: !preview.saving)
                .frame(height: 150)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            if preview.edit?.original.type == "to_do" {
                Toggle("Completed", isOn: Binding(get: { preview.edit?.checked ?? false }, set: { preview.edit?.checked = $0 }))
                    .disabled(preview.saving)
            }
            if let error = preview.editError {
                Text(error).font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Discard") { preview.discardEdit() }.disabled(preview.saving)
                Spacer()
                Button {
                    Task { await preview.saveEdit(connection: connection) }
                } label: {
                    if preview.saving { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Saving…") } }
                    else { Text("Save to Notion").fontWeight(.semibold) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(preview.saving || preview.edit?.changed != true)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
    private func label(for type: String) -> String {
        switch type {
        case "heading_1", "heading_2", "heading_3": return "Heading"
        case "bulleted_list_item", "numbered_list_item": return "List item"
        case "to_do": return "Checkbox"
        case "quote": return "Quote"
        case "callout": return "Callout"
        case "code": return "Code"
        case "toggle": return "Toggle"
        default: return "Paragraph"
        }
    }
}

/// A rich text view whose edit menu offers Bold, Italic and Underline.
struct NotionAttributedTextEditor: UIViewRepresentable {
    @Binding var value: NSAttributedString
    var enabled = true
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.allowsEditingTextAttributes = true
        view.backgroundColor = .clear
        view.font = .systemFont(ofSize: NotionTextEditing.baseSize)
        view.attributedText = value
        view.typingAttributes = NotionTextEditing.typingAttributes
        view.textContainerInset = UIEdgeInsets(top: 9, left: 5, bottom: 9, right: 5)
        view.adjustsFontForContentSizeCategory = false
        view.dataDetectorTypes = []
        view.delegate = context.coordinator
        DispatchQueue.main.async { [weak view] in view?.becomeFirstResponder() }
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        view.isEditable = enabled
        if view.markedTextRange == nil, !view.attributedText.isEqual(to: value), !context.coordinator.updating {
            view.attributedText = value
        }
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NotionAttributedTextEditor
        var updating = false
        init(_ parent: NotionAttributedTextEditor) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            updating = true
            parent.value = NSAttributedString(attributedString: textView.attributedText)
            updating = false
        }
    }
}

// MARK: - Linking or creating a page

struct NotionPagePickerSheet: View {
    let title: String
    let notes: String
    @ObservedObject var connection: NotionConnection
    @ObservedObject var creation: NotionTaskCreationModel
    let onLinked: (NotionPageLink) -> Void
    @StateObject private var search = NotionPageSearchModel()
    @State private var query: String
    @AppStorage(NotionSettings.tasksDataSourceKey) private var tasksDataSourceID = ""
    @Environment(\.dismiss) private var dismiss

    init(title: String, notes: String, connection: NotionConnection, creation: NotionTaskCreationModel, onLinked: @escaping (NotionPageLink) -> Void) {
        self.title = title; self.notes = notes; self.connection = connection; self.creation = creation; self.onLinked = onLinked
        _query = State(initialValue: title.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private var newTitle: String {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines) : value
    }
    private var tasksConfigured: Bool { NotionSettings.isValidDataSourceID(tasksDataSourceID) }
    private struct SearchKey: Equatable { let query: String; let credential: UUID }

    var body: some View {
        NavigationStack {
            List {
                if !connection.connected {
                    Section {
                        NotionConnectionFields(connection: connection)
                    } header: { Text("Connect Notion") } footer: {
                        Text("Create an access token in Notion and paste it here. It stays in this iPhone’s Keychain.")
                    }
                } else {
                    Section {
                        Button(action: create) {
                            HStack(spacing: 10) {
                                Image(systemName: creation.creating ? "hourglass" : "plus.circle.fill").font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(creation.creating ? "Creating in Tasks…" : (newTitle.isEmpty ? "Create a task page" : "Create “\(newTitle)”"))
                                        .font(.body.weight(.medium)).lineLimit(2)
                                    Text(tasksConfigured ? "New page in your Tasks database, linked to this event" : "Add a Tasks data-source ID in Settings › Notion to create pages")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if creation.creating { ProgressView() }
                            }
                        }
                        .disabled(creation.creating || creation.uncertain || newTitle.isEmpty || !tasksConfigured)
                        if let error = creation.error {
                            Text(error).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        ForEach(search.results) { result in
                            Button { link(result) } label: {
                                HStack(spacing: 10) {
                                    Group {
                                        if let emoji = result.emoji { Text(emoji) } else { NotionLogo(size: 16).foregroundStyle(.secondary) }
                                    }.frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(result.title).foregroundStyle(.primary).lineLimit(2)
                                        Text(result.inTasks ? "Tasks" : "Notion page").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if search.loading {
                            HStack(spacing: 8) { ProgressView(); Text("Searching…").foregroundStyle(.secondary) }
                        } else if search.results.isEmpty && search.error == nil {
                            Text("No matching pages").foregroundStyle(.secondary)
                        }
                        if let error = search.error {
                            Text(error).font(.footnote).foregroundStyle(.secondary)
                            Button("Retry") { Task { await search.search(query: query, token: connection.token, debounce: 0) } }
                        }
                        if search.nextCursor != nil {
                            Button("Show More Pages") { Task { await search.loadMore(query: query, token: connection.token) } }
                                .disabled(search.loading)
                        }
                    } header: {
                        Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Recent pages" : "Existing pages")
                    } footer: {
                        Text("Searches pages shared with your Notion connection.")
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search pages or type a new title")
            .autocorrectionDisabled()
            .navigationTitle("Link Notion Page")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: SearchKey(query: query, credential: connection.generation)) {
                await search.search(query: query, token: connection.token)
            }
            .interactiveDismissDisabled(creation.creating)
        }
    }

    private func create() {
        Task {
            if let link = await creation.create(title: newTitle, notes: notes, connection: connection) {
                Haptics.success()
                onLinked(link)
            }
        }
    }
    private func link(_ result: NotionPageSearchResult) {
        NotionCardTitles.shared.record(result.id, title: result.title)
        onLinked(result.link)
    }
}

// MARK: - Connection

/// Token entry rows, usable inside any Form or List section.
struct NotionConnectionFields: View {
    @ObservedObject var connection: NotionConnection
    @State private var token = ""
    var body: some View {
        SecureField("Notion access token", text: $token)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .privacySensitive()
            .submitLabel(.go)
            .onSubmit(connect)
        Button(action: connect) {
            HStack(spacing: 8) {
                if connection.connecting { ProgressView() }
                Text(connection.connecting ? "Checking with Notion…" : "Connect")
            }
        }
        .disabled(connection.connecting || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if let error = connection.error {
            Text(error).font(.footnote).foregroundStyle(.red)
        }
        Link(destination: URL(string: "https://www.notion.so/developers/tokens")!) {
            Label("Get a Notion access token", systemImage: "arrow.up.right.square")
        }
    }
    private func connect() {
        let value = token
        Task {
            await connection.connect(value)
            if connection.connected { token = "" }
        }
    }
}

struct NotionSettingsView: View {
    @ObservedObject var connection = NotionConnection.shared
    @AppStorage(NotionSettings.tasksDataSourceKey) private var tasksDataSourceID = ""
    @State private var confirmDisconnect = false
    var body: some View {
        Form {
            Section {
                if connection.connected {
                    Label {
                        Text("Connected to Notion")
                    } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                    Button("Disconnect Notion", role: .destructive) { confirmDisconnect = true }
                } else {
                    NotionConnectionFields(connection: connection)
                }
            } header: { Text("Connection") } footer: {
                Text("Sunshine checks the token with Notion, then stores it only in this iPhone’s Keychain — not in backups, preferences or bank records. An integration token also works; share the pages you link with that integration.")
            }
            Section {
                TextField("Tasks data-source ID", text: $tasksDataSourceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                if !tasksDataSourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !NotionSettings.isValidDataSourceID(tasksDataSourceID) {
                    Text("Use the 32-character ID of a Notion data source (database).").font(.footnote).foregroundStyle(.orange)
                }
            } header: { Text("Creating tasks") } footer: {
                Text("Optional. “Create in Tasks” in the event editor adds a page to this data source and links it to the event. The connection needs Insert content access.")
            }
            Section {
                Text("Previews read pages with Notion’s official API through a private network session and keep content in memory for one minute. Page edits are saved only when you tap Save to Notion, one block at a time, after checking that the block hasn’t changed in Notion.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Privacy") }
        }
        .navigationTitle("Notion")
        .confirmationDialog("Disconnect Notion?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { connection.disconnect() }
        } message: { Text("The token is removed from this iPhone. Linked pages stay linked to your events.") }
    }
}

struct NotionConnectionSheet: View {
    @ObservedObject var connection: NotionConnection
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            NotionSettingsView(connection: connection)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
        .onChange(of: connection.generation) { _, _ in
            if connection.connected { dismiss() }
        }
    }
}
