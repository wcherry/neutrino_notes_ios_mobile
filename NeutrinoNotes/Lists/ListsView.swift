import SwiftUI

// MARK: - ListsView

/// The Lists section: every list, the last changed first.
struct ListsView: View {

    @EnvironmentObject private var lists: ListsService
    /// Shows a list that was just made.
    let open: (ListStore.Entry) -> Void

    @State private var isCreating = false
    @State private var newName = ""
    @State private var renaming: ListStore.Entry?
    @State private var trashing: ListStore.Entry?

    var body: some View {
        List {
            ForEach(sorted) { entry in
                NavigationLink(value: entry) { row(entry) }
                    .swipeActions {
                        if !entry.isShared {
                            Button("Delete", role: .destructive) { trashing = entry }
                            Button("Rename") { startRenaming(entry) }
                        }
                    }
                    .contextMenu {
                        if !entry.isShared {
                            Button { startRenaming(entry) } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) { trashing = entry } label: { Label("Move to Trash", systemImage: "trash") }
                        }
                    }
            }
        }
        .overlay { if sorted.isEmpty { empty } }
        .navigationTitle("Lists")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    newName = ""
                    isCreating = true
                } label: { Label("New List", systemImage: "plus") }
            }
        }
        .refreshable { await lists.refresh() }
        .task { await lists.refresh() }
        .alert("New List", isPresented: $isCreating) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { create() }
        }
        .alert("Rename List", isPresented: isShown($renaming)) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = trimmed(newName)
                if let renaming, !name.isEmpty { Task { await lists.rename(renaming.id, to: name) } }
            }
        }
        .confirmationDialog("Move \u{201C}\(trashing?.name ?? "")\u{201D} to the Trash?", isPresented: isShown($trashing), titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                if let trashing { Task { await lists.trash(trashing.id) } }
            }
        } message: {
            Text("You can restore it in Neutrino Drive.")
        }
        .alert("Lists", isPresented: isShown($lists.error)) {
            Button("OK") {}
        } message: {
            Text(lists.error ?? "")
        }
    }

    private var sorted: [ListStore.Entry] { lists.store.entries.sorted { $0.modifiedAt > $1.modifiedAt } }

    private func row(_ entry: ListStore.Entry) -> some View {
        HStack {
            Image(systemName: entry.isShared ? "person.2" : "checklist")
                .foregroundStyle(.tint)
                .frame(minWidth: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text(entry.isWaiting ? "Waiting to be sent" : entry.modifiedAt.formatted(.relative(presentation: .named)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(entry.isShared ? "Shared with you" : "")
    }

    @ViewBuilder private var empty: some View {
        if lists.isLoading {
            ProgressView()
        } else {
            VStack(spacing: 8) {
                Image(systemName: "checklist").font(.largeTitle).accessibilityHidden(true)
                Text("No Lists").font(.headline)
                Text("Make one for shopping, packing or anything else, and share it.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
    }

    private func create() {
        let name = trimmed(newName)
        Task {
            if let entry = await lists.create(name: name.isEmpty ? "Untitled list" : name) { open(entry) }
        }
    }

    private func startRenaming(_ entry: ListStore.Entry) {
        newName = entry.name
        renaming = entry
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Whether an alert about `value` is up; closing it clears the value.
func isShown<T>(_ value: Binding<T?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}
