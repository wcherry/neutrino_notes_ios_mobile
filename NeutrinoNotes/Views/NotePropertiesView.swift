import SwiftUI
import NeutrinoUI

// MARK: - NotePropertiesView

/// A note's front matter as editable fields (issue #22): Obsidian's Properties, and the web app's
/// Properties panel, in place of a block of raw YAML at the top of the editor.
///
/// Every edit goes through `NoteFrontMatter`, which rewrites only the property edited: the rest of
/// the block stays byte for byte, so a note shared with the web app or Obsidian is not reformatted
/// by being touched here. What has no field (a nested mapping, YAML that can't be read) is still
/// there, and **Edit as YAML** edits the block as text.
struct NotePropertiesView: View {

    let frontMatter: FrontMatter
    let isReadOnly: Bool
    /// The front matter after an edit; nil removes the block.
    let onChange: (FrontMatter?) -> Void
    let onAddProperty: () -> Void
    let onEditYAML: () -> Void

    @State private var isExpanded = true

    /// Rows are one line each, so the panel's height is known before it is laid out — and capped,
    /// so a note with thirty properties still leaves room to write.
    private static let rowHeight: CGFloat = 44
    private static let maximumVisibleRows: CGFloat = 5.5

    private var isReadable: Bool { NoteFrontMatter.isReadable(frontMatter.yaml) }
    private var properties: [NoteProperty] { NoteFrontMatter.readProperties(frontMatter.yaml) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                if !isReadable {
                    unreadableWarning
                }
                let rows = properties
                if !rows.isEmpty {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(rows) { property in
                                PropertyRow(
                                    property: property,
                                    isReadOnly: isReadOnly,
                                    onSet: { set(property.key, $0) },
                                    onDelete: { delete(property.key) },
                                    onEditYAML: onEditYAML
                                )
                                .frame(height: Self.rowHeight)
                                if property != rows.last { Divider() }
                            }
                        }
                    }
                    .frame(height: min(CGFloat(rows.count), Self.maximumVisibleRows) * Self.rowHeight)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.bar)
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .font(.caption.weight(.semibold))
                    Text("Properties")
                        .font(.subheadline.weight(.semibold))
                    if !isExpanded, isReadable, !properties.isEmpty {
                        Text("\(properties.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Collapses the note\u{2019}s properties" : "Shows the note\u{2019}s properties")

            Spacer()

            if !isReadOnly {
                Menu {
                    Button {
                        onAddProperty()
                    } label: {
                        Label("Add Property", systemImage: "plus")
                    }
                    .disabled(!isReadable)
                    Button {
                        onEditYAML()
                    } label: {
                        Label("Edit as YAML", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Divider()
                    Button(role: .destructive) {
                        onChange(nil)
                    } label: {
                        Label("Remove All Properties", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .accessibilityLabel("Property Actions")
                }
            }
        }
        .frame(minHeight: 32)
    }

    private var unreadableWarning: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("This note\u{2019}s front matter can\u{2019}t be read as properties. It is kept exactly as written.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !isReadOnly {
                Button("Edit as YAML", action: onEditYAML)
                    .font(.caption.weight(.semibold))
            }
        }
        .padding(.bottom, 6)
    }

    // MARK: - Edits

    private func set(_ key: String, _ input: PropertyInput) {
        guard let yaml = NoteFrontMatter.setProperty(frontMatter.yaml, key: key, input) else { return }
        onChange(FrontMatter(yaml: yaml, close: frontMatter.close))
    }

    /// Removing the last property removes the block — unless it still holds comments or anything
    /// else the panel doesn't show, which stays as written.
    private func delete(_ key: String) {
        guard let yaml = NoteFrontMatter.deleteProperty(frontMatter.yaml, key: key) else { return }
        if yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onChange(nil)
        } else {
            onChange(FrontMatter(yaml: yaml, close: frontMatter.close))
        }
    }
}

// MARK: - PropertyRow

private struct PropertyRow: View {

    let property: NoteProperty
    let isReadOnly: Bool
    let onSet: (PropertyInput) -> Void
    let onDelete: () -> Void
    let onEditYAML: () -> Void

    @State private var listDraft = ""
    @State private var numberDraft = ""

    /// A known key is edited as what it means: tags given as one string still edit as a list.
    private var editedKind: NoteProperty.Kind {
        NoteFrontMatter.knownKind(of: property.key) == .list ? .list : property.kind
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(property.key)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimitUnlessLarge(1)
                .frame(width: 96, alignment: .leading)
            field
                .frame(maxWidth: .infinity, alignment: .leading)
            if !isReadOnly {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(property.key)")
            }
        }
    }

    // MARK: - Fields

    @ViewBuilder
    private var field: some View {
        switch editedKind {
        case .list:
            listField
        case .number:
            TextField("0", text: Binding(
                get: { numberDraft.isEmpty ? numberText : numberDraft },
                set: { newValue in
                    numberDraft = newValue
                    if let number = Double(newValue.replacingOccurrences(of: ",", with: ".")) {
                        onSet(.number(number))
                    }
                }
            ))
            .keyboardType(.decimalPad)
            .disabled(isReadOnly)
            .onSubmit { numberDraft = "" }
        case .checkbox:
            Toggle(property.key, isOn: Binding(
                get: { if case .checkbox(let on) = property.value { return on } else { return false } },
                set: { onSet(.checkbox($0)) }
            ))
            .labelsHidden()
            .disabled(isReadOnly)
        case .date:
            DatePicker(property.key, selection: Binding(
                get: { NoteFrontMatter.date(fromDateString: stringValue) ?? Date() },
                set: { onSet(.date(NoteFrontMatter.dateString($0))) }
            ), displayedComponents: .date)
            .labelsHidden()
            // A YAML date is a calendar day, read and written in UTC; the picker has to agree, or
            // the day shown is off by one for half the world.
            .environment(\.timeZone, TimeZone(identifier: "UTC")!)
            .disabled(isReadOnly)
        case .datetime:
            DatePicker(property.key, selection: Binding(
                get: { NoteFrontMatter.date(fromISOString: stringValue) ?? Date() },
                set: { onSet(.datetime($0)) }
            ), displayedComponents: [.date, .hourAndMinute])
            .labelsHidden()
            .disabled(isReadOnly)
        case .other:
            HStack(spacing: 4) {
                Text("Nested value")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if !isReadOnly {
                    Button("Edit as YAML", action: onEditYAML)
                        .font(.subheadline)
                }
            }
        case .text:
            TextField("Empty", text: Binding(
                get: { stringValue },
                set: { onSet(.text($0)) }
            ))
            .font(.subheadline)
            .disabled(isReadOnly)
        }
    }

    private var stringValue: String {
        switch property.value {
        case .text(let text), .date(let text): return text
        case .number(let number):              return NoteFrontMatter.numberText(number)
        case .checkbox(let on):                return on ? "true" : "false"
        case .list(let values):                return values.joined(separator: ", ")
        case .none:                            return ""
        }
    }

    private var numberText: String {
        if case .number(let number) = property.value { return NoteFrontMatter.numberText(number) }
        return ""
    }

    // MARK: - List

    private var listValues: [String] {
        switch property.value {
        case .list(let values):
            return values
        case .text(let text):
            let separators = CharacterSet(charactersIn: property.key == "tags" ? ", \t" : ",")
            return text.components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        default:
            return []
        }
    }

    /// A list as chips: Return or a comma adds one, a chip's × removes it.
    private var listField: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(listValues, id: \.self) { value in
                    HStack(spacing: 4) {
                        Text(value)
                            .font(.caption)
                            .lineLimitUnlessLarge(1)
                        if !isReadOnly {
                            Button {
                                onSet(.list(listValues.filter { $0 != value }))
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(value)")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
                if !isReadOnly {
                    TextField(listValues.isEmpty ? "Add\u{2026}" : "", text: $listDraft)
                        .font(.subheadline)
                        .frame(minWidth: 80)
                        .submitLabel(.done)
                        .onSubmit(commitListDraft)
                        .onChange(of: listDraft) { draft in
                            if draft.hasSuffix(",") { commitListDraft() }
                        }
                }
            }
        }
    }

    private func commitListDraft() {
        let value = listDraft.trimmingCharacters(in: CharacterSet(charactersIn: ", ").union(.whitespaces))
        listDraft = ""
        guard !value.isEmpty, !listValues.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
        else { return }
        onSet(.list(listValues + [value]))
    }
}

// MARK: - AddPropertySheet

/// Names a new property and picks what it holds. A known key (`title`, `tags`, …) is offered by name
/// and always gets the kind it means.
struct AddPropertySheet: View {

    /// The block the property goes into: empty for a note with no front matter yet.
    let yaml: String
    let onAdd: (String, PropertyInput) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: NoteProperty.Kind = .text

    private static let kinds: [(NoteProperty.Kind, String)] = [
        (.text, "Text"), (.list, "List"), (.number, "Number"), (.checkbox, "Checkbox"), (.date, "Date"),
    ]

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var effectiveKind: NoteProperty.Kind { NoteFrontMatter.knownKind(of: trimmedName) ?? kind }
    private var canAdd: Bool { NoteFrontMatter.canAddKey(yaml, key: trimmedName) }

    private var suggestedKeys: [String] {
        let present = Set(NoteFrontMatter.readProperties(yaml).map(\.key))
        return NoteFrontMatter.knownKeys.filter { !present.contains($0) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Property name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(add)
                    Picker("Type", selection: Binding(get: { effectiveKind }, set: { kind = $0 })) {
                        ForEach(Self.kinds.indices, id: \.self) { index in
                            Text(Self.kinds[index].1).tag(Self.kinds[index].0)
                        }
                    }
                    .disabled(NoteFrontMatter.knownKind(of: trimmedName) != nil)
                } footer: {
                    if !trimmedName.isEmpty && !canAdd {
                        Text("Use a name that isn\u{2019}t already a property, without \u{201C}:\u{201D} or \u{201C}#\u{201D}.")
                    }
                }
                if !suggestedKeys.isEmpty {
                    Section("Common Properties") {
                        ForEach(suggestedKeys, id: \.self) { key in
                            Button {
                                name = key
                                add()
                            } label: {
                                Label(key, systemImage: icon(for: key))
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add Property")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add)
                        .disabled(!canAdd)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() {
        guard canAdd else { return }
        onAdd(trimmedName, Self.emptyInput(for: effectiveKind))
        dismiss()
    }

    private func icon(for key: String) -> String {
        switch key {
        case "title":   return "textformat"
        case "tags":    return "tag"
        case "aliases": return "arrow.turn.down.right"
        default:        return "calendar"
        }
    }

    /// What a new property starts as. A date starts as today, in the device's own calendar day.
    static func emptyInput(for kind: NoteProperty.Kind) -> PropertyInput {
        switch kind {
        case .list:     return .list([])
        case .number:   return .number(0)
        case .checkbox: return .checkbox(false)
        case .date, .datetime:
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            return .date(formatter.string(from: Date()))
        case .text, .other:
            return .text("")
        }
    }
}

// MARK: - FrontMatterYAMLSheet

/// The front matter as text, for what the fields can't edit. Kept exactly as typed — YAML that
/// can't be read as properties is saved anyway, with a warning, as on the web.
struct FrontMatterYAMLSheet: View {

    let yaml: String
    /// The edited YAML, trailing whitespace trimmed; empty removes the block.
    let onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: String

    init(yaml: String, onDone: @escaping (String) -> Void) {
        self.yaml = yaml
        self.onDone = onDone
        _draft = State(initialValue: yaml)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $draft)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Front matter YAML")
                if !NoteFrontMatter.isReadable(draft) {
                    Label("This YAML can\u{2019}t be read as properties. It will be kept as written.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding()
            .navigationTitle("Front Matter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        var trimmed = draft
                        while let last = trimmed.unicodeScalars.last,
                              CharacterSet.whitespacesAndNewlines.contains(last) {
                            trimmed.unicodeScalars.removeLast()
                        }
                        onDone(trimmed)
                        dismiss()
                    }
                }
            }
        }
    }
}
