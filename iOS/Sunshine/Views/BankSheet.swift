import SwiftUI

struct BankSheet: View {
    @ObservedObject var store: CalendarStore
    @ObservedObject var bank: EventBankStore
    var onPlace: (BankTask) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing: BankTask?
    @State private var newCategory = false
    @State private var renaming: BankCategory?
    @State private var categoryName = ""
    @AppStorage("collapsedBankCategories.ios") private var collapsedRaw = ""
    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "tray.full.fill").font(.system(size: 22)).foregroundStyle(Color.sunshine)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(bank.tasks.count) unscheduled task\(bank.tasks.count == 1 ? "" : "s") · \(BankTask.durationLabel(max(0, bank.totalMinutes)))")
                                .font(.subheadline.weight(.semibold))
                            Text(bank.storageStatus).font(.caption).foregroundStyle(.secondary)
                            if let problem = bank.syncProblem { Text(problem).font(.caption).foregroundStyle(.orange) }
                        }
                    }
                } footer: {
                    Text(store.live ? "Tap Schedule to place a task on the calendar. Move events here from the calendar with “To Bank”." : "Connect your calendars to add and schedule tasks. The sample calendars don’t change your bank.")
                }
                ForEach(bank.sections) { section in
                    if !section.tasks.isEmpty || section.id != BankCategory.uncategorizedID || bank.tasks.isEmpty {
                        Section {
                            if !collapsed.contains(section.id.uuidString) {
                                ForEach(section.tasks) { task in row(task) }
                                    .onMove { source, destination in move(in: section, from: source, to: destination) }
                                if section.tasks.isEmpty {
                                    Text("No tasks").foregroundStyle(.tertiary).font(.subheadline)
                                }
                            }
                        } header: {
                            categoryHeader(section)
                        }
                    }
                }
            }
            .navigationTitle("Event Bank")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { newTask() } label: { Label("New Task", systemImage: "plus") }
                        Button { categoryName = ""; newCategory = true } label: { Label("New Category…", systemImage: "folder.badge.plus") }
                        Divider()
                        Button { bank.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    } label: { Image(systemName: "plus.circle.fill").font(.system(size: 20)) } primaryAction: { newTask() }
                }
                ToolbarItem(placement: .bottomBar) { EditButton() }
            }
            .sheet(item: $editing) { task in
                BankTaskEditor(store: store, bank: bank, task: task) { editing = nil }
            }
            .alert("New Category", isPresented: $newCategory) {
                TextField("Name", text: $categoryName)
                Button("Add") { saveCategory(BankCategory(title: categoryName, position: (bank.categories.map(\.position).max() ?? 0) + 1)) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename Category", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $categoryName)
                Button("Save") { if var category = renaming { category.title = categoryName; saveCategory(category, expected: category.revision) }; renaming = nil }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .refreshable { bank.refresh() }
        }
    }

    private func categoryHeader(_ section: BankSection) -> some View {
        HStack {
            Button {
                var value = collapsed
                if value.contains(section.id.uuidString) { value.remove(section.id.uuidString) } else { value.insert(section.id.uuidString) }
                withAnimation { collapsedRaw = value.sorted().joined(separator: ",") }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: collapsed.contains(section.id.uuidString) ? "chevron.right" : "chevron.down").font(.system(size: 10, weight: .bold))
                    Text(section.category.title)
                    if !section.tasks.isEmpty {
                        Text("· \(section.tasks.count) · \(BankTask.durationLabel(section.totalMinutes))").foregroundStyle(.tertiary)
                    }
                }
            }.buttonStyle(.plain)
            Spacer()
            if section.id != BankCategory.uncategorizedID {
                Menu {
                    Button("New Task Here") { newTask(category: section.id) }
                    Button("Rename…") { categoryName = section.category.title; renaming = section.category }
                    Button("Move Up") { try? bank.moveCategory(section.id, by: -1) }
                    Button("Move Down") { try? bank.moveCategory(section.id, by: 1) }
                    Button("Remove Category (Keep Tasks)", role: .destructive) { try? bank.removeCategory(section.id) }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
    }

    private func row(_ task: BankTask) -> some View {
        let source = store.calendar(for: task)
        return HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(source?.swiftUIColor ?? .gray).frame(width: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                    HStack(spacing: 6) {
                        Label(BankTask.durationLabel(task.minutes), systemImage: "clock").labelStyle(.titleAndIcon)
                        Text(source?.title ?? "Choose a calendar").foregroundStyle(source == nil ? .orange : .secondary)
                        if task.url != nil { Image(systemName: "link") }
                        if !task.notes.isEmpty { Image(systemName: "note.text") }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    onPlace(task)
                } label: {
                    Text("Schedule").font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background((source?.swiftUIColor ?? .gray).opacity(0.14), in: Capsule())
                        .foregroundStyle(source?.swiftUIColor ?? .gray)
                }
                .buttonStyle(.borderless)
                .disabled(source == nil || !store.live)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onTapGesture { editing = task }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { try? bank.remove(task.id) } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            Button { onPlace(task) } label: { Label("Schedule", systemImage: "calendar.badge.plus") }.tint(.orange)
        }
        .contextMenu {
            Button { onPlace(task) } label: { Label("Schedule…", systemImage: "calendar.badge.plus") }
            Button { editing = task } label: { Label("Edit", systemImage: "pencil") }
            Menu("Move to Category") {
                ForEach(bank.categories) { category in
                    Button(category.title) { try? bank.reorder(task.id, before: nil, categoryID: category.id) }
                }
            }
            Button(role: .destructive) { try? bank.remove(task.id) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func move(in section: BankSection, from source: IndexSet, to destination: Int) {
        guard let index = source.first else { return }
        let task = section.tasks[index]
        let remaining = section.tasks.enumerated().filter { $0.offset != index }.map(\.element)
        let targetIndex = destination > index ? destination - 1 : destination
        let before = targetIndex < remaining.count ? remaining[targetIndex].id : nil
        do { try bank.reorder(task.id, before: before, categoryID: section.id) } catch { store.message = error.localizedDescription }
    }

    private func newTask(category: UUID? = nil) {
        guard store.live, let source = store.creationCalendar else { store.message = "Connect your calendars to add tasks to the Event Bank."; return }
        var task = BankTask(title: "", minutes: 30, calendarID: source.id, calendarTitle: source.title, account: source.account)
        if let category, category != BankCategory.uncategorizedID { task.categoryID = category }
        editing = task
    }

    private func saveCategory(_ category: BankCategory, expected: UUID? = nil) {
        do { try bank.saveCategory(category, expectedRevision: expected) } catch { store.message = error.localizedDescription }
    }
}

struct BankTaskEditor: View {
    @ObservedObject var store: CalendarStore
    @ObservedObject var bank: EventBankStore
    @State var task: BankTask
    var onClose: () -> Void
    @State private var error: String?
    @State private var choosingCalendar = false
    @State private var customMinutes = false
    @FocusState private var titleFocused: Bool
    private let presets = [15, 30, 45, 60, 90, 120, 180, 240]
    private var isNew: Bool { bank.records[task.id] == nil }
    private var source: CalendarSource? { store.sources.first { $0.id == task.calendarID && $0.writable } ?? store.calendar(for: task) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Task title", text: $task.title, axis: .vertical)
                        .font(.system(size: 19, weight: .semibold))
                        .focused($titleFocused)
                    Button { choosingCalendar = true } label: {
                        HStack {
                            Text("Calendar").foregroundStyle(.primary)
                            Spacer()
                            Circle().fill(source?.swiftUIColor ?? .gray).frame(width: 10, height: 10)
                            Text(source?.title ?? "Choose").foregroundStyle(.secondary)
                        }
                    }
                    Picker("Category", selection: Binding(get: { task.categoryID ?? BankCategory.uncategorizedID }, set: { task.categoryID = $0 == BankCategory.uncategorizedID ? nil : $0 })) {
                        ForEach(bank.categories) { Text($0.title).tag($0.id) }
                    }
                }
                Section("Estimated duration") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(presets, id: \.self) { minutes in
                            Button { task.minutes = minutes; customMinutes = false } label: {
                                Text(BankTask.durationLabel(minutes)).font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 34)
                                    .background(task.minutes == minutes && !customMinutes ? Color.sunshine.opacity(0.2) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundStyle(task.minutes == minutes && !customMinutes ? Color.sunshine : .primary)
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                    Stepper(value: $task.minutes, in: 5...10080, step: 5) {
                        HStack { Text("Custom"); Spacer(); Text(BankTask.durationLabel(task.minutes)).monospacedDigit().foregroundStyle(.secondary) }
                    }
                }
                Section {
                    TextField("Link or Notion page", text: Binding(get: { task.url ?? "" }, set: { task.url = $0.isEmpty ? nil : $0 }))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Notes", text: $task.notes, axis: .vertical).lineLimit(3...10)
                }
                if !isNew {
                    Section {
                        Button(role: .destructive) {
                            do { try bank.remove(task.id); onClose() } catch { self.error = error.localizedDescription }
                        } label: { Label("Delete Task", systemImage: "trash") }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(isNew ? "New Task" : "Edit Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onClose) }
                ToolbarItem(placement: .confirmationAction) { Button(isNew ? "Add" : "Save", action: save).fontWeight(.semibold).disabled(task.title.trimmed.isEmpty) }
            }
            .sheet(isPresented: $choosingCalendar) {
                CalendarPickerView(store: store, selection: $task.calendarID)
            }
            .onAppear {
                if isNew { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { titleFocused = true } }
                customMinutes = !presets.contains(task.minutes)
            }
        }
    }

    private func save() {
        guard store.live else { error = "Connect your calendars to change Event Bank tasks."; return }
        guard let source = store.sources.first(where: { $0.id == task.calendarID && $0.writable && !$0.isArchived }) ?? store.calendar(for: task) else { error = "Choose an editable calendar."; return }
        var saved = task
        saved.title = saved.title.trimmed
        saved.calendarID = source.id; saved.calendarTitle = source.title; saved.account = source.account
        if let value = saved.url, !value.trimmed.isEmpty {
            guard let url = EventDraft.parseURL(value) else { error = "Enter a valid link or leave it empty."; return }
            saved.url = url.absoluteString
        } else { saved.url = nil }
        let existing = bank.records[task.id]
        if existing == nil || bank.categoryID(for: saved) != existing.map({ bank.categoryID(for: $0) }) {
            saved.position = bank.appendPosition(in: bank.categoryID(for: saved))
        }
        do {
            try bank.save(saved, expectedRevision: existing?.revision)
            Haptics.success()
            onClose()
        } catch { self.error = error.localizedDescription }
    }
}
