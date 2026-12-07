import Foundation

// MARK: - NoteSearch

/// Name search over notes and folders — the matching and ranking behind the browser's search
/// field. Pure functions over `NoteItem`s: no I/O, no service, so it is tested directly.
///
/// A note's front-matter aliases (issue #22) count as names too: the server already stores them in
/// the clear for link resolution, so matching on them reveals nothing new either.
///
/// Names only, on purpose. A note's name is already stored in the clear server-side and returned
/// by every listing, so matching on it reveals nothing new. A note's *body* is end-to-end
/// encrypted, and searching it needs every note downloaded and decrypted on this device first —
/// that is the rest of Epic 11 (`agent_docs/plans/feat-epic-11-search.md`), not this.
enum NoteSearch {

    // MARK: - Normalization

    /// Case-, diacritic- and width-insensitive form of `text`, so `resume` finds `Résumé`.
    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The normalized, whitespace-separated terms of a query. Empty for a blank query.
    static func terms(in query: String) -> [String] {
        normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The text a query is matched against: the item's name, without the `.md` this app puts on
    /// note names (the web app doesn't), so a search for `md` doesn't match every note.
    static func searchableName(of item: NoteItem) -> String {
        var name = item.name
        if item.type == .file, name.lowercased().hasSuffix(".md") {
            name = String(name.dropLast(3))
        }
        return normalize(name)
    }

    // MARK: - Matching

    /// How well `item` matches `terms`, lower is better; `nil` when it doesn't match at all.
    ///
    /// Every term must appear somewhere in the name (AND, like the web's search engine). Among
    /// matches: the exact name, then names starting with the query, then names where every term
    /// starts a word, then anything else that contains the terms.
    static func rank(of item: NoteItem, terms: [String], aliases: [String] = []) -> Int? {
        guard !terms.isEmpty else { return nil }
        return ([searchableName(of: item)] + aliases.map(normalize))
            .compactMap { rank(ofName: $0, terms: terms) }
            .min()
    }

    private static func rank(ofName name: String, terms: [String]) -> Int? {
        guard terms.allSatisfy({ name.contains($0) }) else { return nil }

        let phrase = terms.joined(separator: " ")
        if name == phrase { return 0 }
        if name.hasPrefix(phrase) { return 1 }
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if terms.allSatisfy({ term in words.contains(where: { $0.hasPrefix(term) }) }) { return 2 }
        return 3
    }

    /// The items in `candidates` matching `query`, best first; ties go to the most recently
    /// modified, then by name.
    ///
    /// - Parameters:
    ///   - scopeFolderID: when set, only items inside that folder — at any depth — are returned.
    ///   - parentOf: the parent folder of a folder id, for walking up to `scopeFolderID`. Only
    ///     consulted when a scope is set.
    ///   - aliases: other names notes are known by, by item id.
    static func results(
        for query: String,
        in candidates: [NoteItem],
        within scopeFolderID: String? = nil,
        parentOf: (String) -> String? = { _ in nil },
        aliases: [String: [String]] = [:]
    ) -> [NoteItem] {
        let terms = terms(in: query)
        guard !terms.isEmpty else { return [] }

        return candidates
            .filter { item in
                guard let scopeFolderID else { return true }
                return isInside(item, folderID: scopeFolderID, parentOf: parentOf)
            }
            .compactMap { item in rank(of: item, terms: terms, aliases: aliases[item.id] ?? []).map { (item, $0) } }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                if lhs.0.modifiedAt != rhs.0.modifiedAt { return lhs.0.modifiedAt > rhs.0.modifiedAt }
                return lhs.0.name.localizedStandardCompare(rhs.0.name) == .orderedAscending
            }
            .map(\.0)
    }

    /// Whether `item` sits somewhere under `folderID`. The folder itself is not inside itself.
    static func isInside(_ item: NoteItem, folderID: String,
                         parentOf: (String) -> String?) -> Bool {
        var current = item.parentID
        var seen: Set<String> = []
        while let id = current, seen.insert(id).inserted {
            if id == folderID { return true }
            current = parentOf(id)
        }
        return false
    }
}
