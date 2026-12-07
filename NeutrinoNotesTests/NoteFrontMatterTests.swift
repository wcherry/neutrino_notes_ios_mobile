import XCTest
@testable import NeutrinoNotes

/// Issue #22: note front matter, recognised as the web app and the Atlas spec recognise it, read
/// for its known keys, and edited one property at a time — every byte the edit was not about stays
/// as it was. Ported from the web's `noteFrontMatter.test.ts` (wcherry/neutrino#257), so the two
/// clients are held to the same behaviour.
final class NoteFrontMatterTests: XCTestCase {

    private let obsidian = """
    # from Obsidian
    title: Plans   # display name
    tags: [work, "#urgent"]
    aliases:
      - Roadmap
      - Q3 plan
    created: 2024-01-05
    updated: 2024-01-05T10:30:00Z
    rating: 4
    draft: false
    nested:
      a: 1
    """

    private func meta(_ yaml: String) -> NoteMeta {
        NoteFrontMatter.meta(FrontMatter(yaml: yaml))
    }

    // MARK: - Split / Join

    func test_split_liftsTheBlockOffTheTopAndJoinPutsItBack() {
        let note = "---\n\(obsidian)\n---\n\n# Heading\n\nBody text\n"
        let parts = NoteFrontMatter.split(note)
        XCTAssertEqual(parts.frontMatter, FrontMatter(yaml: obsidian, close: .dashes))
        XCTAssertEqual(parts.body, "# Heading\n\nBody text\n")
        XCTAssertEqual(NoteFrontMatter.join(parts.frontMatter, body: parts.body), note)
    }

    func test_split_acceptsDotsAsTheClosingFenceAndJoinWritesItBack() {
        let note = "---\ntitle: X\n...\n\nBody\n"
        let parts = NoteFrontMatter.split(note)
        XCTAssertEqual(parts.frontMatter?.close, .dots)
        XCTAssertEqual(NoteFrontMatter.join(parts.frontMatter, body: parts.body), note)
    }

    func test_split_leavesANoteWithoutFrontMatterOrWithAnUnclosedFenceAlone() {
        XCTAssertNil(NoteFrontMatter.split("# Just a note\n").frontMatter)
        XCTAssertEqual(NoteFrontMatter.split("# Just a note\n").body, "# Just a note\n")
        let unclosed = "---\ntitle: X\nno close"
        XCTAssertNil(NoteFrontMatter.split(unclosed).frontMatter)
        XCTAssertEqual(NoteFrontMatter.split(unclosed).body, unclosed)
        // A divider later in a note is not front matter.
        XCTAssertNil(NoteFrontMatter.split("Intro\n\n---\n\nMore\n").frontMatter)
    }

    func test_split_roundTripsANoteThatIsAllFrontMatterAndAnEmptyBlock() {
        for note in ["---\ntitle: X\n---\n", "---\n---\n"] {
            let parts = NoteFrontMatter.split(note)
            XCTAssertEqual(NoteFrontMatter.join(parts.frontMatter, body: parts.body), note)
        }
    }

    func test_split_readsWindowsLineEndingsAndAByteOrderMark() {
        let parts = NoteFrontMatter.split("\u{FEFF}---\r\ntitle: X\r\n---\r\nBody")
        XCTAssertEqual(parts.frontMatter?.yaml, "title: X")
        XCTAssertEqual(parts.body, "Body")
        XCTAssertEqual(NoteFrontMatter.meta(parts.frontMatter).title, "X")
    }

    func test_split_toleratesTrailingSpacesOnAFence() {
        XCTAssertEqual(NoteFrontMatter.split("---  \ntitle: X\n---\t\nBody").frontMatter?.yaml, "title: X")
    }

    // MARK: - Reading

    func test_readProperties_listsEveryPropertyInOrderWithAKind() {
        let props = NoteFrontMatter.readProperties(obsidian)
        XCTAssertEqual(props.map(\.key), ["title", "tags", "aliases", "created", "updated", "rating", "draft", "nested"])
        XCTAssertEqual(props.map(\.kind), [.text, .list, .list, .date, .datetime, .number, .checkbox, .other])
        XCTAssertEqual(props.first { $0.key == "tags" }?.value, .list(["work", "#urgent"]))
        XCTAssertEqual(props.first { $0.key == "created" }?.value, .date("2024-01-05"))
        XCTAssertEqual(props.first { $0.key == "rating" }?.value, .number(4))
        XCTAssertEqual(props.first { $0.key == "draft" }?.value, .checkbox(false))
    }

    func test_meta_givesTheKnownKeysTheirMeaning() {
        XCTAssertEqual(meta(obsidian), NoteMeta(
            title: "Plans",
            tags: ["work", "urgent"],
            aliases: ["Roadmap", "Q3 plan"],
            created: "2024-01-05",
            updated: "2024-01-05T10:30:00.000Z"
        ))
    }

    func test_meta_readsTagsAndAliasesWrittenAsStringsAndDropsDuplicates() {
        let m = meta("tags: \"#a, b c\"\naliases: Only one")
        XCTAssertEqual(m.tags, ["a", "b", "c"])
        XCTAssertEqual(m.aliases, ["Only one"])
        XCTAssertEqual(meta("tags: [a, A, a]").tags, ["a"])
    }

    func test_meta_ignoresATitleThatIsNotText() {
        XCTAssertNil(meta("title: 12").title)
        XCTAssertNil(meta("title: '   '").title)
    }

    func test_unreadableYAMLIsNoPropertiesNeverAnError() {
        let bad = "title: [unclosed"
        XCTAssertFalse(NoteFrontMatter.isReadable(bad))
        XCTAssertEqual(NoteFrontMatter.readProperties(bad), [])
        XCTAssertEqual(meta(bad), NoteMeta())
        XCTAssertEqual(meta("- a list\n- not a map").tags, [])
        XCTAssertFalse(NoteFrontMatter.isReadable("- a list\n- not a map"))
    }

    func test_duplicateKeysAreUnreadable_asOnTheWeb() {
        XCTAssertFalse(NoteFrontMatter.isReadable("title: A\ntitle: B"))
    }

    func test_emptyAndCommentOnlyYAMLAreReadable() {
        XCTAssertTrue(NoteFrontMatter.isReadable(""))
        XCTAssertTrue(NoteFrontMatter.isReadable("# just a comment"))
        XCTAssertEqual(NoteFrontMatter.readProperties("# just a comment"), [])
    }

    // MARK: - Editing One Property

    func test_setProperty_changesOnlyThatPropertyByteForByte() {
        let next = NoteFrontMatter.setProperty(obsidian, key: "rating", .number(5))
        XCTAssertEqual(next, obsidian.replacingOccurrences(of: "rating: 4", with: "rating: 5"))
    }

    func test_setProperty_keepsAnInlineCommentAfterTheValueItReplaces() {
        let next = NoteFrontMatter.setProperty(obsidian, key: "title", .text("Big plans"))
        XCTAssertEqual(next, obsidian.replacingOccurrences(of: "title: Plans", with: "title: Big plans"))
    }

    func test_setProperty_keepsAHashInsideAQuotedValue() {
        let yaml = "title: \"a # b\" # note\nother: 1"
        let next = NoteFrontMatter.setProperty(yaml, key: "title", .text("c"))
        XCTAssertEqual(next, "title: c # note\nother: 1")
    }

    func test_setProperty_keepsAFlowListFlowAndABlockListBlock() throws {
        let tags = try XCTUnwrap(NoteFrontMatter.setProperty(obsidian, key: "tags", .list(["work", "home"])))
        XCTAssertEqual(tags.components(separatedBy: "\n")[2], "tags: [work, home]")

        let aliases = try XCTUnwrap(NoteFrontMatter.setProperty(obsidian, key: "aliases", .list(["Roadmap"])))
        XCTAssertTrue(aliases.contains("aliases:\n  - Roadmap\ncreated: 2024-01-05"))
        // Nothing else moved.
        XCTAssertEqual(aliases.replacingOccurrences(of: "aliases:\n  - Roadmap\n", with: ""),
                       obsidian.replacingOccurrences(of: "aliases:\n  - Roadmap\n  - Q3 plan\n", with: ""))
    }

    func test_setProperty_keepsABlockListsOwnIndentation() {
        let yaml = "aliases:\n    - A\n    - B\nx: 1"
        XCTAssertEqual(NoteFrontMatter.setProperty(yaml, key: "aliases", .list(["C"])), "aliases:\n    - C\nx: 1")
    }

    func test_setProperty_keepsCommentLinesBetweenProperties() {
        let yaml = "aliases:\n  - A\n# about rating\nrating: 1"
        XCTAssertEqual(NoteFrontMatter.setProperty(yaml, key: "aliases", .list(["B"])),
                       "aliases:\n  - B\n# about rating\nrating: 1")
    }

    func test_setProperty_writesADateAsAPlainYAMLDateAndACheckboxAsABoolean() throws {
        let date = try XCTUnwrap(NoteFrontMatter.setProperty(obsidian, key: "created", .date("2025-02-03")))
        XCTAssertTrue(date.contains("\ncreated: 2025-02-03\n"))
        XCTAssertEqual(meta(date).created, "2025-02-03")
        XCTAssertTrue(NoteFrontMatter.setProperty(obsidian, key: "draft", .checkbox(true))?.contains("\ndraft: true\n") == true)
    }

    func test_setProperty_writesADateTimeThatReadsBackAsOne() throws {
        let when = try XCTUnwrap(NoteFrontMatter.date(fromISOString: "2025-02-03T09:15:00Z"))
        let yaml = try XCTUnwrap(NoteFrontMatter.setProperty("updated: x", key: "updated", .datetime(when)))
        XCTAssertEqual(yaml, "updated: 2025-02-03T09:15:00Z")
        XCTAssertEqual(meta(yaml).updated, "2025-02-03T09:15:00.000Z")
    }

    func test_setProperty_quotesATextValueOnlyWhenYAMLNeedsIt() throws {
        for value in ["Plans: Q3", "true", "12", "#tag", "", "it's", "  padded ", "Café ☕︎"] {
            let next = try XCTUnwrap(NoteFrontMatter.setProperty("title: X", key: "title", .text(value)))
            XCTAssertEqual(NoteFrontMatter.readProperties(next).first?.value, .text(value), "\(value) -> \(next)")
        }
        XCTAssertEqual(NoteFrontMatter.setProperty("title: X", key: "title", .text("Plain words")), "title: Plain words")
        XCTAssertEqual(NoteFrontMatter.setProperty("title: X", key: "title", .text("Café")), "title: Café")
    }

    func test_setProperty_listItemsThatNeedQuotingReadBack() throws {
        let next = try XCTUnwrap(NoteFrontMatter.setProperty("", key: "tags", .list(["a, b", "yes", "plain"])))
        XCTAssertEqual(NoteFrontMatter.readProperties(next).first?.value, .list(["a, b", "yes", "plain"]))
    }

    func test_setProperty_addsANewPropertyAtTheEnd() {
        XCTAssertEqual(NoteFrontMatter.setProperty("title: X", key: "status", .text("draft")), "title: X\nstatus: draft")
        XCTAssertEqual(NoteFrontMatter.setProperty("", key: "title", .text("X")), "title: X")
        XCTAssertEqual(NoteFrontMatter.setProperty("title: X\n\n", key: "n", .number(1.5)), "title: X\nn: 1.5")
    }

    func test_setProperty_replacesABlockScalarWholeKeepingAHashInItsText() {
        let yaml = "summary: |\n  line one\n  # not a comment\nnext: 1"
        XCTAssertEqual(NoteFrontMatter.setProperty(yaml, key: "summary", .text("short")), "summary: short\nnext: 1")
    }

    func test_deleteProperty_removesItsLinesAndNothingElse() {
        XCTAssertEqual(NoteFrontMatter.deleteProperty(obsidian, key: "aliases"),
                       obsidian.replacingOccurrences(of: "aliases:\n  - Roadmap\n  - Q3 plan\n", with: ""))
        XCTAssertEqual(NoteFrontMatter.deleteProperty(obsidian, key: "nested"),
                       obsidian.replacingOccurrences(of: "\nnested:\n  a: 1", with: ""))
        XCTAssertEqual(NoteFrontMatter.deleteProperty(obsidian, key: "missing"), obsidian)
    }

    func test_editingRefusesYAMLItCannotRead() {
        XCTAssertNil(NoteFrontMatter.setProperty("title: [unclosed", key: "title", .text("X")))
        XCTAssertNil(NoteFrontMatter.deleteProperty("title: [unclosed", key: "title"))
    }

    func test_canAddKey_onlyOffersAPlainUnusedKey() {
        XCTAssertTrue(NoteFrontMatter.canAddKey(obsidian, key: "status"))
        XCTAssertFalse(NoteFrontMatter.canAddKey(obsidian, key: "title"))
        XCTAssertFalse(NoteFrontMatter.canAddKey(obsidian, key: "a: b"))
        XCTAssertFalse(NoteFrontMatter.canAddKey(obsidian, key: "  "))
    }

    func test_anEditedNoteRoundTripsThroughSplitAndJoin() throws {
        let note = "---\n\(obsidian)\n---\n\nBody\n"
        let parts = NoteFrontMatter.split(note)
        let yaml = try XCTUnwrap(NoteFrontMatter.setProperty(try XCTUnwrap(parts.frontMatter).yaml,
                                                             key: "rating", .number(5)))
        let saved = NoteFrontMatter.join(FrontMatter(yaml: yaml), body: parts.body)
        XCTAssertEqual(saved, note.replacingOccurrences(of: "rating: 4", with: "rating: 5"))
    }
}

// MARK: - iOS Edge Cases

final class NoteFrontMatterEdgeTests: XCTestCase {

    func test_aFlowMappingRootIsReadButNotEditedInPlace() {
        XCTAssertEqual(NoteFrontMatter.readProperties("{title: X}").map(\.key), ["title"])
        XCTAssertNil(NoteFrontMatter.setProperty("{title: X}", key: "title", .text("Y")))
    }

    func test_aMultiLineTextValueReadsBack() throws {
        let yaml = try XCTUnwrap(NoteFrontMatter.setProperty("a: 1\nb: 2", key: "a", .text("one\ntwo")))
        XCTAssertEqual(NoteFrontMatter.readProperties(yaml).first?.value, .text("one\ntwo"))
        XCTAssertTrue(yaml.hasSuffix("\nb: 2"))
    }

    func test_editingTheLastPropertyKeepsItsInlineComment() {
        XCTAssertEqual(NoteFrontMatter.setProperty("a: 1\nrating: 4 # out of 5", key: "rating", .number(3)),
                       "a: 1\nrating: 3 # out of 5")
    }

    func test_anIndentedRootIsEditedAtItsOwnIndentation() {
        XCTAssertEqual(NoteFrontMatter.setProperty("  a: 1\n  b: 2", key: "a", .number(5)), "  a: 5\n  b: 2")
    }

    func test_aNullValueIsEmptyTextAndCanBeSet() {
        XCTAssertEqual(NoteFrontMatter.readProperties("title:").first?.value, .text(""))
        XCTAssertEqual(NoteFrontMatter.setProperty("title:\nx: 1", key: "title", .text("T")), "title: T\nx: 1")
    }
}
