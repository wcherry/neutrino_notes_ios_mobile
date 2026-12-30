import SwiftUI

// MARK: - ListItemView

/// Everything about one item. Changes go to the list as they are made, like everything else in it.
struct ListItemView: View {

    @ObservedObject var session: ListSession
    let id: String
    let people: [ListPerson]

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var notes = ""
    @State private var otherName = ""
    @State private var isNamingOther = false
    /// What this screen last took from the list, to tell someone else's change from the one being typed.
    @State private var taken: ListEntry?

    private var item: ListEntry? { session.list?.items.first { $0.id == id } }
    private var canEdit: Bool { session.state.canEdit }

    var body: some View {
        NavigationStack {
            Form {
                if let item {
                    Section {
                        TextField("Name", text: $name, axis: .vertical)
                        TextField("Notes", text: $notes, axis: .vertical).lineLimit(3...)
                    }
                    if session.list?.settings.type != .bulleted { completion(item) }
                    due(item)
                    owner(item)
                    if let list = session.list, list.settings.type == .board { column(item, in: list) }
                    if canEdit {
                        Section {
                            Button("Delete Item", role: .destructive) {
                                session.edit(.remove(item: id))
                                dismiss()
                            }
                        }
                    }
                } else {
                    Text("This item was deleted.").foregroundStyle(.secondary)
                }
            }
            .disabled(!canEdit)
            .navigationTitle("Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Who Is It For?", isPresented: $isNamingOther) {
                TextField("Name", text: $otherName)
                Button("Cancel", role: .cancel) {}
                Button("OK") {
                    let name = otherName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { set("owner", .person(.init(userId: nil, name: name))) }
                }
            }
        }
        .onAppear(perform: take)
        .onChange(of: item) { _ in take() }
        // A pause in typing is when it goes out, so that others don't get every letter.
        .task(id: name) { await afterPause(commit) }
        .task(id: notes) { await afterPause(commit) }
        .onDisappear(perform: commit)
    }

    private func completion(_ item: ListEntry) -> some View {
        Section {
            Toggle("Done", isOn: Binding(get: { item.isDone }, set: { session.edit(.complete(item: id, done: $0)) }))
            if let at = item.completedAt.flatMap(ListDue.date) {
                LabeledContent("Finished", value: at.formatted(date: .abbreviated, time: .shortened))
            }
            if let by = item.completedBy { LabeledContent("By", value: ListColor.name(of: by, in: people)) }
        }
    }

    private func due(_ item: ListEntry) -> some View {
        let date = item.due.flatMap(ListDue.date)
        let hasTime = (item.due?.count ?? 0) > 10
        return Section {
            Toggle("Due Date", isOn: Binding(get: { date != nil }, set: { set("due", $0 ? .text(ListDue.text(for: Date(), withTime: false)) : nil) }))
            if let date {
                DatePicker("Date", selection: Binding(get: { date }, set: { set("due", .text(ListDue.text(for: $0, withTime: hasTime))) }),
                           displayedComponents: hasTime ? [.date, .hourAndMinute] : [.date])
                Toggle("Time", isOn: Binding(get: { hasTime }, set: { withTime in
                    let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
                    set("due", .text(ListDue.text(for: withTime ? nine : date, withTime: withTime)))
                }))
            }
        }
    }

    private func owner(_ item: ListEntry) -> some View {
        Section {
            Menu {
                Button("Nobody") { set("owner", nil) }
                ForEach(people, id: \.self) { person in
                    Button(person.name ?? "") { set("owner", .person(person)) }
                }
                Button("Someone Else\u{2026}") {
                    otherName = ""
                    isNamingOther = true
                }
            } label: {
                LabeledContent("For", value: item.owner.map { ListColor.name(of: $0, in: people) } ?? "Nobody")
            }
        }
    }

    private func column(_ item: ListEntry, in list: NeutrinoList) -> some View {
        Section {
            Picker("Column", selection: Binding(get: { list.column(of: item) ?? "" }, set: { session.edit(.place(item: id, column: $0, before: nil)) })) {
                ForEach(list.settings.columns) { Text($0.name).tag($0.id) }
            }
        }
    }

    // MARK: - Typing

    /// Takes in what the list says now, except over what is being typed.
    private func take() {
        guard let item else { return }
        if name == (taken?.name ?? "") { name = item.name }
        if notes == (taken?.description ?? "") { notes = item.description ?? "" }
        taken = item
    }

    private func commit() {
        guard canEdit, let item else { return }
        var fields: [String: ListFieldValue?] = [:]
        if name != item.name, name != taken?.name { fields["name"] = .text(name) }
        if notes != item.description ?? "", notes != taken?.description ?? "" { fields["description"] = .text(notes) }
        if !fields.isEmpty { session.edit(.update(item: id, fields: fields)) }
    }

    private func afterPause(_ run: () -> Void) async {
        try? await Task.sleep(nanoseconds: 600_000_000)
        if !Task.isCancelled { run() }
    }

    private func set(_ field: String, _ value: ListFieldValue?) { session.edit(.update(item: id, fields: [field: value])) }
}

// MARK: - ListSettingsView

struct ListSettingsView: View {

    @ObservedObject var session: ListSession
    @Environment(\.dismiss) private var dismiss
    @State private var icon = ""

    var body: some View {
        NavigationStack {
            Form {
                if let settings = session.list?.settings {
                    Picker("Type", selection: choice("type", settings.type.rawValue)) {
                        ForEach(NeutrinoList.Kind.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    if settings.type != .bulleted, settings.type != .board {
                        Picker("Finished Items", selection: choice("completed", settings.completed.rawValue)) {
                            ForEach(NeutrinoList.Placement.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                    }
                    Picker("Spacing", selection: choice("density", settings.density)) {
                        Text("Comfortable").tag("comfortable")
                        Text("Compact").tag("compact")
                    }
                    Picker("Color", selection: choice("color", settings.color)) {
                        ForEach(ListColor.names, id: \.self) { name in
                            Label { Text(name.capitalized) } icon: { Image(systemName: "circle.fill").foregroundStyle(ListColor.color(name)) }.tag(name)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    LabeledContent("Emoji") {
                        TextField("None", text: $icon)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: icon) { text in
                                // One, the last typed.
                                let one = text.last.map(String.init) ?? ""
                                if one != text { icon = one }
                                if one != settings.icon ?? "" { session.edit(.settings(["icon": one.isEmpty ? nil : one])) }
                            }
                    }
                }
            }
            .navigationTitle("List Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { icon = session.list?.settings.icon ?? "" }
        }
    }

    private func choice(_ key: String, _ now: String) -> Binding<String> {
        Binding(get: { now }, set: { if $0 != now { session.edit(.settings([key: $0])) } })
    }
}
