import Foundation

// MARK: - WikiLinkIndex

/// Resolves a `[[title]]` to a note, on the device.
///
/// Resolution happens twice for every link, in two different places, and only one of them is the
/// server's job. The server resolves titles when it stores the graph; the app has to resolve them
/// again to decide whether to draw a link as live or broken, and to know what to open when it is
/// tapped. There is no endpoint for the second question — the drive-wide FTS search this app's
/// Epic 11 plan describes no longer exists server-side, and the snapshot index that replaced it is
/// ciphertext the server cannot query. So the index is built from listings the app already loads
/// (`GET /api/v1/drive?type=note` is a whole-drive note listing, not just the root).
///
/// Titles are matched the way [WikiLink.indexKey] spells them: trimmed, `.md`-less, case-folded.
/// Issue #22: a note's front-matter aliases resolve too, as they do on the web and server-side.
/// A title always wins over an alias: when one note is called what another is also known as, the
/// link means the note with that name.
struct WikiLinkIndex: Equatable {

    // MARK: - Suggestion

    /// One row of the `[[` menu: a note, under its own title or one of its aliases.
    struct Suggestion: Identifiable, Equatable {
        let note: NoteItem
        /// What the link is completed with: the note's title, or the alias.
        let title: String
        let isAlias: Bool

        /// The note's id for its title, so a note listed once keeps its usual identity; an alias
        /// row gets its own, since the same note can be offered under several names.
        var id: String { isAlias ? "\(note.id)#\(title.lowercased())" : note.id }
    }

    // MARK: - Storage

    private let byKey: [String: NoteItem]
    /// Sorted for the autocomplete menu, so suggestion order doesn't depend on dictionary order.
    private let sortedTargets: [Suggestion]

    // MARK: - Init

    /// - Parameter aliases: the front-matter aliases of notes, by file id.
    init(items: [NoteItem] = [], aliases: [String: [String]] = [:]) {
        var byKey: [String: NoteItem] = [:]
        let notes = items.filter { $0.type == .file && !$0.isTrashed }

        for note in notes {
            for key in Set([WikiLink.indexKey(for: note.name), note.name.lowercased()]) where !key.isEmpty {
                // Two notes can legitimately share a title. The server keeps whichever its own
                // listing happened to yield last; here the most recently edited one wins, which at
                // least makes the choice predictable to the person who typed the link.
                if let existing = byKey[key], existing.modifiedAt >= note.modifiedAt { continue }
                byKey[key] = note
            }
        }

        // Aliases after every title, so no alias can take a title's place.
        let titleKeys = Set(byKey.keys)
        var targets = notes.map { Suggestion(note: $0, title: WikiLink.displayTitle(for: $0.name), isAlias: false) }
        for note in notes {
            for alias in aliases[note.id] ?? [] {
                let key = WikiLink.indexKey(for: alias)
                guard !key.isEmpty, !titleKeys.contains(key) else { continue }
                targets.append(Suggestion(note: note, title: alias, isAlias: true))
                if let existing = byKey[key], existing.modifiedAt >= note.modifiedAt { continue }
                byKey[key] = note
            }
        }

        self.byKey = byKey
        self.sortedTargets = targets.sorted { $0.note.modifiedAt > $1.note.modifiedAt }
    }

    // MARK: - Lookup

    var isEmpty: Bool { byKey.isEmpty }

    /// The note a `[[title]]` points at, or nil when nothing this device knows about matches.
    ///
    /// Nil is not the same as "no such note": a note in a folder this session never listed is
    /// invisible here even though the server would resolve it. That is why an unresolved link is
    /// still tappable in the editor rather than being rendered as an error.
    func item(for title: String) -> NoteItem? {
        byKey[WikiLink.indexKey(for: title)]
    }

    func contains(_ title: String) -> Bool {
        item(for: title) != nil
    }

    // MARK: - Suggestions

    /// Notes to offer for a half-typed `[[que`, by title or alias. Prefix matches first, then
    /// anything containing the query, each group newest first. An empty query offers the most
    /// recently edited notes, which is the useful answer immediately after typing `[[`.
    func suggestions(for query: String, limit: Int = 8) -> [Suggestion] {
        let needle = WikiLink.indexKey(for: query)
        guard !needle.isEmpty else { return Array(sortedTargets.filter { !$0.isAlias }.prefix(limit)) }

        var prefixed: [Suggestion] = []
        var contained: [Suggestion] = []
        for target in sortedTargets {
            let key = WikiLink.indexKey(for: target.title)
            if key.hasPrefix(needle) {
                prefixed.append(target)
            } else if key.contains(needle) {
                contained.append(target)
            }
        }
        return Array((prefixed + contained).prefix(limit))
    }
}
