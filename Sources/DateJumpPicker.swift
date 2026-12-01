import SwiftUI
import AppKit

// Numeric dates deliberately use month/day, independent of system locale.
// Missing years use the current year; the picker always previews the full date.
enum DateJumpParser {
    private static let whitespace = try! NSRegularExpression(pattern:"\\s+")
    private static let formats = [
        #"^(\d{4})[/-](\d{1,2})[/-](\d{1,2})$"#,
        #"^(\d{1,2})[/-](\d{1,2})(?:[/-](\d{4}|\d{2}))?$"#,
        #"^([a-z]+)\s*(\d{1,2})(?:st|nd|rd|th)?(?:[ /-]+(\d{4}|\d{2}))?$"#,
        #"^(\d{1,2})(?:st|nd|rd|th)?\s*([a-z]+)(?:[ /-]+(\d{4}|\d{2}))?$"#
    ].map { try! NSRegularExpression(pattern:$0) }
    private static let months: [String:Int] = {
        let names = ["january","february","march","april","may","june","july","august","september","october","november","december"]
        var values = ["sept":9]
        for (index,name) in names.enumerated() { values[name] = index+1; values[String(name.prefix(3))] = index+1 }
        return values
    }()
    static func parse(_ input: String, reference: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard !input.isEmpty, input.utf16.count <= 128 else { return nil }
        let normalized = input.lowercased().replacingOccurrences(of:",",with:" ").replacingOccurrences(of:".",with:" ")
        let text = whitespace.stringByReplacingMatches(in:normalized,range:NSRange(normalized.startIndex...,in:normalized),withTemplate:" ").trimmingCharacters(in:.whitespacesAndNewlines)
        let relative = ["today":0,"tomorrow":1,"yesterday":-1]
        if let days = relative[text] { return calendar.date(byAdding:.day,value:days,to:calendar.startOfDay(for:reference)) }
        if let date = PaletteDateExpressions.parse(text,reference:reference,calendar:calendar) { return date }
        let currentYear = calendar.component(.year,from:reference)
        func captures(_ index: Int) -> [String]? {
            guard let match = formats[index].firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
            return (1..<match.numberOfRanges).map { Range(match.range(at:$0),in:text).map { String(text[$0]) } ?? "" }
        }
        func date(month: Int, day: Int, year: String = "") -> Date? {
            var yearValue = year.isEmpty ? currentYear : (Int(year) ?? 0)
            if year.count == 2 { yearValue += 2000 }
            guard (1...9999).contains(yearValue), (1...12).contains(month), (1...31).contains(day),
                  let result = calendar.date(from:DateComponents(year:yearValue,month:month,day:day)),
                  calendar.component(.year,from:result) == yearValue,
                  calendar.component(.month,from:result) == month,
                  calendar.component(.day,from:result) == day else { return nil }
            return calendar.startOfDay(for:result)
        }
        if let parts = captures(0) {
            return date(month:Int(parts[1])!,day:Int(parts[2])!,year:parts[0])
        }
        if let parts = captures(1) {
            return date(month:Int(parts[0])!,day:Int(parts[1])!,year:parts[2])
        }
        if let parts = captures(2), let number = months[parts[0]] {
            return date(month:number,day:Int(parts[1])!,year:parts[2])
        }
        if let parts = captures(3), let number = months[parts[1]] {
            return date(month:number,day:Int(parts[0])!,year:parts[2])
        }
        return nil
    }
}


@MainActor final class DateJumpSession: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { rebuild(resetSelection:true); searchEvents() } } }
    @Published private(set) var result: Date?
    @Published private(set) var items: [PaletteItem] = []
    @Published var selectedIndex = 0
    @Published private(set) var keyboardScrollID: String?
    @Published private(set) var generation = UUID()
    @Published private(set) var isSearching = false
    @Published private(set) var searchError: String?
    private(set) var calendar = Calendar.current
    private(set) var reference = Date()
    private var sources: [String:String] = [:]
    private var primary = ""
    private var comparisons: [String] = []
    private var seed = PaletteEventIndex([])
    private var broad: PaletteEventIndex?
    private var matches: [CalendarEntry] = []
    private var loadingIndex = false
    private var searchWork: DispatchWorkItem?
    private var searchToken = UUID()
    private let searchQueue = DispatchQueue(label:"sunshine.palette.filter",qos:.userInitiated)
    var onContentChange: (() -> Void)?
    var listHeight: CGFloat { max(64,CGFloat(min(5,items.count))*56) }
    var preferredHeight: CGFloat { 126+listHeight }
    var emptyMessage: String {
        guard let command = PaletteTimeZones.command(query) else { return "No matching command or events" }
        guard !PaletteTimeZones.matches(command.query).isEmpty else { return "No matching time zone. Try London or Europe/London." }
        if command.operation == .primary { return "That is already your primary time zone." }
        if command.operation == .remove { return "That isn’t a comparison time zone in your ribbon." }
        return "That time zone is already in your ribbon."
    }
    var footerHint: String {
        if result != nil { return "Month/day · "+String(calendar.component(.year,from:reference)) }
        if PaletteTimeZones.command(query) != nil { return "Time-zone ribbon" }
        if items.contains(where:{ if case .create = $0.action { return true }; return false }) { return "Opens an editable event draft" }
        return query.isEmpty ? "Try dinner · Dec 11 · add London" : "Events: past year · next 2 years"
    }
    var selectedAction: PaletteAction? { items.indices.contains(selectedIndex) ? items[selectedIndex].action : nil }
    func reset(calendar: Calendar, reference: Date = Date(), events: [CalendarEntry] = [], sources: [CalendarSource] = [], primary: String? = nil, comparisons: [String] = []) {
        searchWork?.cancel(); searchToken = UUID()
        self.calendar = calendar; self.reference = reference
        self.sources = Dictionary(sources.map { ($0.id,$0.title) },uniquingKeysWith:{ first,_ in first })
        self.primary = primary ?? calendar.timeZone.identifier; self.comparisons = comparisons
        seed = PaletteEventIndex(events); broad = nil; matches = []; loadingIndex = false; isSearching = false; searchError = nil
        query = ""; result = nil; items = []; selectedIndex = 0; keyboardScrollID = nil; generation = UUID()
        onContentChange?()
    }
    func beginIndexLoad() { loadingIndex = true }
    func receiveIndex(_ index: PaletteEventIndex, error: String? = nil) { broad = index; loadingIndex = false; searchError = error; searchEvents() }
    func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = (selectedIndex+delta+items.count)%items.count
        keyboardScrollID = items[selectedIndex].id
    }
    private func label(_ date: Date, format: String = "EEE, MMM d, yyyy") -> String { CalendarDateFormatting.string(date,timeZone:calendar.timeZone,format:format) }
    private func zoneName(_ id: String) -> String { TimeZoneCatalog.name(id) }
    private func publish(_ values: [PaletteItem], reset: Bool) {
        let previous = items.indices.contains(selectedIndex) ? items[selectedIndex].id : nil
        items = values
        selectedIndex = reset ? 0 : (values.firstIndex(where:{ $0.id == previous }) ?? 0)
        if reset { keyboardScrollID = values.first?.id }
        onContentChange?()
    }
    private func actionNeedsReplacement(_ action: PaletteAction) -> Bool { if case .chooseReplacement = action { return true }; return false }
    private func rebuild(resetSelection: Bool) {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        if resetSelection { matches = seed.matches(text,reference:reference) }
        result = DateJumpParser.parse(text,reference:reference,calendar:calendar)
        var values: [PaletteItem] = []
        let helpWords = ["shortcut","hotkey","keyboard","help","commands"]
        if text.isEmpty || helpWords.contains(where:{ $0.contains(text.lowercased()) || text.lowercased().contains($0) }) {
            values.append(PaletteItem(id:"shortcuts",title:"Show keyboard shortcuts",subtitle:"Search all keys and mouse gestures · ⌘/",symbol:"keyboard",date:nil,color:.secondaryLabelColor,action:.shortcuts))
        }
        if let date = result { values.append(PaletteItem(id:"date",title:label(date,format:"EEEE, MMMM d, yyyy"),subtitle:"Jump to this date",symbol:"calendar",date:date,color:.controlAccentColor,action:.jump(date))) }
        let zone = PaletteTimeZones.command(text)
        let zones = zone.map { PaletteTimeZones.matches($0.query) } ?? []
        if let zone, !zones.isEmpty {
            for id in zones {
                if zone.operation == .add && (id == primary || comparisons.contains(id)) { continue }
                if zone.operation == .primary && id == primary { continue }
                if zone.operation == .remove && !comparisons.contains(id) { continue }
                let verb = zone.operation == .primary ? "Make primary: " : (zone.operation == .remove ? "Remove: " : "Add: ")
                let action: PaletteAction = zone.operation == .add && comparisons.count >= 2 ? .chooseReplacement(id) : .timeZone(zone.operation,id)
                let zone = TimeZone(identifier:id)!
                let detail = (zone.localizedName(for:.generic,locale:.current) ?? id)+" · "+CalendarDateFormatting.string(reference,timeZone:zone,format:"h:mm a").lowercased()
                values.append(PaletteItem(id:"zone-"+id,title:verb+zoneName(id),subtitle:actionNeedsReplacement(action) ? "Choose which comparison time zone to replace" : detail,symbol:"globe",date:nil,color:.systemTeal,action:action))
            }
        } else if let proposal = PaletteEventParser.parse(text,reference:reference,calendar:calendar) {
            let time = proposal.allDay ? "All day" : CalendarDateFormatting.string(proposal.start,timeZone:calendar.timeZone,format:"h:mma").lowercased()+" · "+BankTask.durationLabel(proposal.minutes)
            values.append(PaletteItem(id:"create",title:"Review new event: "+proposal.title,subtitle:label(proposal.start)+" · "+time+(proposal.location.isEmpty ? "" : " · "+proposal.location),symbol:"plus",date:nil,color:.systemGreen,action:.create(proposal)))
        }
        if zone == nil || zones.isEmpty {
            for event in matches {
                let clock = event.allDay ? "All day" : EventTimeLabel.string(start:event.start,end:event.end,calendar:calendar,includeDuration:false)
                values.append(PaletteItem(id:"event-"+event.id,title:event.displayTitle,subtitle:label(event.start)+" · "+clock+" · "+(sources[event.calendarID] ?? "Calendar")+(event.location.isEmpty ? "" : " · "+event.location),symbol:"calendar",date:event.start,color:event.color,action:.openEvent(event)))
            }
        }
        publish(values,reset:resetSelection)
    }
    private func searchEvents() {
        searchWork?.cancel(); searchToken = UUID()
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.count >= 2, PaletteTimeZones.command(text) == nil else { isSearching = false; return }
        guard let index = broad else { isSearching = loadingIndex; return }
        let token = searchToken, generation = self.generation, reference = self.reference
        isSearching = true
        let work = DispatchWorkItem { [weak self] in
            let events = index.matches(text,reference:reference)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.searchToken == token, self.generation == generation else { return }
                self.matches = events; self.isSearching = false; self.rebuild(resetSelection:false)
            }
        }
        searchWork = work; searchQueue.asyncAfter(deadline:.now()+0.10,execute:work)
    }
    func showReplacementChoices(for id: String) {
        publish(comparisons.enumerated().map { slot,old in
            PaletteItem(id:"replace-\(slot)",title:"Replace "+zoneName(old),subtitle:"Show "+zoneName(id)+" as a comparison time zone",symbol:"arrow.left.arrow.right",date:nil,color:.systemTeal,action:.replaceTimeZone(id,slot))
        },reset:true)
    }
}

struct DateJumpPicker: View {
    @ObservedObject var session: DateJumpSession
    var perform: (PaletteAction) -> Void
    var cancel: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:7) {
                Image(systemName:"sparkle.magnifyingglass").foregroundStyle(Color.accentColor)
                Text("Sunshine commands").fontWeight(.medium)
                Spacer()
                Text("esc").appFont(size:9).foregroundStyle(.tertiary)
                    .padding(.horizontal,5).padding(.vertical,2)
                    .overlay(RoundedRectangle(cornerRadius:4).strokeBorder(Color.primary.opacity(0.09),lineWidth:0.5))
            }.appFont(size:11).foregroundStyle(.secondary).padding(.bottom,12)
            HStack(spacing:10) {
                Image(systemName:"magnifyingglass").appFont(size:17).foregroundStyle(.tertiary)
                TextField("Search, jump, or create…",text:$session.query).textFieldStyle(.plain)
                    .appFont(size:20,weight:.medium).focused($focused)
                    .accessibilityLabel("Calendar command or event search")
                    .onSubmit { if let action = session.selectedAction { perform(action) } }
            }.padding(.bottom,14)
            Rectangle().fill(Color.primary.opacity(0.07)).frame(height:0.5)
            Group {
                if !session.items.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing:0) {
                                ForEach(Array(session.items.enumerated()),id:\.element.id) { index,item in
                                    let isSelected = index == session.selectedIndex
                                    Button { perform(item.action) } label: {
                                        HStack(spacing:10) {
                                            if let date = item.date {
                                                VStack(spacing:0) {
                                                    Text(CalendarDateFormatting.string(date,timeZone:session.calendar.timeZone,format:"MMM").uppercased()).appFont(size:8,weight:.semibold)
                                                    Text(String(session.calendar.component(.day,from:date))).appFont(size:17,weight:.semibold)
                                                }.frame(width:AppTextSize.points(38),height:AppTextSize.points(40))
                                                    .foregroundStyle(Color(nsColor:item.color))
                                                    .background(Color(nsColor:item.color).opacity(0.10),in:RoundedRectangle(cornerRadius:7))
                                            } else {
                                                Image(systemName:item.symbol).appFont(size:16).foregroundStyle(Color(nsColor:item.color))
                                                    .frame(width:AppTextSize.points(38),height:AppTextSize.points(40))
                                            }
                                            VStack(alignment:.leading,spacing:3) {
                                                Text(item.title).appFont(size:12,weight:.medium).lineLimit(1)
                                                Text(item.subtitle).appFont(size:9).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Spacer(minLength:2)
                                            Image(systemName:"return").appFont(size:10).foregroundStyle(.tertiary).opacity(isSelected ? 1 : 0)
                                        }.padding(.horizontal,6).frame(maxWidth:.infinity,alignment:.leading).frame(height:AppTextSize.points(52))
                                            .background(isSelected ? Color.primary.opacity(0.045) : .clear,in:RoundedRectangle(cornerRadius:8))
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain).padding(.vertical,AppTextSize.points(2))
                                        .onHover { if $0 { session.selectedIndex = index } }
                                        .accessibilityLabel(item.title+". "+item.subtitle)
                                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                                        .id(item.id)
                                }
                            }
                        }.scrollIndicators(.hidden)
                            .onChange(of:session.keyboardScrollID) { _,id in if let id { proxy.scrollTo(id,anchor:.center) } }
                    }
                } else if session.query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    HStack(spacing:8) { quickDate("Today",days:0); quickDate("Tomorrow",days:1); Spacer(minLength:0) }
                } else {
                    VStack(alignment:.leading,spacing:4) {
                        Text(session.searchError ?? (session.isSearching ? "Searching other dates…" : session.emptyMessage)).appFont(size:11).foregroundStyle(.secondary)
                        Text("Try dinner, next Friday, Lunch tomorrow at noon, or add London.").appFont(size:9).foregroundStyle(.tertiary)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }.frame(height:AppTextSize.points(session.listHeight))
            HStack {
                Text(session.footerHint).appFont(size:9).foregroundStyle(.tertiary)
                Spacer()
                Text("↑↓ Select   ↵ Open").appFont(size:9).foregroundStyle(.tertiary)
            }
        }.padding(18)
            .frame(width:AppTextSize.points(440),height:AppTextSize.points(session.preferredHeight))
            .background(Color(nsColor:.windowBackgroundColor),in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Color.primary.opacity(0.10),lineWidth:0.5))
            .onAppear { focused = true }
            .onChange(of:session.generation) { _,_ in focused = true }
            .onExitCommand { cancel() }
    }
    private func quickDate(_ title: String, days: Int) -> some View {
        Button {
            if let date = session.calendar.date(byAdding:.day,value:days,to:session.calendar.startOfDay(for:session.reference)) { perform(.jump(date)) }
        } label: {
            Text(title).appFont(size:11,weight:.medium).padding(.horizontal,11).padding(.vertical,7)
                .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:7))
        }.buttonStyle(.plain)
    }
}

private final class DateJumpPanel: NSPanel {
    var cancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { cancel?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 || (event.charactersIgnoringModifiers?.lowercased() == "k" && event.modifierFlags.intersection([.command,.shift,.control,.option]) == .command) { cancel?(); return true }
        return super.performKeyEquivalent(with:event)
    }
}

@MainActor final class DateJumpPresenter: NSObject, NSWindowDelegate {
    static let shared = DateJumpPresenter()
    let session = DateJumpSession()
    private(set) var panel: NSPanel?
    private var hosting: NSHostingView<AnyView>?
    private var outsideMonitor: Any?
    private var keyMonitor: Any?
    private var resizeQueued = false
    private weak var model: CalendarModel?
    private weak var parent: NSWindow?
    var isPresented: Bool { panel?.isVisible == true }
    func prepare() {
        guard panel == nil else { return }
        let panel = DateJumpPanel(contentRect:.zero,styleMask:[.borderless],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.hasShadow = true; panel.level = .floating; panel.hidesOnDeactivate = true
        panel.delegate = self; panel.cancel = { [weak self] in self?.dismiss() }
        let hosting = NSHostingView(rootView:AnyView(DateJumpPicker(session:session,perform:{ [weak self] in self?.perform($0) },cancel:{ [weak self] in self?.dismiss() })))
        hosting.sizingOptions = []
        let size = CGSize(width:AppTextSize.points(440),height:AppTextSize.points(190))
        hosting.frame = NSRect(origin:.zero,size:size)
        panel.contentView = hosting; panel.setContentSize(size)
        self.panel = panel; self.hosting = hosting
        session.onContentChange = { [weak self] in self?.scheduleResize() }
        // Build the tiny view and parser once, before the first invocation.
        _ = DateJumpParser.parse("12/11")
        _ = PaletteTimeZones.matches("Europe/London")
        hosting.layoutSubtreeIfNeeded()
    }
    func show(model: CalendarModel, parent: NSWindow) {
        prepare()
        guard let panel else { return }
        if panel.isVisible { dismiss(); return }
        self.model = model; self.parent = parent
        session.reset(calendar:model.calendar,events:model.entries,sources:model.sources,primary:model.primaryTimeZoneID,comparisons:model.comparisonTimeZones)
        if model.live {
            session.beginIndexLoad()
            let generation = session.generation
            PaletteEventSearchWorker.shared.load(calendarIDs:Set(model.sources.map(\.id)),reference:session.reference,calendar:model.calendar) { [weak self, weak model] index,error in
                guard let self, let model, self.model === model, self.session.generation == generation else { return }
                self.session.receiveIndex(index,error:error)
            }
        } else { session.receiveIndex(PaletteEventIndex(model.palettePreviewEvents)) }
        let size = CGSize(width:AppTextSize.points(440),height:AppTextSize.points(190))
        panel.setContentSize(size)
        let screen = parent.screen?.visibleFrame ?? parent.frame
        let x = min(screen.maxX-size.width-12,max(screen.minX+12,parent.frame.midX-size.width/2))
        let y = min(screen.maxY-size.height-12,max(screen.minY+12,parent.frame.maxY-min(180,parent.frame.height*0.22)-size.height))
        panel.setFrameOrigin(NSPoint(x:x,y:y))
        parent.addChildWindow(panel,ordered:.above)
        hosting?.needsLayout = true; hosting?.layoutSubtreeIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        func input(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { input(in:$0) }.first
        }
        if let view = hosting, let field = input(in:view) { panel.makeFirstResponder(field); field.selectText(nil) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self, weak panel] event in
            guard let self, event.window === panel, event.modifierFlags.intersection([.command,.shift,.control,.option]).isEmpty else { return event }
            if let editor = panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            if event.keyCode == 125 { self.session.moveSelection(1); return nil }
            if event.keyCode == 126 { self.session.moveSelection(-1); return nil }
            if event.keyCode == 36 || event.keyCode == 76 { guard !event.isARepeat else { return nil }; if let action = self.session.selectedAction { self.perform(action) }; return nil }
            return event
        }
        outsideMonitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) { [weak self, weak panel] event in
            if event.window !== panel { self?.dismiss() }
            return event
        }
    }
    func dismiss() {
        let owner = parent
        // Clear ownership before ordering out: resign-key notifications may
        // arrive synchronously and must not re-enter dismissal.
        model = nil; parent = nil
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor); self.outsideMonitor = nil }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        if let panel { owner?.removeChildWindow(panel); panel.orderOut(nil) }
        if NSApp.isActive { owner?.makeKey() }
    }
    func windowDidResignKey(_ notification: Notification) { if model != nil { dismiss() } }
    private func scheduleResize() {
        guard !resizeQueued else { return }
        resizeQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeQueued = false
            guard let panel = self.panel else { return }
            let size = CGSize(width:AppTextSize.points(440),height:AppTextSize.points(self.session.preferredHeight))
            guard abs(panel.frame.height-size.height) > 0.5 || abs(panel.frame.width-size.width) > 0.5 else { return }
            let top = panel.frame.maxY
            panel.setContentSize(size)
            panel.setFrameOrigin(NSPoint(x:panel.frame.minX,y:top-size.height))
        }
    }
    private func perform(_ action: PaletteAction) {
        guard let model else { return }
        if case .chooseReplacement(let id) = action { session.showReplacementChoices(for:id); return }
        dismiss()
        model.performPaletteAction(action)
    }
}
