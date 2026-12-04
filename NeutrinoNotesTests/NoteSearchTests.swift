import XCTest
@testable import NeutrinoNotes

/// Issue #6: name matching and ranking behind the browser's search field.
final class NoteSearchTests: XCTestCase {

    // MARK: - Fixtures

    private func note(_ id: String, _ name: String, parent: String? = nil,
                      modified: TimeInterval = 0) -> NoteItem {
        NoteItem(id: id, name: name, type: .file, parentID: parent, size: 10,
                 modifiedAt: Date(timeIntervalSince1970: modified), isTrashed: false,
                 mimeType: NoteItem.markdownMIME)
    }

    private func folder(_ id: String, _ name: String, parent: String? = nil) -> NoteItem {
        NoteItem(id: id, name: name, type: .folder, parentID: parent, size: nil,
                 modifiedAt: Date(timeIntervalSince1970: 0), isTrashed: false, mimeType: nil)
    }

    private func ids(_ items: [NoteItem]) -> [String] { items.map(\.id) }

    // MARK: - Normalization

    func test_terms_foldCaseAndDiacritics() {
        XCTAssertEqual(NoteSearch.terms(in: "  Résumé  DRAFT "), ["resume", "draft"])
    }

    func test_terms_blankQueryHasNoTerms() {
        XCTAssertEqual(NoteSearch.terms(in: "   \n"), [])
    }

    func test_searchableName_dropsMarkdownExtensionFromNotesOnly() {
        XCTAssertEqual(NoteSearch.searchableName(of: note("1", "Ideas.MD")), "ideas")
        XCTAssertEqual(NoteSearch.searchableName(of: folder("2", "Archive.md")), "archive.md")
    }

    // MARK: - Matching

    func test_results_blankQueryReturnsNothing() {
        XCTAssertTrue(NoteSearch.results(for: " ", in: [note("1", "Anything.md")]).isEmpty)
    }

    func test_results_matchesSubstringCaseAndDiacriticInsensitively() {
        let items = [note("1", "Café Menu.md"), note("2", "Groceries.md")]
        XCTAssertEqual(ids(NoteSearch.results(for: "CAFE", in: items)), ["1"])
        XCTAssertEqual(ids(NoteSearch.results(for: "cer", in: items)), ["2"])
    }

    func test_results_requireEveryTerm() {
        let items = [note("1", "Meeting notes 2026.md"), note("2", "Meeting agenda.md")]
        XCTAssertEqual(ids(NoteSearch.results(for: "meeting 2026", in: items)), ["1"])
    }

    func test_results_extensionIsNotSearchable() {
        XCTAssertTrue(NoteSearch.results(for: "md", in: [note("1", "Plan.md")]).isEmpty)
    }

    func test_results_includeFolders() {
        let items = [folder("f", "Projects"), note("n", "Project plan.md")]
        XCTAssertEqual(Set(ids(NoteSearch.results(for: "project", in: items))), ["f", "n"])
    }

    // MARK: - Ranking

    func test_results_rankExactThenPrefixThenWordThenSubstring() {
        let items = [
            note("substring", "Misplanned.md", modified: 4),
            note("word", "Q3 plan review.md", modified: 3),
            note("prefix", "Planning.md", modified: 2),
            note("exact", "Plan.md", modified: 1),
        ]
        XCTAssertEqual(ids(NoteSearch.results(for: "plan", in: items)),
                       ["exact", "prefix", "word", "substring"])
    }

    func test_results_tiesGoToMostRecentlyModified() {
        let items = [note("old", "Trip notes.md", modified: 1), note("new", "Trip ideas.md", modified: 2)]
        XCTAssertEqual(ids(NoteSearch.results(for: "trip", in: items)), ["new", "old"])
    }

    // MARK: - Folder Scope

    func test_results_scopeKeepsOnlyTheFolderSubtree() {
        let parents = ["work": "root-child", "deep": "work"]
        let items = [
            note("direct", "Budget.md", parent: "work"),
            note("nested", "Budget 2.md", parent: "deep"),
            note("outside", "Budget 3.md", parent: nil),
            folder("work", "Budget folder", parent: nil),
        ]
        let results = NoteSearch.results(for: "budget", in: items, within: "work",
                                         parentOf: { parents[$0] })
        XCTAssertEqual(Set(ids(results)), ["direct", "nested"])
    }

    func test_isInside_terminatesOnACycle() {
        let parents = ["a": "b", "b": "a"]
        XCTAssertFalse(NoteSearch.isInside(note("n", "x", parent: "a"), folderID: "z",
                                           parentOf: { parents[$0] }))
    }
}

// MARK: - Aliases (issue #22)

final class NoteSearchAliasTests: XCTestCase {

    private func note(_ id: String, _ name: String) -> NoteItem {
        NoteItem(id: id, name: name, type: .file, parentID: nil, size: 10, modifiedAt: Date(),
                 isTrashed: false, mimeType: NoteItem.markdownMIME)
    }

    func test_results_findANoteByAnAlias() {
        let results = NoteSearch.results(for: "roadmap", in: [note("p", "Plans.md"), note("x", "Other.md")],
                                         aliases: ["p": ["Roadmap"]])
        XCTAssertEqual(results.map(\.id), ["p"])
    }

    func test_rank_isTheBestOfTheNameAndItsAliases() {
        XCTAssertEqual(NoteSearch.rank(of: note("p", "Misc roadmap notes.md"), terms: ["roadmap"],
                                       aliases: ["Roadmap"]), 0)
    }
}
