import SwiftUI
import AppKit

struct FocusTrackList: NSViewRepresentable {
    @Binding var selection: FocusSoundPreset
    @Binding var collapsedGroups: Set<String>
    func makeCoordinator() -> Coordinator { Coordinator(selection:$selection,collapsed:$collapsedGroups) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = TrackTable()
        table.headerView = nil
        table.style = .plain
        table.usesAutomaticRowHeights = false
        table.floatsGroupRows = false
        table.addTableColumn(NSTableColumn(identifier:NSUserInterfaceItemIdentifier("track")))
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.backgroundColor = .clear
        table.focusRingType = .exterior
        table.rowHeight = AppTextSize.points(23)
        table.intercellSpacing = NSSize(width:0,height:1)
        table.allowsEmptySelection = false
        table.delegate = context.coordinator; table.dataSource = context.coordinator
        table.setAccessibilityLabel("Focus sound tracks. Use up and down arrows to change recording.")
        table.step = { [weak coordinator = context.coordinator] offset in coordinator?.step(offset) }
        context.coordinator.table = table
        let scroll = TrackScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        table.frame = NSRect(x:0,y:0,width:AppTextSize.points(220),height:AppTextSize.points(288))
        scroll.documentView = table
        table.reloadData()
        context.coordinator.refresh()
        context.coordinator.ready = true
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.collapsed = $collapsedGroups
        context.coordinator.refresh()
    }
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var selection: Binding<FocusSoundPreset>
        var collapsed: Binding<Set<String>>
        private var lastCollapsed: Set<String>?
        weak var table: NSTableView?
        var ready = false
        private var rows: [(String,FocusSoundPreset?)] {
            [("Rain",nil)] + (collapsed.wrappedValue.contains("rain") ? [] : FocusSoundPreset.allCases.filter { !$0.isStream }.map { ($0.rawValue,Optional($0)) }) + [("Flowing water",nil)] + (collapsed.wrappedValue.contains("water") ? [] : FocusSoundPreset.allCases.filter(\.isStream).map { ($0.rawValue,Optional($0)) })
        }
        init(selection: Binding<FocusSoundPreset>, collapsed: Binding<Set<String>>) { self.selection = selection; self.collapsed = collapsed }
        func refresh() {
            if lastCollapsed != collapsed.wrappedValue {
                let wasReady = ready; ready = false
                if let previous = lastCollapsed, let table {
                    func identifiers(_ groups:Set<String>) -> [String] {
                        ["rain"] + (groups.contains("rain") ? [] : FocusSoundPreset.allCases.filter { !$0.isStream }.map(\.rawValue)) + ["water"] + (groups.contains("water") ? [] : FocusSoundPreset.allCases.filter(\.isStream).map(\.rawValue))
                    }
                    let old = identifiers(previous), new = identifiers(collapsed.wrappedValue)
                    let removed = IndexSet(old.indices.filter { !new.contains(old[$0]) })
                    let inserted = IndexSet(new.indices.filter { !old.contains(new[$0]) })
                    let options: NSTableView.AnimationOptions = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [] : [.slideUp,.effectFade]
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.24
                        table.beginUpdates()
                        table.removeRows(at:removed,withAnimation:options)
                        table.insertRows(at:inserted,withAnimation:options)
                        table.endUpdates()
                    }
                    let headers = IndexSet(rows.indices.filter { rows[$0].1 == nil })
                    table.reloadData(forRowIndexes:headers,columnIndexes:IndexSet(integer:0))
                } else { table?.reloadData() }
                lastCollapsed = collapsed.wrappedValue
                ready = wasReady
            }
            synchronize()
        }
        @objc private func toggleGroup(_ sender: NSButton) {
            let key = sender.tag == 0 ? "rain" : "water"
            var next = collapsed.wrappedValue
            if next.contains(key) { next.remove(key) } else { next.insert(key) }
            collapsed.wrappedValue = next
            refresh()
            table?.window?.makeFirstResponder(table)
        }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { AppTextSize.points(23) }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].1 != nil }
        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].1 == nil }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            if rows[row].1 == nil {
                let key = rows[row].0 == "Rain" ? "rain" : "water"
                let button = NSButton(title:(collapsed.wrappedValue.contains(key) ? "▸ " : "▾ ") + rows[row].0,target:self,action:#selector(toggleGroup(_:)))
                button.tag = key == "rain" ? 0 : 1
                button.isBordered = false; button.alignment = .left
                button.font = .systemFont(ofSize:AppTextSize.points(10),weight:.medium)
                button.contentTintColor = .secondaryLabelColor
                button.setAccessibilityLabel(rows[row].0 + (collapsed.wrappedValue.contains(key) ? ", collapsed" : ", expanded"))
                return button
            }
            let field = NSTextField(labelWithString:rows[row].0)
            field.font = .systemFont(ofSize:AppTextSize.points(11),weight:.regular)
            field.textColor = .labelColor
            field.lineBreakMode = .byTruncatingTail
            field.toolTip = rows[row].0
            let cell = NSTableCellView()
            cell.addSubview(field); cell.textField = field
            field.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:8),
                field.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-8),
                field.centerYAnchor.constraint(equalTo:cell.centerYAnchor)
            ])
            return cell
        }
        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { TrackRowView() }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard ready, let table, rows.indices.contains(table.selectedRow), let preset = rows[table.selectedRow].1 else { return }
            if selection.wrappedValue != preset { selection.wrappedValue = preset }
        }
        func synchronize() {
            guard let table, let row = rows.firstIndex(where:{ $0.1 == selection.wrappedValue }), table.selectedRow != row else { return }
            let wasReady = ready; ready = false
            table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
            ready = wasReady
            table.scrollRowToVisible(row)
        }
        func step(_ offset: Int) {
            let next = selection.wrappedValue.stepping(offset)
            var groups = collapsed.wrappedValue
            groups.remove(next.isStream ? "water" : "rain")
            collapsed.wrappedValue = groups
            selection.wrappedValue = next
            refresh()
        }
    }
    private final class TrackTable: NSTableView {
        var step: ((Int) -> Void)?
        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty {
                if event.keyCode == 125 { step?(1); return }
                if event.keyCode == 126 { step?(-1); return }
            }
            super.keyDown(with:event)
        }
    }
    private final class TrackScrollView: NSScrollView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let table = documentView else { return }
            DispatchQueue.main.async { [weak self, weak window, weak table] in
                guard let self, let window, let table, self.window === window else { return }
                window.makeFirstResponder(table)
            }
        }
    }
    private final class TrackRowView: NSTableRowView {
        override func drawSelection(in dirtyRect: NSRect) {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:4,yRadius:4).fill()
        }
    }
}
