import SwiftUI
import UIKit

/// Rows for the event editor's details section: a preview of the linked Notion
/// page, a hint for links without a page ID, or a button to link or create a page.
struct NotionLinkSection: View {
    @Binding var url: String
    var title: String
    @Binding var notes: String
    var readOnly: Bool
    /// The Mac app also recognizes a Notion page pasted into the location field.
    var location: String
    @ObservedObject private var connection = NotionConnection.shared

    init(url: Binding<String>, title: String, notes: Binding<String>, readOnly: Bool, location: String = "") {
        _url = url
        self.title = title
        _notes = notes
        self.readOnly = readOnly
        self.location = location
    }

    var body: some View {
        if let link = NotionPageLink.linkedPage(url: url, location: location) {
            // No .id here: this view expands into several Form rows, and the
            // load task already restarts when the page or connection changes.
            NotionLinkedPageRows(link: link, connection: connection, fromURL: NotionPageLink.parse(url) == link, readOnly: readOnly) {
                url = ""
            }
        } else if NotionPageLink.isNotionURL(url) || NotionPageLink.isNotionURL(location) {
            NotionLinkHint()
        } else if !readOnly && connection.connected {
            // Hidden until Notion is connected in Settings, to keep the editor quiet.
            NotionLinkPageRow(title: title, notes: notes, connection: connection) { link in
                var newURL = url, newNotes = notes
                NotionTaskLinking.attach(link, to: &newURL, notes: &newNotes)
                if newNotes != notes { notes = newNotes }
                url = newURL
            }
        }
    }
}

/// Settings row that opens the Notion connection screen.
struct NotionSettingsLink: View {
    @ObservedObject private var connection = NotionConnection.shared
    var body: some View {
        NavigationLink { NotionSettingsView(connection: connection) } label: {
            LabeledContent {
                Text(connection.connected ? "Connected" : "Off")
            } label: {
                Label { Text("Notion") } icon: { NotionLogo(size: 18) }
            }
        }
    }
}

// MARK: - Linked page card

private struct NotionLinkedPageRows: View {
    let link: NotionPageLink
    @ObservedObject var connection: NotionConnection
    let fromURL: Bool
    let readOnly: Bool
    var onRemove: () -> Void
    @StateObject private var preview = NotionPreviewModel()
    @ObservedObject private var titles = NotionCardTitles.shared
    @State private var expanded = false
    @State private var showingReader = false
    @State private var readerEditing = false
    @State private var showingConnection = false
    @State private var refreshID = 0

    private static let collapsedBlocks = 6
    private static let expandedBlocks = 60
    private var loadKey: String { link.id + connection.generation.uuidString + String(refreshID) }
    private var pageTitle: String {
        if let document = preview.document { return document.title.isEmpty ? "Untitled page" : document.title }
        return titles.knownTitle(for: link) ?? "Notion page"
    }

    var body: some View {
        // Each top-level view is its own Form row. Presentation and loading
        // modifiers live on the header row only, so they aren't duplicated.
        header
            .task(id: loadKey) { await preview.load(link, connection: connection, force: refreshID > 0) }
            .sheet(isPresented: $showingReader) {
                NotionReaderSheet(link: link, connection: connection, preview: preview, editing: readerEditing) { refreshID += 1 }
            }
            .sheet(isPresented: $showingConnection) { NotionConnectionSheet(connection: connection) }
        content
    }

    private var header: some View {
        HStack(spacing: 10) {
            Group {
                if let emoji = preview.document?.emoji { Text(emoji).font(.system(size: 20)) }
                else { NotionLogo(size: 20).foregroundStyle(.primary) }
            }
            .frame(width: 28, height: 28)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(pageTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(fromURL ? "Linked Notion page" : "Notion page from the location")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button { NotionOpener.open(link) } label: {
                Image(systemName: "arrow.up.right.square").font(.system(size: 18))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Open \(pageTitle) in Notion")
            Menu {
                Button { NotionOpener.open(link) } label: { Label("Open in Notion", systemImage: "arrow.up.right.square") }
                if preview.document != nil {
                    Button { readerEditing = false; showingReader = true } label: { Label("Read Full Page", systemImage: "doc.text.magnifyingglass") }
                }
                Button { UIPasteboard.general.url = link.url } label: { Label("Copy Link", systemImage: "doc.on.doc") }
                if connection.connected {
                    Button { refreshID += 1 } label: { Label("Refresh Preview", systemImage: "arrow.clockwise") }
                        .disabled(preview.hasUnsavedEdit)
                }
                Button { showingConnection = true } label: { Label("Notion Connection…", systemImage: "key") }
                if fromURL && !readOnly {
                    Divider()
                    Button(role: .destructive, action: onRemove) { Label("Remove Link", systemImage: "xmark.circle") }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 18))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Notion page options")
        }
    }

    @ViewBuilder private var content: some View {
        if !connection.connected {
            VStack(alignment: .leading, spacing: 8) {
                Text("Connect Notion to preview this page here.").font(.subheadline).foregroundStyle(.secondary)
                Button("Connect Notion…") { showingConnection = true }.buttonStyle(.borderless)
            }
        } else if let error = preview.error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 18) {
                    Button("Retry") { refreshID += 1 }.buttonStyle(.borderless)
                    Button("Connection…") { showingConnection = true }.buttonStyle(.borderless)
                }.font(.subheadline)
            }
        } else if let document = preview.document {
            pageExcerpt(document)
        } else {
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading page…").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func pageExcerpt(_ document: NotionPreviewDocument) -> some View {
        let limit = expanded ? Self.expandedBlocks : Self.collapsedBlocks
        let shown = Array(document.blocks.prefix(limit))
        let hidden = document.blocks.count - shown.count
        // Like the Mac app, page editing depends on Notion access, not on
        // whether the calendar event itself is editable.
        return VStack(alignment: .leading, spacing: 8) {
            if document.blocks.isEmpty {
                Text("This page has no previewable text. Open it in Notion to see the full page.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(shown) { NotionBlockView(block: $0) }
                }
                .textSelection(.enabled)
                .mask {
                    // Fade the last lines while collapsed so it reads as an excerpt.
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: hidden > 0 && !expanded ? 0.72 : 1), .init(color: .black.opacity(hidden > 0 && !expanded ? 0.15 : 1), location: 1)], startPoint: .top, endPoint: .bottom)
                }
            }
            if document.truncated || (expanded && hidden > 0) {
                Text(document.truncated ? "Showing up to 1,000 blocks and six nesting levels. Open in Notion for the rest." : "\(hidden) more block\(hidden == 1 ? "" : "s") in the full page.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let status = preview.status {
                Label(status, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
            }
            HStack(spacing: 16) {
                if document.blocks.count > Self.collapsedBlocks {
                    Button(expanded ? "Show Less" : "Expand Preview") { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }
                        .buttonStyle(.borderless)
                }
                Spacer(minLength: 0)
                if !document.blocks.isEmpty {
                    Button("Full Page") { readerEditing = false; showingReader = true }.buttonStyle(.borderless)
                }
                if document.blocks.contains(where: \.canEdit) {
                    Button("Edit Page") { readerEditing = true; showingReader = true }.buttonStyle(.borderless)
                }
            }
            .font(.subheadline)
        }
    }
}

// MARK: - Link or create

private struct NotionLinkPageRow: View {
    let title: String
    let notes: String
    @ObservedObject var connection: NotionConnection
    var onLinked: (NotionPageLink) -> Void
    @StateObject private var creation = NotionTaskCreationModel()
    @State private var showingPicker = false

    var body: some View {
        Button { showingPicker = true } label: {
            HStack(spacing: 10) {
                NotionLogo(size: 17).foregroundStyle(.secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(creation.creating ? "Creating in Tasks…" : "Link Notion Page").foregroundStyle(.primary)
                    Text(connection.connected ? "Find a page or create one in Tasks" : "Connect Notion to link pages")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if creation.creating { ProgressView() }
                else { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
            }
        }
        .disabled(creation.creating)
        .sheet(isPresented: $showingPicker) {
            NotionPagePickerSheet(title: title, notes: notes, connection: connection, creation: creation) { link in
                showingPicker = false
                // Let the sheet close before the editor swaps this row for the page card.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onLinked(link) }
            }
        }
    }
}
