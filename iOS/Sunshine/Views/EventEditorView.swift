import EventKit
import EventKitUI
import SwiftUI

struct EventEditorView: View {
    @ObservedObject var store: CalendarStore
    let initial: EventDraft
    var onClose: () -> Void
    @State private var draft: EventDraft
    @State private var attendees: [EventAttendee] = []
    @StateObject private var autocomplete = LocationAutocomplete()
    @StateObject private var resolver = LocationResolver()
    @FocusState private var focus: Field?
    @State private var showingCalendarPicker = false
    @State private var showingTimeZones = false
    @State private var showingInvitation = false
    @State private var confirmDiscard = false
    @State private var confirmDelete = false
    @State private var recurringChoice = false
    @State private var showNotes = false
    @State private var showLink = false
    @State private var mapPlaces = false
    @State private var titleIndex: PaletteEventIndex?
    @State private var titleSuggestions: [String] = []
    private enum Field { case title, location, link, notes }

    init(store: CalendarStore, initial: EventDraft, onClose: @escaping () -> Void) {
        self.store = store; self.initial = initial; self.onClose = onClose
        var draft = initial
        if let original = initial.originalNotes, CalendarNotePreview.containsHTML(original) { draft.notes = CalendarNotePreview.plainText(original) }
        _draft = State(initialValue: draft)
        _showNotes = State(initialValue: !draft.notes.trimmed.isEmpty)
        _showLink = State(initialValue: !draft.url.trimmed.isEmpty)
    }

    private var readOnly: Bool { draft.original?.writable == false }
    private var isNew: Bool { draft.original == nil }
    private var source: CalendarSource? { store.source(id: draft.calendarID) }
    private var editorTimeZone: TimeZone { TimeZone(identifier: draft.timeZoneID) ?? store.primaryTimeZone }
    private var editorCalendar: Calendar { var calendar = Calendar.current; calendar.timeZone = draft.allDay ? .current : editorTimeZone; return calendar }
    private var baseline: EventDraft {
        var value = initial
        if let original = initial.originalNotes, CalendarNotePreview.containsHTML(original) { value.notes = CalendarNotePreview.plainText(original) }
        return value
    }
    private var hasChanges: Bool { !draft.hasSameContent(as: baseline) }
    private var canSave: Bool { !readOnly && !draft.title.trimmed.isEmpty && draft.end > draft.start && (draft.url.trimmed.isEmpty || draft.eventURL != nil) }
    private var tint: Color { source.map { Color(uiColor: $0.color) } ?? .sunshine }

    var body: some View {
        NavigationStack {
            Form {
                if readOnly {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Read-only event").font(.subheadline.weight(.semibold))
                                Text((source?.readOnlyReason ?? .unspecified).explanation).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                    }
                }
                if let original = draft.original, original.invitationStatus != .none, store.live {
                    Section {
                        HStack {
                            Label(original.invitationStatus == .unanswered ? "Invitation awaiting your reply" : "Your response: \(original.invitationStatus.label)", systemImage: original.invitationStatus == .accepted ? "checkmark.circle.fill" : "questionmark.circle")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button("Respond") { showingInvitation = true }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
                titleSection
                timeSection
                detailsSection
                if !attendees.isEmpty { AttendeesSection(attendees: attendees) }
                if !isNew { actionsSection }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isNew ? "New Event" : (readOnly ? "Event" : "Edit Event"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(readOnly ? "Done" : "Cancel") {
                        if NotionEditingRegistry.hasUnsavedChanges {
                            store.message = "You have unsaved Notion page edits. Save or discard them in the page reader first."
                        } else if hasChanges && !readOnly { confirmDiscard = true } else { onClose() }
                    }
                }
                if !readOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isNew ? "Add" : "Save") { save() }.fontWeight(.semibold).disabled(!canSave || (!isNew && !hasChanges))
                    }
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { onClose() }
                if canSave { Button("Save") { save() } }
                Button("Keep Editing", role: .cancel) {}
            }
            .confirmationDialog("This is a repeating event.", isPresented: $recurringChoice, titleVisibility: .visible) {
                Button("Save for This Event Only") { commit(span: .thisEvent) }
                Button("Save for Future Events") { commit(span: .futureEvents) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(draft.original?.hasGuests == true ? "Guests may receive an update." : "") }
            .confirmationDialog(deleteTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
                if draft.original?.recurring == true {
                    Button("Delete This Event Only", role: .destructive) { delete(.thisEvent) }
                    Button("Delete All Future Events", role: .destructive) { delete(.futureEvents) }
                } else {
                    Button("Delete Event", role: .destructive) { delete(.thisEvent) }
                }
            } message: { Text(draft.original?.hasGuests == true && store.live ? "Guests may be notified." : "You can undo this right after.") }
            .sheet(isPresented: $showingCalendarPicker) {
                CalendarPickerView(store: store, selection: $draft.calendarID, writableOnly: !readOnly)
            }
            .sheet(isPresented: $showingTimeZones) {
                NavigationStack {
                    TimeZonePickerList(current: draft.timeZoneID, allowsFloating: true, excluded: nil) { id in
                        draft.timeZoneID = id; showingTimeZones = false
                    }
                    .navigationTitle("Event Time Zone").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showingTimeZones = false } } }
                }
            }
            .sheet(isPresented: $showingInvitation) {
                if let original = draft.original, let event = store.ekEvent(for: original) {
                    InvitationResponseView(event: event, store: store.store) {
                        showingInvitation = false
                        store.reload(rebuild: true)
                        onClose()
                    }
                }
            }
            .onChange(of: draft.title) { _, value in updateTitleSuggestions(value) }
            .task {
                guard isNew else { return }
                titleIndex = await PaletteEventSearchWorker.shared.index(for: store)
                updateTitleSuggestions(draft.title)
            }
            .onChange(of: draft.notes) { _, notes in if !notes.trimmed.isEmpty && !showNotes { showNotes = true } }
            .onChange(of: draft.url) { _, url in if !url.trimmed.isEmpty && !showLink { showLink = true } }
            .onAppear {
                attendees = store.attendees(for: draft.original)
                resolver.resolve(draft.location, near: store.daylight.coordinate)
                if isNew { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { focus = .title } }
            }
            .interactiveDismissDisabled(hasChanges && !readOnly)
        }
        .tint(tint)
    }

    private var deleteTitle: String { "Delete “\(draft.title.isEmpty ? "this event" : draft.title)”?" }

    // MARK: Sections

    private var titleSection: some View {
        Section {
            HStack(alignment: .center, spacing: 10) {
                TextField("Title", text: $draft.title, axis: .vertical)
                    .font(.system(size: 20, weight: .semibold))
                    .focused($focus, equals: .title)
                    .accessibilityIdentifier("eventTitle")
                    .submitLabel(.next)
                    .disabled(readOnly)
                Button { showingCalendarPicker = true } label: {
                    HStack(spacing: 5) {
                        Circle().fill(tint).frame(width: 12, height: 12)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9).frame(height: 30)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(readOnly)
                .accessibilityLabel("Calendar: \(source?.title ?? "None")")
            }
            if focus == .title && !titleSuggestions.isEmpty {
                // Titles from your past and upcoming events, like the Mac editor.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(titleSuggestions, id: \.self) { suggestion in
                            Button {
                                draft.title = suggestion
                                titleSuggestions = []
                                Haptics.tick()
                            } label: {
                                Text(suggestion).font(.subheadline.weight(.medium)).lineLimit(1)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(tint.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            Button { showingCalendarPicker = true } label: {
                HStack {
                    Text("Calendar").foregroundStyle(.primary)
                    Spacer()
                    Text(source?.title ?? "Choose").foregroundStyle(.secondary).lineLimit(1)
                    if let account = source?.account, !account.isEmpty { Text("· " + account).foregroundStyle(.tertiary).lineLimit(1) }
                    if !readOnly { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
                }
            }
            .buttonStyle(.row)
            .disabled(readOnly)
            locationRow
            if let item = resolver.item, !draft.location.trimmed.isEmpty, focus != .location {
                LocationMapPreview(item: item, location: draft.location)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            } else if let link = LocationDirections.webURL(for: draft.location) {
                Link(destination: link) { Label("Open meeting link", systemImage: "video") }
            } else if !mapPlaces, focus != .location, LocationDirections.isPlace(draft.location), !LocationDirections.isAddress(draft.location) {
                Button {
                    mapPlaces = true
                    resolver.resolve(draft.location, near: store.daylight.coordinate, allowPlaces: true)
                } label: { Label("Show on map", systemImage: "map") }
            }
        }
    }

    private var locationRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "mappin").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary).frame(width: 20)
                TextField("Location or video call", text: $draft.location)
                    .focused($focus, equals: .location)
                    .textContentType(.fullStreetAddress)
                    .disabled(readOnly)
                    .onChange(of: draft.location) { _, value in
                        if focus == .location { autocomplete.update(value, near: store.daylight.coordinate); mapPlaces = false }
                        resolver.resolve(value, near: store.daylight.coordinate, allowPlaces: mapPlaces)
                    }
                    .onChange(of: focus) { _, value in if value != .location { autocomplete.clear() } }
                if !draft.location.isEmpty && !readOnly && focus == .location {
                    Button { draft.location = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }.buttonStyle(.plain)
                }
            }
            if focus == .location && !autocomplete.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(autocomplete.suggestions) { suggestion in
                        Button {
                            draft.location = suggestion.location
                            autocomplete.clear()
                            focus = nil
                            // A chosen suggestion is a real place: show its map.
                            mapPlaces = true
                            resolver.resolve(suggestion.location, near: store.daylight.coordinate, allowPlaces: true)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(suggestion.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                if !suggestion.subtitle.isEmpty { Text(suggestion.subtitle).font(.caption).foregroundStyle(.secondary) }
                            }
                            .padding(.vertical, 7).padding(.leading, 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider().padding(.leading, 28)
                    }
                }.padding(.top, 6)
            }
        }
    }

    private var timeSection: some View {
        Section {
            Toggle("All-day", isOn: Binding(get: { draft.allDay }, set: { value in
                withAnimation {
                    let local = Calendar.current
                    if value {
                        let day = local.date(from: store.calendar.dateComponents([.year, .month, .day], from: draft.start))!
                        let last = local.date(from: store.calendar.dateComponents([.year, .month, .day], from: max(draft.start, draft.end.addingTimeInterval(-1))))!
                        draft.allDay = true
                        draft.start = day; draft.end = local.date(byAdding: .day, value: 1, to: last)!
                        draft.timeZoneID = ""
                        // Timed alert offsets don't carry over to all-day events.
                        if !draft.alerts.isEmpty { draft.alerts = []; draft.alertsChanged = true }
                    } else {
                        if draft.alerts.contains(where: { !EventAlertOptions.timed.contains($0) }) {
                            draft.alerts = EventAlertOptions.lastChoice.filter { EventAlertOptions.timed.contains($0) }
                            draft.alertsChanged = true
                        }
                        draft.allDay = false
                        draft.timeZoneID = store.primaryTimeZoneID
                        let day = store.calendar.date(from: local.dateComponents([.year, .month, .day], from: draft.start))!
                        draft.start = store.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
                        draft.end = draft.start.addingTimeInterval(3600)
                    }
                }
            }))
            .disabled(readOnly)
            DatePicker("Starts", selection: Binding(get: { draft.start }, set: { value in
                if draft.allDay {
                    // Count days rather than seconds so daylight-saving changes can't shift the end.
                    let local = Calendar.current
                    let lastDay = local.startOfDay(for: max(draft.start, draft.end.addingTimeInterval(-1)))
                    let days = max(1, (local.dateComponents([.day], from: local.startOfDay(for: draft.start), to: lastDay).day ?? 0) + 1)
                    let start = local.startOfDay(for: value)
                    draft.start = start
                    draft.end = local.date(byAdding: .day, value: days, to: start) ?? start.addingTimeInterval(Double(days) * 86400)
                } else {
                    let length = draft.end.timeIntervalSince(draft.start)
                    draft.start = value
                    draft.end = value.addingTimeInterval(max(300, length))
                }
            }), displayedComponents: draft.allDay ? [.date] : [.date, .hourAndMinute])
            .environment(\.timeZone, draft.allDay ? .current : editorTimeZone)
            .disabled(readOnly)
            DatePicker("Ends", selection: Binding(get: { draft.displayedEndDate(calendar: editorCalendar) }, set: { draft.setDisplayedEndDate($0, calendar: editorCalendar) }),
                       in: (draft.allDay ? editorCalendar.startOfDay(for: draft.start) : draft.start.addingTimeInterval(60))...,
                       displayedComponents: draft.allDay ? [.date] : [.date, .hourAndMinute])
            .environment(\.timeZone, draft.allDay ? .current : editorTimeZone)
            .disabled(readOnly)
            if !draft.allDay {
                Button { showingTimeZones = true } label: {
                    HStack {
                        Text("Time Zone").foregroundStyle(.primary)
                        Spacer()
                        Text(draft.timeZoneID.isEmpty ? "Floating" : TimeZoneCatalog.name(draft.timeZoneID)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.row)
                .disabled(readOnly)
                if let zone = TimeZone(identifier: draft.timeZoneID), zone.identifier != store.primaryTimeZoneID {
                    Text("Shows as " + EventTimeLabel.string(start: draft.start, end: draft.end, calendar: store.calendar, includeDuration: false) + " " + TimeZoneCatalog.genericAbbreviation(store.primaryTimeZone, at: draft.start) + " in your calendar")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker("Repeat", selection: $draft.repeatSchedule) {
                ForEach(EventRepeat.allCases.filter { $0 != .unchanged || draft.original?.recurring == true }) { schedule in
                    Text(schedule.label).tag(schedule)
                }
            }
            .disabled(readOnly)
            alertPicker(index: 0)
            if !draft.alerts.isEmpty { alertPicker(index: 1) }
            if draft.hasCustomAlerts && !draft.alertsChanged {
                Text("This event also has alerts at specific times; they’re kept unless you change the alerts here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !draft.allDay && draft.end > draft.start {
                Text("Duration: " + EventTimeLabel.duration(minutes: Int(draft.end.timeIntervalSince(draft.start) / 60)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } footer: {
            if draft.allDay { Text("Includes both the start and end dates.") }
            else if draft.original?.recurring == true { Text(draft.repeatSchedule == .unchanged ? "You’ll choose whether changes apply to this occurrence or future ones." : "Repeat changes apply to this and future events.") }
        }
    }

    private var detailsSection: some View {
        Section {
            if showLink || readOnly && !draft.url.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "link").foregroundStyle(.secondary).frame(width: 20)
                    TextField("Add a link or Notion page", text: $draft.url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus, equals: .link)
                        .disabled(readOnly)
                    if let url = draft.eventURL, focus != .link {
                        Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                    }
                }
                if !draft.url.trimmed.isEmpty && draft.eventURL == nil {
                    Text("Enter a valid URL, such as https://example.com").font(.caption).foregroundStyle(.red)
                }
            }
            NotionLinkSection(url: $draft.url, title: draft.title, notes: $draft.notes, readOnly: readOnly, location: draft.location)
            if showNotes || readOnly && !draft.notes.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "note.text").foregroundStyle(.secondary).frame(width: 20).padding(.top, 8)
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...14)
                        .focused($focus, equals: .notes)
                        .padding(.vertical, 6)
                        .disabled(readOnly)
                }
                if let original = initial.originalNotes, CalendarNotePreview.containsHTML(original), draft.notes == baseline.notes {
                    Text("Formatted notes are shown as plain text. They stay formatted unless you edit them.").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            if !readOnly && (!showNotes || !showLink) {
                HStack(spacing: 10) {
                    if !showNotes { addButton("Notes", "note.text") { showNotes = true; focus = .notes } }
                    if !showLink { addButton("Link", "link") { showLink = true; focus = .link } }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
        }
    }

    /// One alert slot; choosing "None" for the first slot clears both.
    private func alertPicker(index: Int) -> some View {
        let options = draft.allDay ? EventAlertOptions.allDay : EventAlertOptions.timed
        let current = index < draft.alerts.count ? draft.alerts[index] : nil
        let choices = (options + [current].compactMap { $0 }).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
        return Picker(index == 0 ? "Alert" : "Second Alert", selection: Binding<Int?>(get: { current }, set: { value in
            var alerts = draft.alerts
            if let value {
                if index < alerts.count { alerts[index] = value } else { alerts.append(value) }
            } else if index < alerts.count {
                alerts.remove(at: index)
            }
            if index == 0 && value == nil { alerts = [] }
            draft.alerts = alerts
            draft.alertsChanged = true
        })) {
            Text("None").tag(Int?.none)
            ForEach(choices, id: \.self) { minutes in
                Text(EventAlertOptions.label(minutes, allDay: draft.allDay)).tag(Int?.some(minutes))
            }
        }
        .disabled(readOnly)
    }

    private func addButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.primary.opacity(0.05), in: Capsule())
        }.buttonStyle(.plain)
    }

    private var actionsSection: some View {
        Section {
            if let original = draft.original {
                Button { store.duplicate(original); onClose() } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                if original.writable && !original.allDay && store.live {
                    Button {
                        // A confirmation for meetings/repeating events appears once the editor closes.
                        if store.moveToBank(original) || store.pendingConfirmation != nil { onClose() }
                    } label: { Label("Move to Event Bank", systemImage: "tray.and.arrow.down") }
                }
                if original.writable {
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Event", systemImage: "trash") }
                }
            }
        }
    }

    // MARK: Actions

    private func updateTitleSuggestions(_ value: String) {
        let query = value.trimmed
        guard isNew, let titleIndex, query.count >= 2 else { if !titleSuggestions.isEmpty { titleSuggestions = [] }; return }
        let matches = titleIndex.titleSuggestions(query, excluding: nil, reference: draft.start)
            .filter { $0.caseInsensitiveCompare(query) != .orderedSame }
        titleSuggestions = Array(matches.prefix(4))
    }

    private func save() {
        guard canSave else { return }
        if NotionEditingRegistry.hasUnsavedChanges {
            store.message = "You have unsaved Notion page edits. Save or discard them in the page reader first."
            return
        }
        if draft.original?.recurring == true && draft.repeatSchedule == .unchanged && store.live {
            recurringChoice = true
            return
        }
        if draft.original?.hasGuests == true && store.live {
            store.pendingConfirmation = PendingConfirmation(title: "Save changes?", message: "This event has guests. Saving may send them an update.", confirmTitle: "Save") {
                commit(span: .thisEvent)
            }
            onClose()
            return
        }
        commit(span: .thisEvent)
    }
    private func commit(span: EKSpan) {
        var value = draft
        // Keep formatted (HTML) notes when the plain-text view wasn't edited.
        if let original = initial.originalNotes, CalendarNotePreview.containsHTML(original), draft.notes == baseline.notes { value.notes = original }
        if store.save(value, span: span) {
            Haptics.success()
            onClose()
        }
    }
    private func delete(_ span: EKSpan) {
        guard let original = draft.original else { return }
        store.delete(original, span: span)
        onClose()
    }
}

// MARK: - Attendees (ported from the Mac editor)

private enum AttendeeStyle {
    static func color(_ status: InvitationStatus, organizer: Bool = false) -> Color {
        if organizer { return .blue }
        switch status {
        case .accepted: return .green
        case .maybe: return .orange
        case .declined: return .red
        default: return .secondary
        }
    }
    static func label(_ status: InvitationStatus) -> String {
        switch status {
        case .accepted: return "Going"
        case .unanswered: return "No reply"
        default: return status.label.isEmpty ? "Unknown" : status.label
        }
    }
    static func rank(_ person: EventAttendee) -> Int {
        if person.isOrganizer { return 0 }
        switch person.response {
        case .accepted: return 1
        case .maybe: return 2
        case .unanswered, .none, .delegated: return 3
        case .declined: return 4
        }
    }
}

struct AttendeesSection: View {
    let attendees: [EventAttendee]
    @State private var filter: InvitationStatus?
    @State private var expanded = false
    private var visible: [EventAttendee] {
        attendees.filter { filter == nil || (!$0.isOrganizer && $0.response == filter) }
            .sorted { AttendeeStyle.rank($0) == AttendeeStyle.rank($1) ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending : AttendeeStyle.rank($0) < AttendeeStyle.rank($1) }
    }
    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([InvitationStatus.accepted, .maybe, .unanswered, .declined], id: \.rawValue) { status in
                        let count = attendees.filter { !$0.isOrganizer && $0.response == status }.count
                        if count > 0 {
                            Button { filter = filter == status ? nil : status } label: {
                                Text("\(count) " + AttendeeStyle.label(status)).font(.caption.weight(.semibold))
                                    .padding(.horizontal, 9).padding(.vertical, 5)
                                    .foregroundStyle(AttendeeStyle.color(status))
                                    .background(AttendeeStyle.color(status).opacity(filter == status ? 0.22 : 0.1), in: Capsule())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            ForEach(expanded ? visible : Array(visible.prefix(6))) { person in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(person.name + (person.isCurrentUser ? " (you)" : "")).font(.subheadline.weight(person.isCurrentUser ? .semibold : .medium)).lineLimit(1)
                        if let email = person.email, email.localizedCaseInsensitiveCompare(person.name) != .orderedSame {
                            Text(email).font(.caption).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    Label(person.isOrganizer ? "Organizer" : AttendeeStyle.label(person.response), systemImage: person.responseIcon)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AttendeeStyle.color(person.response, organizer: person.isOrganizer))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(AttendeeStyle.color(person.response, organizer: person.isOrganizer).opacity(0.1), in: Capsule())
                }
            }
            if visible.count > 6 {
                Button(expanded ? "Show fewer" : "Show all \(visible.count)") { withAnimation { expanded.toggle() } }
            }
        } header: {
            Text("Attendees · \(attendees.count)")
        }
    }
}

/// Apple's event view handles invitation replies (Accept / Maybe / Decline).
struct InvitationResponseView: UIViewControllerRepresentable {
    let event: EKEvent
    let store: EKEventStore
    var onDone: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = EKEventViewController()
        controller.event = event
        controller.allowsEditing = false
        controller.allowsCalendarPreview = true
        controller.delegate = context.coordinator
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in context.coordinator.onDone() })
        return UINavigationController(rootViewController: controller)
    }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
    final class Coordinator: NSObject, EKEventViewDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func eventViewController(_ controller: EKEventViewController, didCompleteWith action: EKEventViewAction) { onDone() }
    }
}

// MARK: - Calendar picker

struct CalendarPickerView: View {
    @ObservedObject var store: CalendarStore
    @Binding var selection: String
    var writableOnly = true
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    private var sections: [(String, [CalendarSource])] {
        let candidates = store.sources.filter { !$0.isArchived && (!writableOnly || $0.writable) }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = candidates.filter { source in terms.allSatisfy { source.title.localizedCaseInsensitiveContains($0) || source.account.localizedCaseInsensitiveContains($0) } }
        return Dictionary(grouping: matches, by: \.account).map { ($0.key, $0.value.sorted(by: CalendarSourceOrder.precedes)) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }
    var body: some View {
        NavigationStack {
            List {
                ForEach(sections, id: \.0) { account, sources in
                    Section(account.isEmpty ? "Other" : account) {
                        ForEach(sources) { source in
                            Button {
                                selection = source.id
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Circle().fill(source.swiftUIColor).frame(width: 14, height: 14)
                                    Text(source.title).foregroundStyle(.primary)
                                    Spacer()
                                    if !source.writable { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary) }
                                    if source.id == selection { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(source.swiftUIColor) }
                                }
                            }
                            .buttonStyle(.row)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search calendars")
            .navigationTitle("Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
