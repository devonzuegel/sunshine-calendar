import SwiftUI

struct CalendarsSheet: View {
    @ObservedObject var store: CalendarStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("collapsedCalendarAccountGroups.ios") private var collapsedRaw = ""
    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: "\n").map(String.init)) }
    private func toggleCollapsed(_ account: String) {
        var value = collapsed
        if value.contains(account) { value.remove(account) } else { value.insert(account) }
        collapsedRaw = value.sorted().joined(separator: "\n")
    }

    var body: some View {
        NavigationStack {
            List {
                if !store.live {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Sample calendars", systemImage: "sun.max.fill").font(.headline).foregroundStyle(Color.sunshine)
                            Text(store.authorizationDenied ? "Calendar access is off for Sunshine. Turn it on in Settings to see your events." : "Connect to show the calendars on this iPhone — iCloud, Google, Exchange and subscriptions — with full editing.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            if store.authorizationDenied {
                                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                                    .buttonStyle(.borderedProminent)
                            } else {
                                Button(store.connecting ? "Connecting…" : "Connect My Calendars") { store.connect() }
                                    .buttonStyle(.borderedProminent).disabled(store.connecting)
                            }
                        }.padding(.vertical, 6)
                    }
                }
                Section {
                    Toggle(isOn: Binding(get: { !store.calendarsHidden }, set: { _ in store.toggleAllHidden() })) {
                        Label("Show calendars", systemImage: store.calendarsHidden ? "eye.slash" : "eye")
                    }
                } footer: {
                    Text(store.calendarsHidden ? "All calendars are temporarily hidden. Your selections below are kept." : "Turn off to hide everything temporarily without losing your selections.")
                }
                ForEach(store.accounts, id: \.self) { account in
                    let ids = store.calendarIDs(in: account)
                    let checked = ids.intersection(store.visible).count
                    Section {
                        if !collapsed.contains(account) {
                            ForEach(store.sources.filter { $0.account == account && !$0.isArchived }) { source in
                                Button { store.toggle(source.id) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: store.visible.contains(source.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20)).foregroundStyle(source.swiftUIColor)
                                        Text(source.title).foregroundStyle(.primary).lineLimit(1)
                                        Spacer()
                                        if !source.writable {
                                            Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary)
                                                .accessibilityLabel("Read-only")
                                        }
                                    }
                                }
                                .buttonStyle(.row)
                                .opacity(store.calendarsHidden ? 0.45 : 1)
                            }
                        }
                    } header: {
                        HStack {
                            Button { withAnimation { toggleCollapsed(account) } } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: collapsed.contains(account) ? "chevron.right" : "chevron.down").font(.system(size: 10, weight: .bold))
                                    Text(account.isEmpty ? "Other" : account)
                                }
                            }.buttonStyle(.plain)
                            Spacer()
                            Text("\(checked)/\(ids.count)").monospacedDigit().foregroundStyle(.tertiary)
                            Button { store.toggleGroup(account) } label: {
                                Image(systemName: checked == 0 ? "circle" : (checked == ids.count ? "checkmark.circle.fill" : "minus.circle.fill"))
                            }.buttonStyle(.plain).padding(.leading, 6)
                                .accessibilityLabel(checked == ids.count ? "Hide all in \(account)" : "Show all in \(account)")
                        }
                    }
                }
                if store.live {
                    Section {
                        Button("Reset to My Default Calendars") { store.resetVisibilityToDefault() }
                        Button("Save Current Selection as Default") { store.saveCurrentVisibilityAsDefault() }
                        Button("Refresh Calendars") { store.reload(rebuild: true) }
                    } footer: {
                        if let refresh = store.lastRefresh {
                            Text("Last refreshed \(refresh.formatted(date: .omitted, time: .shortened)). Calendars whose names start with “- ” are treated as archived and hidden.")
                        }
                    }
                }
            }
            .navigationTitle("Calendars")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
    }
}
