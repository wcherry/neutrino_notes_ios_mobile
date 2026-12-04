import Foundation

// MARK: - DriveTagging

/// The slice of `TagsService` front-matter tag sync needs, so the sync can be tested without HTTP.
@MainActor
protocol DriveTagging: AnyObject {
    func fetchAllTags() async throws -> [NoteTag]
    func loadTags(for fileID: String) async throws -> [NoteTag]
    func createTag(named name: String) async throws -> NoteTag
    func addTag(_ tag: NoteTag, to fileID: String) async throws
    func removeTag(_ tag: NoteTag, from fileID: String) async throws
}

extension TagsService: DriveTagging {}

// MARK: - FrontMatterTagSync

/// A note's front-matter `tags:` as Drive tags (issue #22), a port of the web app's
/// `noteTagSync.ts` so the two clients manage the same tags the same way.
///
/// Tags written in a note's front matter also tag the note's Drive file, so it shows in the Tags
/// section here and on Drive's tag pages. That was a choice made on the web issue knowing its cost:
/// the note body is end-to-end encrypted, and Drive keeps tag names in plaintext, so the server
/// learns these names.
///
/// Front matter only manages the tags it put there. A Drive tag added by hand — in the tag picker,
/// or in Drive — that the front matter never listed is left alone; one the front matter listed and
/// then stopped listing is taken off. "What it listed" is the set this was last called with for the
/// note, which the editor seeds with the tags the note had when it was opened.
enum FrontMatterTagSync {

    /// Brings `fileID`'s Drive tags in line with its front matter: adds every tag in `next`
    /// (creating it if the user has none by that name), and removes each tag in `previous` that
    /// `next` no longer lists. Names match case-insensitively, as Drive's own do.
    @MainActor
    static func sync(fileID: String, next: [String], previous: [String], using tags: any DriveTagging) async throws {
        var wanted: [(key: String, name: String)] = []
        for tag in next {
            let name = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.lowercased()
            if !key.isEmpty, !wanted.contains(where: { $0.key == key }) { wanted.append((key, name)) }
        }
        let wantedKeys = Set(wanted.map(\.key))
        let dropped = Set(previous.map(Self.key)).subtracting(wantedKeys).subtracting([""])
        guard !wanted.isEmpty || !dropped.isEmpty else { return }

        let all = try await tags.fetchAllTags()
        let onFile = try await tags.loadTags(for: fileID)
        var byName: [String: NoteTag] = [:]
        for tag in all where byName[key(tag.name)] == nil { byName[key(tag.name)] = tag }
        let present = Set(onFile.map { key($0.name) })

        for (key, name) in wanted where !present.contains(key) {
            let tag: NoteTag
            if let existing = byName[key] {
                tag = existing
            } else {
                do {
                    tag = try await tags.createTag(named: name)
                } catch TagsError.duplicateName {
                    // Created elsewhere since the list was read — use that one.
                    guard let created = try await tags.fetchAllTags().first(where: { Self.key($0.name) == key })
                    else { throw TagsError.duplicateName(name) }
                    tag = created
                }
            }
            try await tags.addTag(tag, to: fileID)
        }
        for tag in onFile where dropped.contains(key(tag.name)) {
            try await tags.removeTag(tag, from: fileID)
        }
    }

    /// Whether two tag lists name the same tags, ignoring order and case.
    static func sameTags(_ a: [String], _ b: [String]) -> Bool {
        Set(a.map(key)) == Set(b.map(key))
    }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
