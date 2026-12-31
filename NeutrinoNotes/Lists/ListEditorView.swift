import SwiftUI
import NeutrinoUI

// MARK: - ListEditorView

/// Opens a list, and closes it when the screen goes.
struct ListEditorView: View {

    let entry: ListStore.Entry
    @EnvironmentObject private var lists: ListsService
    @State private var session: ListSession?

    var body: some View {
        Group {
            if let session { ListScreen(id: entry.id, isShared: entry.isShared, session: session) }
            else { ProgressView() }
        }
        .navigationTitle(lists.store.entry(entry.id)?.name ?? entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard session == nil, let opened = await lists.open(entry.id) else { return }
            // Left before it opened: nothing else would close it.
            if Task.isCancelled { opened.close() } else { session = opened }
        }
        .onDisappear {
            session?.close()
            session = nil
        }
    }
}

// MARK: - ListScreen

private struct ListScreen: View {

    let id: String
    let isShared: Bool
    @ObservedObject var session: ListSession

    @EnvironmentObject private var lists: ListsService
    @EnvironmentObject private var sharing: SharingService
    @State private var newItem = ""
    @State private var details: ListEntry?
    @State private var showsSettings = false
    @State private var showsSharing = false
    @FocusState private var isAdding: Bool

    private var canEdit: Bool { session.state.canEdit }

    var body: some View {
        content
            .tint(ListColor.color(session.list?.settings.color))
            .safeAreaInset(edge: .bottom) { if canEdit, session.list?.settings.type != .board { addBar } }
            .toolbar { toolbar }
            .sheet(item: $details, onDismiss: { session.tell(.focus(nil)) }) { item in
                ListItemView(session: session, id: item.id, people: people)
            }
            .sheet(isPresented: $showsSettings) { ListSettingsView(session: session) }
            .sheet(isPresented: $showsSharing) { ShareSheet(item: noteItem) }
            .alert("List", isPresented: isShown($session.notice)) { Button("OK") {} } message: { Text(session.notice ?? "") }
            .task { if !isShared { await sharing.loadPermissions(for: noteItem) } }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        if let failure = session.failure {
            message("exclamationmark.triangle", failure)
        } else {
            switch session.state.content {
            case .none:
                if session.state.live == .connecting { ProgressView() }
            case .gone: message("trash", "This list was deleted, or is no longer shared with you.")
            case .locked: message("lock", "This list\u{2019}s key isn\u{2019}t on this phone. Add your encryption key in Settings.")
            case .unreadable: message("questionmark.folder", "This file isn\u{2019}t a list this version can open.")
            case .ready:
                if let list = session.list {
                    if list.settings.type == .board { board(list) } else { rows(list) }
                }
            }
        }
    }

    private func message(_ icon: String, _ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle).accessibilityHidden(true)
            Text(text).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .padding()
    }

    private func rows(_ list: NeutrinoList) -> some View {
        List {
            Section {
                ForEach(Array(session.visible.enumerated()), id: \.element.id) { index, item in
                    row(item, number: index + 1, in: list)
                        .swipeActions {
                            if canEdit { Button("Delete", role: .destructive) { session.edit(.remove(item: item.id)) } }
                        }
                }
                .onMove(perform: canEdit ? move : nil)
            } header: {
                status
            } footer: {
                let hidden = list.items.count - session.visible.count
                if hidden > 0 { Text("\(hidden) finished \(hidden == 1 ? "item is" : "items are") hidden") }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, list.settings.density == "compact" ? 32 : 44)
        .scrollDismissesKeyboard(.interactively)
    }

    private func row(_ item: ListEntry, number: Int, in list: NeutrinoList) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if list.settings.type == .bulleted {
                Text("\u{2022}").accessibilityHidden(true)
            } else {
                if list.settings.type == .numbered {
                    Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
                }
                Button {
                    session.edit(.complete(item: item.id, done: !item.isDone))
                } label: {
                    Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle").font(.title3)
                }
                .buttonStyle(.borderless)
                .disabled(!canEdit)
                .accessibilityLabel(item.isDone ? "Mark \(item.name) as not done" : "Mark \(item.name) as done")
            }
            Button { show(item) } label: { ListItemLabel(item: item, showsDone: list.settings.type != .bulleted, people: people, peer: peer(on: item)) }
                .buttonStyle(.plain)
                .accessibilityHint("Shows its details")
        }
    }

    private func board(_ list: NeutrinoList) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(list.settings.columns) { column in
                    let cards = session.list?.items.filter { list.column(of: $0) == column.id } ?? []
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(column.name)  \(cards.count)").font(.headline).accessibilityAddTraits(.isHeader)
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(cards) { item in card(item, in: list) }
                                if canEdit { ListAddField { session.edit(.add(name: $0, column: column.id)) } }
                            }
                        }
                    }
                    .frame(width: 270)
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding()
        }
        .safeAreaInset(edge: .top) { status.padding(.horizontal) }
    }

    private func card(_ item: ListEntry, in list: NeutrinoList) -> some View {
        Button { show(item) } label: {
            ListItemLabel(item: item, showsDone: true, people: people, peer: peer(on: item))
                .padding(10)
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if canEdit {
                ForEach(list.settings.columns.filter { $0.id != list.column(of: item) }) { column in
                    Button("Move to \(column.name)") { session.edit(.place(item: item.id, column: column.id, before: nil)) }
                }
                Button("Delete", role: .destructive) { session.edit(.remove(item: item.id)) }
            }
        }
    }

    private var status: some View {
        HStack {
            if let icon = session.list?.settings.icon { Text(icon).accessibilityHidden(true) }
            Text(statusText)
            Spacer()
            if !session.state.peers.isEmpty {
                Label(Set(session.state.peers.map(\.name)).sorted().joined(separator: ", "), systemImage: "person.fill")
                    .lineLimitUnlessLarge(1)
                    .accessibilityLabel("Also here: \(Set(session.state.peers.map(\.name)).sorted().joined(separator: ", "))")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .textCase(nil)
    }

    private var statusText: String {
        if !session.state.canEdit, session.state.live == .live { return "View only" }
        switch (session.state.saved, session.state.live) {
        case (.saved, .live): return "Saved"
        case (_, .live): return "Saving\u{2026}"
        case (.saved, _): return "Offline copy"
        default: return "Saved on this phone. It\u{2019}s sent when you\u{2019}re back online."
        }
    }

    private var addBar: some View {
        HStack {
            Image(systemName: "plus").foregroundStyle(.tint).accessibilityHidden(true)
            TextField("Add an item", text: $newItem)
                .focused($isAdding)
                .submitLabel(.next)
                .onSubmit(add)
            if !newItem.isEmpty { Button("Add", action: add) }
        }
        .padding()
        .background(.bar)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if canEdit {
                Button { session.edit(.undo) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(!session.state.canUndo)
                Menu {
                    Button { session.edit(.redo) } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                        .disabled(!session.state.canRedo)
                    Button { showsSettings = true } label: { Label("List Settings", systemImage: "slider.horizontal.3") }
                    if !isShared { Button { showsSharing = true } label: { Label("Share", systemImage: "person.badge.plus") } }
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
    }

    // MARK: - Actions

    private func add() {
        let name = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        newItem = ""
        guard !name.isEmpty else { return }
        session.edit(.add(name: name))
        isAdding = true
    }

    private func move(from: IndexSet, to: Int) {
        guard let source = from.first else { return }
        let before = session.visible.dropFirst(to).first { $0.id != session.visible[source].id }
        session.edit(.move(item: session.visible[source].id, before: before?.id))
    }

    private func show(_ item: ListEntry) {
        details = item
        session.tell(.focus(item.id))
    }

    private func peer(on item: ListEntry) -> String? { session.state.peers.first { $0.focus == item.id }?.name }

    private var noteItem: NoteItem {
        let entry = lists.store.entry(id)
        return NoteItem(id: id, name: entry?.name ?? "", type: .file, parentID: entry?.folderID, size: nil,
                        modifiedAt: entry?.modifiedAt ?? Date(), isTrashed: false, mimeType: ListFormat.mimeType, isShared: isShared)
    }

    /// Who an item can be for: this account, and everyone the list is shared with.
    private var people: [ListPerson] {
        var people: [ListPerson] = []
        if let me = lists.authService?.profile { people.append(.init(userId: me.id, name: me.name.isEmpty ? me.email : me.name)) }
        for p in sharing.permissions(for: noteItem) where !people.contains(where: { $0.userId == p.userID }) {
            people.append(.init(userId: p.userID, name: p.userName.isEmpty ? p.userEmail : p.userName))
        }
        return people
    }
}

// MARK: - Pieces

struct ListItemLabel: View {
    let item: ListEntry
    let showsDone: Bool
    let people: [ListPerson]
    /// Who has it open.
    let peer: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name.isEmpty ? "Untitled" : item.name)
                .strikethrough(showsDone && item.isDone)
                .foregroundStyle(showsDone && item.isDone || item.name.isEmpty ? .secondary : .primary)
            if let text = item.description {
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimitUnlessLarge(1)
            }
            if item.due != nil || item.owner != nil || peer != nil {
                // In a column when the text is too large for a row.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { facts }
                    VStack(alignment: .leading, spacing: 2) { facts }
                }
                .labelStyle(ListFactStyle())
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var facts: some View {
        if let due = item.due {
            Label(ListDue.label(due), systemImage: "calendar")
                .foregroundStyle(ListDue.isOverdue(item) ? Color.red : .secondary)
                .accessibilityLabel(ListDue.isOverdue(item) ? "Overdue, \(ListDue.label(due))" : "Due \(ListDue.label(due))")
        }
        if let owner = item.owner { Label(ListColor.name(of: owner, in: people), systemImage: "person") }
        if let peer { Label("\(peer) is here", systemImage: "pencil") }
    }
}

/// The icon right next to the words; a list's own style lines icons up instead.
private struct ListFactStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

/// A field that adds what is typed and stays, for the next one.
private struct ListAddField: View {
    let add: (String) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Add an item", text: $text)
            .focused($isFocused)
            .padding(8)
            .onSubmit {
                let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                text = ""
                guard !name.isEmpty else { return }
                add(name)
                isFocused = true
            }
    }
}

extension ListColor {
    static func color(_ name: String?) -> Color {
        switch name {
        case "gray": return .gray
        case "red": return .red
        case "orange": return .orange
        case "amber": return .yellow
        case "green": return .green
        case "teal": return .teal
        case "indigo": return .indigo
        case "purple": return .purple
        case "pink": return .pink
        default: return .blue
        }
    }

    /// An account's name as it is now, if it is one of `people`.
    static func name(of person: ListPerson, in people: [ListPerson]) -> String {
        people.first { $0.userId != nil && $0.userId == person.userId }?.name ?? person.name ?? "Someone"
    }
}
