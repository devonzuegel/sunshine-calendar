import AppKit
import SwiftUI

struct SunshineShortcut: Identifiable {
    let group: String
    let title: String
    let keys: [String]
    let context: String
    var id: String { group+title }
    func matches(_ query: String) -> Bool {
        let text = (group+" "+title+" "+keys.joined(separator:" ")+" "+context)
            .replacingOccurrences(of:"⌘",with:"⌘ command cmd ")
            .replacingOccurrences(of:"⇧",with:"⇧ shift ")
            .replacingOccurrences(of:"⌃",with:"⌃ control ctrl ")
            .folding(options:[.caseInsensitive,.diacriticInsensitive],locale:.current)
        return query.replacingOccurrences(of:"+",with:" ")
            .replacingOccurrences(of:"⌘",with:" command ")
            .replacingOccurrences(of:"⇧",with:" shift ")
            .replacingOccurrences(of:"⌃",with:" control ").split(whereSeparator: { $0.isWhitespace }).allSatisfy {
            text.contains($0.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:.current))
        }
    }
    static let all: [Self] = [
        .init(group:"Navigation",title:"Command palette / jump to date",keys:["⌘","K"],context:"Search events, type a date, or create an event"),
        .init(group:"Navigation",title:"Jump to today",keys:["T"],context:"Outside text fields and event editors"),
        .init(group:"Navigation",title:"Show 1–7 days",keys:["1–7"],context:"Press the number of days you want; outside text fields"),
        .init(group:"Navigation",title:"Show week",keys:["W"],context:"Outside text fields, with no event selected"),
        .init(group:"Navigation",title:"Toggle month detail",keys:["M"],context:"Outside text fields, with no event selected"),
        .init(group:"Navigation",title:"Previous / next period",keys:["⌘","← / →"],context:"Move by the current calendar view"),
        .init(group:"Navigation",title:"Next calendar view",keys:["⌃","Tab"],context:"Outside event editors"),
        .init(group:"Navigation",title:"Previous calendar view",keys:["⌃","⇧","Tab"],context:"Outside event editors"),
        .init(group:"Events",title:"New event",keys:["⌘","N"],context:"Opens an editable event draft"),
        .init(group:"Events",title:"Open selected event",keys:["Space"],context:"One regular calendar event selected"),
        .init(group:"Events",title:"Select multiple events",keys:["⌘","Click"],context:"Click events in the main calendar"),
        .init(group:"Events",title:"Delete selected events",keys:["Delete"],context:"Calendar selection; read-only events are protected"),
        .init(group:"Event Bank",title:"Expand / collapse bank",keys:["B"],context:"Outside text fields and event editors"),
        .init(group:"Event Bank",title:"Select all bank tasks",keys:["⌘","A"],context:"While the event bank has focus"),
        .init(group:"Event Bank",title:"Delete selected bank tasks",keys:["Delete"],context:"While the event bank has focus"),
        .init(group:"Editing",title:"Copy selection",keys:["⌘","C"],context:"Text, calendar events, or bank tasks, depending on focus"),
        .init(group:"Editing",title:"Cut selection",keys:["⌘","X"],context:"Text, calendar events, or bank tasks, depending on focus"),
        .init(group:"Editing",title:"Paste",keys:["⌘","V"],context:"Into the focused text field, calendar, or bank"),
        .init(group:"Editing",title:"Undo",keys:["⌘","Z"],context:"Text editing or the latest calendar/bank change"),
        .init(group:"Editing",title:"Redo",keys:["⌘","⇧","Z"],context:"Text editing or calendar/bank history"),
        .init(group:"Editing",title:"Save event",keys:["Return"],context:"In the event editor; Return inside notes makes a new line"),
        .init(group:"Editing",title:"Cancel / close",keys:["Esc"],context:"Close editors or the palette; cancel a calendar drag"),
        .init(group:"Editing",title:"Bold / italic notes",keys:["⌘","B / I"],context:"While editing notes or supported Notion text"),
        .init(group:"Editing",title:"Emoji suggestions",keys:[": + text"],context:"Type a colon followed by a name in supported event fields"),
        .init(group:"Weather & appearance",title:"Expand / collapse meeting availability",keys:["A"],context:"Outside text fields and event editors; a narrow rail remains visible when collapsed"),
        .init(group:"Weather & appearance",title:"Toggle weather overlay",keys:["⇧","W"],context:"Outside text fields and event editors"),
        .init(group:"Weather & appearance",title:"Show / hide calendar list",keys:["S"],context:"Outside text fields and event editors"),
        .init(group:"Weather & appearance",title:"Larger / smaller text",keys:["⌘","+ / −"],context:"Adjust the app’s text size"),
        .init(group:"Weather & appearance",title:"Reset text size",keys:["⌘","0"],context:"Restore the default text scale"),
        .init(group:"App",title:"Play / pause Focus with media key",keys:["⏯ / F8"],context:"Also works in the background after starting Focus audio; macOS routes media keys to its current player"),
        .init(group:"App",title:"Previous / next Focus track",keys:["↑ / ↓"],context:"Track list is focused automatically when Focus opens; Tab moves to other controls"),
        .init(group:"App",title:"Start / pause Pomodoro",keys:["⌘","F"],context:"Starts, pauses, or resumes the timer; outside text fields and event editors"),
        .init(group:"App",title:"Play / pause Focus sound",keys:["⇧","F"],context:"Outside text fields and event editors"),
        .init(group:"App",title:"Show / hide Focus",keys:["F"],context:"Outside text fields and event editors"),
        .init(group:"App",title:"Keyboard shortcuts",keys:["⌘","/"],context:"Also in Help and the command palette"),
        .init(group:"App",title:"Refresh calendars",keys:["⌘","R"],context:"Read the latest calendars from this Mac"),
        .init(group:"App",title:"Restart Sunshine",keys:["⌘","⇧","R"],context:"Close the event editor first"),
        .init(group:"Mouse & trackpad",title:"Move a shared event boundary",keys:["⌘","⇧","Drag"],context:"Grab where one timed event ends and another starts; both resize together"),
        .init(group:"Mouse & trackpad",title:"Use 5-minute increments",keys:["⌘","Drag"],context:"Normal dragging uses 15-minute steps; Command switches to 5 minutes and overrides Shift"),
        .init(group:"Mouse & trackpad",title:"Fine time adjustment",keys:["⇧","Drag"],context:"1-minute snapping instead of the usual 15-minute snapping"),
        .init(group:"Mouse & trackpad",title:"Create a timed event",keys:["Drag"],context:"Drag across empty time in the calendar"),
        .init(group:"Mouse & trackpad",title:"Create a multi-day all-day event",keys:["Drag"],context:"Drag across days in the all-day bar"),
        .init(group:"Mouse & trackpad",title:"Resize an event",keys:["Drag edge"],context:"Top/bottom for timed events; left/right for all-day events"),
        .init(group:"Mouse & trackpad",title:"Schedule / unschedule an event",keys:["Drag"],context:"Drag between the event bank and the main calendar"),
        .init(group:"Mouse & trackpad",title:"Resize weather or bank panel",keys:["Drag divider"],context:"Weather height or event-bank width")
    ]
    static var groups: [String] { all.reduce(into:[]) { if !$0.contains($1.group) { $0.append($1.group) } } }
}

struct KeyboardShortcutsView: View {
    var close: () -> Void
    @State private var query = ""
    @FocusState private var searching: Bool
    private var matches: [SunshineShortcut] { SunshineShortcut.all.filter { $0.matches(query) } }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text("Keyboard Shortcuts").font(.system(size:21,weight:.semibold))
                    Text("Keep this window open while you use Sunshine.").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action:close) { Image(systemName:"xmark").font(.system(size:11,weight:.medium)) }.buttonStyle(.plain).accessibilityLabel("Close keyboard shortcuts")
            }.padding(22)
            HStack(spacing:8) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search actions or keys…",text:$query).textFieldStyle(.plain).focused($searching)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).accessibilityLabel("Clear search") }
            }.padding(10).background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:9)).padding(.horizontal,22).padding(.bottom,16)
            Divider()
            ScrollView {
                LazyVStack(alignment:.leading,spacing:20) {
                    if matches.isEmpty {
                        Text("No matching shortcuts").foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.vertical,30)
                    }
                    ForEach(SunshineShortcut.groups,id:\.self) { group in
                        let rows = matches.filter { $0.group == group }
                        if !rows.isEmpty {
                            VStack(alignment:.leading,spacing:8) {
                                Text(group.uppercased()).font(.system(size:10,weight:.semibold)).tracking(0.8).foregroundStyle(.secondary)
                                ForEach(rows) { row in
                                    HStack(alignment:.top,spacing:16) {
                                        VStack(alignment:.leading,spacing:3) {
                                            Text(row.title).font(.system(size:13,weight:.medium))
                                            Text(row.context).font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                        }.frame(maxWidth:.infinity,alignment:.leading)
                                        HStack(spacing:3) {
                                            ForEach(Array(row.keys.enumerated()),id:\.offset) { _,key in
                                                Text(key).font(.system(size:12,weight:.medium,design:.rounded)).padding(.horizontal,7).padding(.vertical,4)
                                                    .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:5))
                                                    .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(Color.primary.opacity(0.09),lineWidth:0.5))
                                            }
                                        }.fixedSize()
                                    }.padding(.vertical,5)
                                }
                            }
                        }
                    }
                }.padding(22)
            }
            Divider()
            HStack { Text("⌘ Command    ⇧ Shift    ⌃ Control"); Spacer(); Text("Esc to close") }
                .font(.system(size:10)).foregroundStyle(.secondary).padding(.horizontal,22).padding(.vertical,12)
        }.frame(minWidth:560,minHeight:500).background(Color(nsColor:.windowBackgroundColor))
            .onAppear { searching = true }.onExitCommand(perform:close)
    }
}

@MainActor final class KeyboardShortcutsPresenter {
    static let shared = KeyboardShortcutsPresenter()
    private var panel: NSPanel?
    func show() {
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:620,height:700),styleMask:[.titled,.closable,.resizable,.utilityWindow],backing:.buffered,defer:false)
        panel.title = "Keyboard Shortcuts"; panel.titlebarAppearsTransparent = true
        panel.level = .floating; panel.hidesOnDeactivate = true; panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width:560,height:500)
        panel.contentView = NSHostingView(rootView:KeyboardShortcutsView(close:{ [weak self] in self?.panel?.close() }))
        self.panel = panel; panel.center(); panel.makeKeyAndOrderFront(nil)
    }
}
