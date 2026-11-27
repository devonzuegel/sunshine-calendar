import Foundation
import Combine

// Keystrokes belong to this editor, not CalendarModel's app-wide publisher.
// The model keeps the opening draft for editor/shortcut guards; only a new
// event needs an unsaved canvas preview. Saving always reads this session.
@MainActor final class EventEditorSession: ObservableObject {
    @Published var draft: EventDraft {
        didSet { updatePreview(after:oldValue); if draft.title != oldValue.title { searchTitles() } }
    }
    @Published private(set) var titleSuggestions: [String] = []
    private var titleIndex: PaletteEventIndex
    private let searchQueue = DispatchQueue(label:"sunshine.editor.title-search",qos:.userInitiated)
    private var searchWork: DispatchWorkItem?
    private var searchToken = UUID()
    private var loadingTitles = false
    private var choosingTitle = false
    let attendees: [EventAttendee]
    private weak var model: CalendarModel?
    private var pendingPreview: DispatchWorkItem?
    private var active = true
    init(model: CalendarModel, draft: EventDraft) {
        self.model = model
        self.draft = draft
        titleIndex = PaletteEventIndex(model.live ? model.entries : model.palettePreviewEvents)
        attendees = model.eventAttendees(for:draft.original?.id)
    }
    private func updatePreview(after previous: EventDraft) {
        guard active else { return }
        if draft.original != nil {
            if draft.calendarID != previous.calendarID { publishPreview() }
            return
        }
        pendingPreview?.cancel(); pendingPreview = nil
        // Date/calendar controls should move the preview immediately. Text
        // edits wait for a short pause, without delaying text or Save itself.
        if draft.start != previous.start || draft.end != previous.end || draft.allDay != previous.allDay || draft.calendarID != previous.calendarID {
            publishPreview()
        } else {
            let work = DispatchWorkItem { [weak self] in self?.publishPreview() }
            pendingPreview = work
            DispatchQueue.main.asyncAfter(deadline:.now()+0.18,execute:work)
        }
    }
    private func publishPreview() {
        guard active, let model, model.draft?.id == draft.id,
              model.draft?.hasSameContent(as:draft) == false else { return }
        model.draft = draft
    }
    func chooseTitle(_ title: String) {
        choosingTitle = true
        draft.title = title
        choosingTitle = false
        searchToken = UUID(); searchWork?.cancel(); titleSuggestions = []
    }
    private func searchTitles() {
        searchWork?.cancel(); searchToken = UUID()
        guard active, !choosingTitle else { return }
        let query = draft.title, token = searchToken, index = titleIndex
        let id = draft.original?.id, reference = draft.start
        if query.trimmingCharacters(in:.whitespacesAndNewlines).count < 2 { titleSuggestions = []; return }
        let work = DispatchWorkItem { [weak self] in
            let titles = index.titleSuggestions(query,excluding:id,reference:reference)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active, self.searchToken == token else { return }
                if self.titleSuggestions != titles { self.titleSuggestions = titles }
            }
        }
        searchWork = work
        searchQueue.asyncAfter(deadline:.now()+0.12,execute:work)
        if !loadingTitles, let model, model.live {
            loadingTitles = true
            PaletteEventSearchWorker.shared.load(calendarIDs:Set(model.sources.map(\.id)),reference:Date(),calendar:model.calendar) { [weak self] index,_ in
                guard let self, self.active else { return }
                self.titleIndex = index; self.searchTitles()
            }
        }
    }
    // Cancel before Save/Cancel/outside dismissal completes so an old preview
    // cannot overwrite another editor or bring a dismissed draft back.
    func stop() { active = false; searchToken = UUID(); searchWork?.cancel(); titleSuggestions = []; pendingPreview?.cancel(); pendingPreview = nil }
    deinit { pendingPreview?.cancel(); searchWork?.cancel() }
}
