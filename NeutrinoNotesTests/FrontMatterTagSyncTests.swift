import XCTest
@testable import NeutrinoNotes

/// Issue #22: front-matter `tags:` kept in step with the note's Drive tags, managing only the tags
/// the front matter put there. Mirrors the web's tag-sync tests in `noteFrontMatterIntegration`.
@MainActor
final class FrontMatterTagSyncTests: XCTestCase {

    /// An in-memory Drive tag store recording every write.
    private final class FakeTags: DriveTagging {
        var all: [NoteTag]
        var onFile: [String: [NoteTag]]
        var created: [String] = []
        var added: [String] = []
        var removed: [String] = []
        var failListing = false

        init(all: [NoteTag] = [], onFile: [String: [NoteTag]] = [:]) {
            self.all = all
            self.onFile = onFile
        }

        func fetchAllTags() async throws -> [NoteTag] {
            if failListing { throw TagsError.serverError(statusCode: 500) }
            return all
        }
        func loadTags(for fileID: String) async throws -> [NoteTag] { onFile[fileID] ?? [] }
        func createTag(named name: String) async throws -> NoteTag {
            let tag = NoteTag(id: "new-\(name)", name: name, createdAt: Date())
            all.append(tag)
            created.append(name)
            return tag
        }
        func addTag(_ tag: NoteTag, to fileID: String) async throws {
            onFile[fileID, default: []].append(tag)
            added.append(tag.name)
        }
        func removeTag(_ tag: NoteTag, from fileID: String) async throws {
            onFile[fileID]?.removeAll { $0.id == tag.id }
            removed.append(tag.name)
        }
    }

    private func tag(_ id: String, _ name: String) -> NoteTag {
        NoteTag(id: id, name: name, createdAt: Date())
    }

    func test_sync_addsListedTagsReusingExistingOnesAndCreatingTheRest() async throws {
        let fake = FakeTags(all: [tag("w", "Work")])
        try await FrontMatterTagSync.sync(fileID: "n", next: ["work", "urgent"], previous: [], using: fake)
        XCTAssertEqual(fake.created, ["urgent"])
        XCTAssertEqual(Set(fake.added), ["Work", "urgent"])
        XCTAssertEqual(fake.removed, [])
    }

    func test_sync_skipsTagsAlreadyOnTheFile() async throws {
        let work = tag("w", "Work")
        let fake = FakeTags(all: [work], onFile: ["n": [work]])
        try await FrontMatterTagSync.sync(fileID: "n", next: ["WORK"], previous: ["work"], using: fake)
        XCTAssertEqual(fake.added, [])
        XCTAssertEqual(fake.created, [])
    }

    func test_sync_removesOnlyTagsTheFrontMatterDropped_notOnesAddedByHand() async throws {
        let old = tag("o", "old"), manual = tag("m", "manual"), keep = tag("k", "keep")
        let fake = FakeTags(all: [old, manual, keep], onFile: ["n": [old, manual, keep]])
        try await FrontMatterTagSync.sync(fileID: "n", next: ["keep"], previous: ["old", "keep"], using: fake)
        XCTAssertEqual(fake.removed, ["old"])
        XCTAssertEqual(fake.onFile["n"]?.map(\.name), ["manual", "keep"])
    }

    func test_sync_makesNoRequestWhenThereIsNothingToDo() async throws {
        let fake = FakeTags()
        fake.failListing = true
        try await FrontMatterTagSync.sync(fileID: "n", next: [], previous: [], using: fake)
    }

    func test_sync_throwsWhenTheTagListCantBeRead_ratherThanCreateDuplicates() async {
        let fake = FakeTags()
        fake.failListing = true
        do {
            try await FrontMatterTagSync.sync(fileID: "n", next: ["a"], previous: [], using: fake)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(fake.created, [])
        }
    }

    func test_sameTags_ignoresOrderAndCase() {
        XCTAssertTrue(FrontMatterTagSync.sameTags(["A", "b"], ["B", "a"]))
        XCTAssertFalse(FrontMatterTagSync.sameTags(["a"], ["a", "b"]))
    }
}
