import Foundation
import SwiftUI

// Ported from the Mac app's EventBankStore.swift. The record format is identical,
// so the iPhone can share a bank folder with the Mac app (for example the
// Google Drive or iCloud Drive "Event Bank" folder) through the Files app.

struct BankTask: Identifiable, Codable, Equatable {
    enum State: String, Codable { case pending, scheduled, removed }
    var schemaVersion = 1
    var id = UUID()
    var title: String
    var minutes: Int
    var calendarID: String
    var calendarTitle: String
    var account: String
    var notes = ""
    var url: String?
    var position: Double?
    var categoryID: UUID?
    var createdAt = Date()
    var updatedAt = Date()
    var revision = UUID()
    var version = 1
    var state: State = .pending
    var scheduledStart: Date?
    var scheduledEventID: String?

    var isValid: Bool {
        schemaVersion == 1 && !title.trimmed.isEmpty && (1...10080).contains(minutes)
    }
    static func durationLabel(_ minutes: Int) -> String {
        let hours = minutes / 60, remainder = minutes % 60
        if hours == 0 { return "\(minutes)m" }
        return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }
    // Terminal records win over stale edits from a device that was offline.
    static func preferred(_ a: BankTask, _ b: BankTask) -> BankTask {
        if (a.state == .pending) != (b.state == .pending) { return a.state == .pending ? b : a }
        if a.version != b.version { return a.version > b.version ? a : b }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        return a.revision.uuidString > b.revision.uuidString ? a : b
    }
}

struct BankCategory: Identifiable, Codable, Equatable {
    static let uncategorizedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let uncategorized = BankCategory(id: uncategorizedID, title: "Uncategorized", position: 0)
    var id = UUID()
    var title: String
    var position = Date().timeIntervalSince1970
    var revision = UUID()
    var version = 1
    var updatedAt = Date()
    var deleted = false
    var isValid: Bool { !title.trimmed.isEmpty && position.isFinite }
    static func preferred(_ a: Self, _ b: Self) -> Self {
        if a.deleted != b.deleted { return a.deleted ? a : b }
        if a.version != b.version { return a.version > b.version ? a : b }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        return a.revision.uuidString > b.revision.uuidString ? a : b
    }
}

struct BankSection: Identifiable {
    let category: BankCategory
    let tasks: [BankTask]
    var id: UUID { category.id }
    var totalMinutes: Int { tasks.reduce(0) { $0 + $1.minutes } }
}

@MainActor final class EventBankStore: ObservableObject {
    @Published private(set) var records: [UUID: BankTask] = [:] { didSet { orderedTasks = nil } }
    @Published private(set) var categoryRecords: [UUID: BankCategory] = [:] { didSet { orderedTasks = nil } }
    @Published private(set) var folder: URL?
    @Published private(set) var linkedFolderName: String?
    @Published private(set) var storageStatus = "Event Bank"
    @Published private(set) var syncProblem: String?
    var onHistoryChange: ((String, BankTask?, BankTask?) -> Void)?
    var recordingHistory = true
    private var orderedTasks: [BankTask]?
    private var loadedFiles: Set<String> = []
    private var loadedCategoryFiles: Set<String> = []
    /// Receipts (e.g. "scheduled") not yet written to the folder. Persisted so a task
    /// that was scheduled can't reappear in the bank if the app quits before the retry.
    private var pendingWrites: [UUID: BankTask] = [:] {
        didSet {
            orderedTasks = nil
            UserDefaults.standard.set(try? JSONEncoder().encode(Array(pendingWrites.values)), forKey: Self.pendingKey)
        }
    }
    private static let pendingKey = "eventBankPendingWrites"
    private var scanning = false
    private var timer: Timer?
    private var accessingScopedFolder: URL?
    private let bookmarkKey = "eventBankFolderBookmark"

    var isLinkedToSharedFolder: Bool { linkedFolderName != nil }
    var ready: Bool { folder != nil }

    var categories: [BankCategory] {
        var values = categoryRecords.values.filter { !$0.deleted && $0.id != BankCategory.uncategorizedID }
        values.append(categoryRecords[BankCategory.uncategorizedID] ?? .uncategorized)
        return values.sorted { $0.position == $1.position ? $0.id.uuidString < $1.id.uuidString : $0.position < $1.position }
    }
    func categoryID(for task: BankTask) -> UUID {
        guard let id = task.categoryID, categoryRecords[id]?.deleted == false else { return BankCategory.uncategorizedID }
        return id
    }
    var sections: [BankSection] {
        let groups = Dictionary(grouping: tasks, by: categoryID(for:))
        return categories.map { BankSection(category: $0, tasks: groups[$0.id] ?? []) }
    }
    func appendPosition(in category: UUID) -> Double {
        guard let last = tasks.last(where: { categoryID(for: $0) == category }) else { return 0 }
        return (last.position ?? last.createdAt.timeIntervalSince1970) + 1
    }
    var tasks: [BankTask] {
        if let orderedTasks { return orderedTasks }
        let categoryOrder = Dictionary(uniqueKeysWithValues: categories.enumerated().map { ($0.element.id, $0.offset) })
        let result = records.values.filter { $0.state == .pending && pendingWrites[$0.id]?.state != .scheduled }
            .sorted {
                let ca = categoryOrder[categoryID(for: $0)] ?? 0, cb = categoryOrder[categoryID(for: $1)] ?? 0
                if ca != cb { return ca < cb }
                let a = $0.position ?? $0.createdAt.timeIntervalSince1970
                let b = $1.position ?? $1.createdAt.timeIntervalSince1970
                return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
            }
        orderedTasks = result
        return result
    }
    var totalMinutes: Int { tasks.reduce(0) { $0 + $1.minutes } }

    static var localFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Event Bank", isDirectory: true)
    }

    init(folder overrideFolder: URL? = nil, watch: Bool = true) {
        if let data = UserDefaults.standard.data(forKey: Self.pendingKey),
           let saved = try? JSONDecoder().decode([BankTask].self, from: data) {
            for task in saved { pendingWrites[task.id] = task; records[task.id] = task }
        }
        if let overrideFolder {
            try? configure(overrideFolder, linked: nil)
        } else if let linked = resolveBookmark() {
            do { try configure(linked, linked: linked.lastPathComponent) }
            catch {
                syncProblem = "The linked bank folder isn’t available. Using this iPhone’s bank until it returns."
                try? configure(Self.localFolder, linked: nil)
            }
        } else {
            try? configure(Self.localFolder, linked: nil)
        }
        if watch {
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshInBackground() }
            }
        }
    }
    deinit {
        timer?.invalidate()
        accessingScopedFolder?.stopAccessingSecurityScopedResource()
    }

    private func resolveBookmark() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: bookmarkKey)
            }
            url.stopAccessingSecurityScopedResource()
        }
        return url
    }

    /// Links a folder chosen in the Files app (Google Drive, iCloud Drive, …).
    /// Existing tasks on this iPhone are merged into the chosen folder.
    func linkFolder(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        try configure(url, linked: url.lastPathComponent)
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
    }
    func unlinkFolder() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        try? configure(Self.localFolder, linked: nil)
    }

    private func configure(_ url: URL, linked: String?) throws {
        if let accessingScopedFolder, accessingScopedFolder != url { accessingScopedFolder.stopAccessingSecurityScopedResource(); self.accessingScopedFolder = nil }
        if linked != nil, accessingScopedFolder == nil, url.startAccessingSecurityScopedResource() { accessingScopedFolder = url }
        try Self.coordinatedCreateDirectory(url.appendingPathComponent("records", isDirectory: true))
        try Self.coordinatedCreateDirectory(url.appendingPathComponent("category-records", isDirectory: true))
        // Merge the existing bank into the new folder without overwriting its records.
        if let current = folder, current != url {
            for task in records.values { try write(task, to: url) }
            for category in categoryRecords.values { try writeCategory(category, to: url) }
        }
        folder = url
        linkedFolderName = linked
        loadedFiles = []; loadedCategoryFiles = []
        // Cloud folders can be slow to download: read them off the main thread.
        refreshInBackground()
    }

    nonisolated private static func coordinatedCreateDirectory(_ url: URL) throws {
        var coordinationError: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordinationError) { target in
            do { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true) } catch { thrown = error }
        }
        if let error = coordinationError ?? thrown { throw error }
    }
    nonisolated private static func coordinatedRead(_ url: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { target in
            result = Result { try Data(contentsOf: target) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }
    nonisolated private static func coordinatedWrite(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do { try data.write(to: target, options: .atomic) } catch { thrown = error }
        }
        if let error = coordinationError ?? thrown { throw error }
    }
    nonisolated private static func listJSON(in directory: URL) throws -> [URL] {
        var coordinationError: NSError?
        var result: Result<[URL], Error> = .success([])
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordinationError) { target in
            result = Result {
                try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil, options: [])
                    .compactMap { url -> URL? in
                        // Files not yet downloaded from a cloud provider appear as ".name.json.icloud".
                        let name = url.lastPathComponent
                        if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                            return nil
                        }
                        return url.pathExtension == "json" && !name.hasPrefix(".") ? url : nil
                    }
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private struct Scan {
        var tasks: [(file: String, task: BankTask)] = []
        var categories: [(file: String, category: BankCategory)] = []
        var unreadable = false
        var error: String?
    }

    /// Reads record files not loaded yet. Safe to run off the main thread.
    nonisolated private static func scan(folder: URL, skipTasks: Set<String>, skipCategories: Set<String>) -> Scan {
        var result = Scan()
        do {
            for file in try listJSON(in: folder.appendingPathComponent("records")) where !skipTasks.contains(file.lastPathComponent) {
                do {
                    let task = try JSONDecoder().decode(BankTask.self, from: try coordinatedRead(file))
                    if task.isValid { result.tasks.append((file.lastPathComponent, task)) } else { result.unreadable = true }
                } catch { result.unreadable = true }
            }
            for file in try listJSON(in: folder.appendingPathComponent("category-records")) where !skipCategories.contains(file.lastPathComponent) {
                do {
                    let value = try JSONDecoder().decode(BankCategory.self, from: try coordinatedRead(file))
                    if value.isValid { result.categories.append((file.lastPathComponent, value)) } else { result.unreadable = true }
                } catch { result.unreadable = true }
            }
        } catch { result.error = error.localizedDescription }
        return result
    }

    private func apply(_ scan: Scan, folder scannedFolder: URL) {
        guard scannedFolder == folder else { return }
        if let error = scan.error {
            let problem = "Bank changes are waiting to save. \(error)"
            if syncProblem != problem { syncProblem = problem }
            if storageStatus != "Bank folder unavailable" { storageStatus = "Bank folder unavailable" }
            return
        }
        var merged = records
        for (file, task) in scan.tasks where !loadedFiles.contains(file) {
            merged[task.id] = merged[task.id].map { BankTask.preferred($0, task) } ?? task
            loadedFiles.insert(file)
        }
        if merged != records { records = merged }
        var mergedCategories = categoryRecords
        for (file, value) in scan.categories where !loadedCategoryFiles.contains(file) {
            mergedCategories[value.id] = mergedCategories[value.id].map { BankCategory.preferred($0, value) } ?? value
            loadedCategoryFiles.insert(file)
        }
        if mergedCategories != categoryRecords { categoryRecords = mergedCategories }
        let problem = scan.unreadable ? "Some bank files haven’t downloaded yet. They will be retried." : (pendingWrites.isEmpty ? nil : syncProblem)
        if syncProblem != problem { syncProblem = problem }
        updateStatus()
    }

    /// Retries pending receipts, then merges new record files. Synchronous: used right
    /// before changes so they're checked against the latest files.
    func refresh() {
        guard let folder else { return }
        do {
            for (id, task) in pendingWrites {
                try write(task, to: folder)
                records[id] = task
                pendingWrites.removeValue(forKey: id)
            }
        } catch {
            let problem = "Bank changes are waiting to save. \(error.localizedDescription)"
            if syncProblem != problem { syncProblem = problem }
            if storageStatus != "Bank folder unavailable" { storageStatus = "Bank folder unavailable" }
            return
        }
        apply(Self.scan(folder: folder, skipTasks: loadedFiles, skipCategories: loadedCategoryFiles), folder: folder)
    }

    /// Periodic and launch-time refresh: file reads happen off the main thread so a
    /// slow cloud folder can't freeze the app.
    func refreshInBackground() {
        guard let folder, !scanning else { return }
        if !pendingWrites.isEmpty { refresh(); return }
        scanning = true
        let skipTasks = loadedFiles, skipCategories = loadedCategoryFiles
        Task.detached(priority: .utility) { [weak self] in
            let result = EventBankStore.scan(folder: folder, skipTasks: skipTasks, skipCategories: skipCategories)
            await MainActor.run {
                guard let self else { return }
                self.scanning = false
                // A different folder was linked mid-scan: read that one right away.
                if folder == self.folder { self.apply(result, folder: folder) } else { self.refreshInBackground() }
            }
        }
    }
    private func updateStatus() {
        let where_ = linkedFolderName.map { "“\($0)” folder" } ?? "On this iPhone"
        let status = "\(where_) · \(tasks.count) task\(tasks.count == 1 ? "" : "s")"
        if storageStatus != status { storageStatus = status }
    }
    private func write(_ task: BankTask, to folder: URL) throws {
        let filename = "\(task.id.uuidString)-\(task.revision.uuidString).json"
        let destination = folder.appendingPathComponent("records").appendingPathComponent(filename)
        // Every revision gets a new file, so edits on different devices never overwrite files.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.coordinatedWrite(try encoder.encode(task), to: destination)
        loadedFiles.insert(filename)
    }
    private func writeCategory(_ category: BankCategory, to folder: URL) throws {
        let filename = "\(category.id.uuidString)-\(category.revision.uuidString).json"
        let destination = folder.appendingPathComponent("category-records").appendingPathComponent(filename)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.coordinatedWrite(try encoder.encode(category), to: destination)
        loadedCategoryFiles.insert(filename)
    }
    func saveCategory(_ draft: BankCategory, expectedRevision: UUID? = nil) throws {
        refresh()
        guard let folder else { throw failure("Choose a bank folder before adding categories.") }
        var category = draft
        category.title = category.title.trimmed
        guard category.isValid else { throw failure("Enter a category name.") }
        if category.id == BankCategory.uncategorizedID { category.title = "Uncategorized"; category.deleted = false }
        if let existing = categoryRecords[category.id] {
            guard !existing.deleted else { throw failure("This category was removed on another device.") }
            if let expectedRevision, expectedRevision != existing.revision { throw failure("This category changed on another device. Open it again before saving.") }
        }
        category.version = (categoryRecords[category.id]?.version ?? 0) + 1
        category.updatedAt = Date(); category.revision = UUID()
        try writeCategory(category, to: folder)
        categoryRecords[category.id] = category
    }
    func removeCategory(_ id: UUID) throws {
        guard id != BankCategory.uncategorizedID, var category = categoryRecords[id], !category.deleted else { return }
        category.deleted = true
        try saveCategory(category, expectedRevision: category.revision)
    }
    func moveCategory(_ id: UUID, by offset: Int) throws {
        let list = categories
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard target >= 0, target < list.count else { return }
        let before: UUID? = offset < 0 ? list[target].id : (target + 1 < list.count ? list[target + 1].id : nil)
        try reorderCategory(id, before: before)
    }
    func reorderCategory(_ id: UUID, before target: UUID?) throws {
        refresh()
        guard id != target, var category = categories.first(where: { $0.id == id }) else { return }
        let others = categories.filter { $0.id != id }
        guard target == nil || others.contains(where: { $0.id == target }) else { return }
        let index = target.flatMap { target in others.firstIndex(where: { $0.id == target }) } ?? others.count
        var reordered = others; reordered.insert(category, at: index)
        guard reordered.map(\.id) != categories.map(\.id) else { return }
        let lower = index > 0 ? others[index - 1].position : nil
        let upper = index < others.count ? others[index].position : nil
        if let lower, let upper { category.position = lower + (upper - lower) / 2 }
        else if let lower { category.position = lower + 1 }
        else if let upper { category.position = upper - 1 }
        try saveCategory(category, expectedRevision: categoryRecords[id]?.revision)
    }
    func save(_ draft: BankTask, expectedRevision: UUID? = nil) throws {
        refresh()
        guard let folder else { throw failure("Choose a bank folder before adding tasks.") }
        guard draft.isValid else { throw failure("Enter a title and a duration between 1 minute and 7 days.") }
        if let existing = records[draft.id] {
            guard existing.state == .pending else { throw failure("This task was already scheduled or removed on another device.") }
            if let expectedRevision, expectedRevision != existing.revision { throw failure("This task changed on another device. Close the editor and open it again.") }
        }
        let previous = records[draft.id]
        var task = draft
        task.version = (records[task.id]?.version ?? 0) + 1
        task.updatedAt = Date(); task.revision = UUID()
        try write(task, to: folder)
        records[task.id] = task
        syncProblem = nil
        updateStatus()
        if recordingHistory { onHistoryChange?(task.state == .removed ? "Delete Bank Task" : (previous == nil ? "Add Bank Task" : "Edit Bank Task"), previous, task) }
    }
    func reorder(_ id: UUID, before target: UUID?, categoryID destination: UUID? = nil) throws {
        refresh()
        let original = tasks.map(\.id)
        guard var task = tasks.first(where: { $0.id == id }), target != id else { return }
        let category = destination ?? target.flatMap { records[$0].map { categoryID(for: $0) } } ?? categoryID(for: task)
        guard categories.contains(where: { $0.id == category }) else { throw failure("This category is no longer available.") }
        let oldCategory = categoryID(for: task)
        task.categoryID = category == BankCategory.uncategorizedID ? nil : category
        var remaining = tasks.filter { $0.id != id && categoryID(for: $0) == category }
        let index: Int
        if let target {
            guard let found = remaining.firstIndex(where: { $0.id == target }) else { return }
            index = found
        } else { index = remaining.count }
        remaining.insert(task, at: index)
        guard remaining.map(\.id) != original.filter({ records[$0].map { categoryID(for: $0) == category } ?? false }) || oldCategory != category else { return }
        func rank(_ task: BankTask) -> Double { task.position ?? task.createdAt.timeIntervalSince1970 }
        let lower = index > 0 ? rank(remaining[index - 1]) : nil
        let upper = index + 1 < remaining.count ? rank(remaining[index + 1]) : nil
        if let lower, let upper { task.position = lower + (upper - lower) / 2 }
        else if let lower { task.position = lower + 1 }
        else if let upper { task.position = upper - 1 }
        try save(task, expectedRevision: task.revision)
    }
    func remove(_ id: UUID) throws {
        guard var task = records[id], task.state == .pending else { return }
        task.state = .removed
        try save(task, expectedRevision: task.revision)
    }
    func schedule(_ id: UUID, at start: Date, createEvent: (BankTask) throws -> String?) throws {
        refresh()
        guard let task = records[id], task.state == .pending, pendingWrites[id] == nil else {
            throw failure("This task was already scheduled or removed. Refresh the bank before trying again.")
        }
        let eventID = try createEvent(task)
        try didSchedule(id, at: start, eventID: eventID)
    }
    // Called only after EventKit confirms that the calendar event was saved.
    func didSchedule(_ id: UUID, at start: Date, eventID: String?) throws {
        guard var task = records[id] else { throw failure("The bank task could not be found.") }
        task.state = .scheduled; task.scheduledStart = start; task.scheduledEventID = eventID
        task.version += 1; task.updatedAt = Date(); task.revision = UUID()
        records[id] = task
        pendingWrites[id] = task
        guard let folder else { throw failure("The event was saved, but the bank folder is unavailable.") }
        do {
            try write(task, to: folder)
            pendingWrites.removeValue(forKey: id)
        } catch {
            syncProblem = "The event is scheduled. Its removal from the bank is waiting to sync."
            throw error
        }
    }
    func validateRestoration(_ change: BankRestoration) throws {
        refresh()
        guard pendingWrites.isEmpty, folder != nil else { throw failure("Wait for the Event Bank to finish syncing, then try again.") }
        if let current = change.handle.current, records[current.id] != current {
            throw failure("This task changed on another device. Refresh the bank before trying again.")
        }
    }
    func restore(_ change: BankRestoration, undo: Bool) throws {
        guard let folder else { throw failure("The bank folder is unavailable.") }
        let desired = undo ? change.before : change.after
        let current = change.handle.current
        var task: BankTask
        if let desired {
            task = desired
            if let current { task.id = current.id }
            // Never revive a tombstone: older offline clients must still see it.
            if desired.state == .pending, current?.state != .pending { task.id = UUID() }
        } else if let current { task = current; task.state = .removed }
        else { return }
        task.version = (records[task.id]?.version ?? 0) + 1
        task.updatedAt = Date(); task.revision = UUID()
        try write(task, to: folder)
        records[task.id] = task; change.handle.current = task
        syncProblem = nil
        updateStatus()
    }
    private func failure(_ message: String) -> NSError { NSError(domain: "EventBank", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
