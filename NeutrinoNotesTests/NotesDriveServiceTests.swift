import XCTest
@testable import NeutrinoNotes

/// Unit tests for NotesDriveService covering optimistic mutation logic and section queries.
/// Tests use the DEBUG seed initializer to pre-populate state without network calls.
@MainActor
final class NotesDriveServiceTests: XCTestCase {

    // MARK: - Fixtures

    private func makeFolder(id: String, name: String, parentID: String? = nil) -> NoteItem {
        NoteItem(id: id, name: name, type: .folder, parentID: parentID,
                 size: nil, modifiedAt: Date(), isTrashed: false, mimeType: nil)
    }

    private func makeFile(id: String, name: String, parentID: String? = nil,
                          mimeType: String = NoteItem.markdownMIME) -> NoteItem {
        NoteItem(id: id, name: name, type: .file, parentID: parentID,
                 size: 1024, modifiedAt: Date(), isTrashed: false, mimeType: mimeType)
    }

    // MARK: - createFolder

    func test_createFolder_addsOptimisticPlaceholderToAllItems() {
        let sut = NotesDriveService()
        sut.createFolder(name: "New Folder", parentID: nil)

        XCTAssertTrue(sut.allItems.contains(where: { $0.name == "New Folder" && $0.type == .folder }))
    }

    func test_createFolder_placeholderHasCorrectParentID() {
        let sut = NotesDriveService()
        sut.createFolder(name: "Sub", parentID: "parent-id")

        let created = sut.allItems.first(where: { $0.name == "Sub" })
        XCTAssertEqual(created?.parentID, "parent-id")
    }

    func test_createFolder_placeholderIsNotTrashed() {
        let sut = NotesDriveService()
        sut.createFolder(name: "Clean", parentID: nil)

        XCTAssertEqual(sut.allItems.first(where: { $0.name == "Clean" })?.isTrashed, false)
    }

    func test_createFolder_appearsInMyNotesSection() {
        let sut = NotesDriveService()
        sut.createFolder(name: "Root Folder", parentID: nil)

        let visible = sut.items(in: .myNotes, parentID: nil)
        XCTAssertTrue(visible.contains(where: { $0.name == "Root Folder" }))
    }

    // MARK: - rename

    func test_rename_updatesNameImmediately() {
        let file = makeFile(id: "f1", name: "Original")
        let sut = NotesDriveService(myNotes: [file])

        sut.rename(itemID: "f1", to: "Renamed")

        XCTAssertEqual(sut.allItems.first(where: { $0.id == "f1" })?.name, "Renamed")
    }

    func test_rename_updatesModifiedAt() {
        let old = Date(timeIntervalSince1970: 0)
        var file = makeFile(id: "f1", name: "Old")
        file.modifiedAt = old
        let sut = NotesDriveService(myNotes: [file])

        sut.rename(itemID: "f1", to: "New")

        let updated = sut.allItems.first(where: { $0.id == "f1" })
        XCTAssertGreaterThan(updated?.modifiedAt ?? old, old)
    }

    func test_rename_unknownID_doesNothing() {
        let sut = NotesDriveService()
        let before = sut.allItems.count

        sut.rename(itemID: "ghost", to: "Anything")

        XCTAssertEqual(sut.allItems.count, before)
    }

    // MARK: - delete (soft — move to Trash)

    func test_delete_nonTrashedFile_removesFromAllItems() {
        let file = makeFile(id: "f1", name: "Doc")
        let sut = NotesDriveService(myNotes: [file])

        sut.delete(itemID: "f1")

        XCTAssertNil(sut.allItems.first(where: { $0.id == "f1" }))
    }

    func test_delete_nonTrashedFile_addsToTrashItems() {
        let file = makeFile(id: "f1", name: "Doc")
        let sut = NotesDriveService(myNotes: [file])

        sut.delete(itemID: "f1")

        XCTAssertTrue(sut.trashItems.contains(where: { $0.id == "f1" && $0.isTrashed }))
    }

    func test_delete_nonTrashedFile_noLongerAppearsInMyNotesSection() {
        let file = makeFile(id: "f1", name: "Doc", parentID: nil)
        let sut = NotesDriveService(myNotes: [file])

        sut.delete(itemID: "f1")

        XCTAssertFalse(sut.items(in: .myNotes, parentID: nil).contains(where: { $0.id == "f1" }))
    }

    func test_delete_nonTrashedFile_appearsInTrashSection() {
        let file = makeFile(id: "f1", name: "Doc", parentID: nil)
        let sut = NotesDriveService(myNotes: [file])

        sut.delete(itemID: "f1")

        XCTAssertTrue(sut.items(in: .trash, parentID: nil).contains(where: { $0.id == "f1" }))
    }

    // MARK: - delete (hard — already in Trash)

    func test_delete_alreadyTrashedItem_removesFromTrashItems() {
        var trashed = makeFile(id: "f1", name: "Old")
        trashed.isTrashed = true
        let sut = NotesDriveService(trash: [trashed])

        sut.delete(itemID: "f1")

        XCTAssertFalse(sut.trashItems.contains(where: { $0.id == "f1" }))
    }

    func test_delete_softThenHard_fullyRemovesItem() {
        let file = makeFile(id: "f1", name: "Doc")
        let sut = NotesDriveService(myNotes: [file])

        sut.delete(itemID: "f1")   // soft
        sut.delete(itemID: "f1")   // hard

        XCTAssertFalse(sut.allItems.contains(where: { $0.id == "f1" }))
        XCTAssertFalse(sut.trashItems.contains(where: { $0.id == "f1" }))
    }

    // MARK: - move

    func test_move_changesParentID() {
        let file = makeFile(id: "f1", name: "Doc", parentID: "folder-a")
        let dest = makeFolder(id: "folder-b", name: "B")
        let sut = NotesDriveService(myNotes: [file, dest])

        sut.move(itemID: "f1", to: "folder-b")

        XCTAssertEqual(sut.allItems.first(where: { $0.id == "f1" })?.parentID, "folder-b")
    }

    func test_move_toRoot_setsParentIDNil() {
        let file = makeFile(id: "f1", name: "Doc", parentID: "folder-a")
        let sut = NotesDriveService(myNotes: [file])

        sut.move(itemID: "f1", to: nil)

        XCTAssertNil(sut.allItems.first(where: { $0.id == "f1" })?.parentID)
    }

    func test_move_folderIntoOwnDescendant_isIgnored() {
        let parent = makeFolder(id: "p", name: "Parent")
        let child = makeFolder(id: "c", name: "Child", parentID: "p")
        let sut = NotesDriveService(myNotes: [parent, child])

        sut.move(itemID: "p", to: "c")

        // Parent's parentID must not have changed.
        XCTAssertEqual(sut.allItems.first(where: { $0.id == "p" })?.parentID, parent.parentID)
    }

    // MARK: - restore

    func test_restore_movesItemFromTrashToAllItems() {
        var trashed = makeFile(id: "f1", name: "Doc")
        trashed.isTrashed = true
        let sut = NotesDriveService(trash: [trashed])

        sut.restore(itemID: "f1")

        XCTAssertNotNil(sut.allItems.first(where: { $0.id == "f1" }))
        XCTAssertFalse(sut.trashItems.contains(where: { $0.id == "f1" }))
    }

    func test_restore_restoredItemIsNotTrashed() {
        var trashed = makeFile(id: "f1", name: "Doc")
        trashed.isTrashed = true
        let sut = NotesDriveService(trash: [trashed])

        sut.restore(itemID: "f1")

        XCTAssertEqual(sut.allItems.first(where: { $0.id == "f1" })?.isTrashed, false)
    }

    func test_restore_unknownID_doesNothing() {
        let sut = NotesDriveService()
        sut.restore(itemID: "ghost")
        XCTAssertTrue(sut.allItems.isEmpty)
        XCTAssertTrue(sut.trashItems.isEmpty)
    }

    // MARK: - emptyTrash

    func test_emptyTrash_clearsAllTrashItems() {
        var t1 = makeFile(id: "f1", name: "A"); t1.isTrashed = true
        var t2 = makeFolder(id: "d1", name: "B"); t2.isTrashed = true
        let sut = NotesDriveService(trash: [t1, t2])

        sut.emptyTrash()

        XCTAssertTrue(sut.trashItems.isEmpty)
    }

    func test_emptyTrash_doesNotAffectMyNotesItems() {
        let file = makeFile(id: "f1", name: "Keep")
        var trashed = makeFile(id: "f2", name: "Remove"); trashed.isTrashed = true
        let sut = NotesDriveService(myNotes: [file], trash: [trashed])

        sut.emptyTrash()

        XCTAssertTrue(sut.allItems.contains(where: { $0.id == "f1" }))
    }

    // MARK: - isDescendant

    func test_isDescendant_directChild_returnsTrue() {
        let parent = makeFolder(id: "p", name: "Parent")
        let child = makeFolder(id: "c", name: "Child", parentID: "p")
        let sut = NotesDriveService(myNotes: [parent, child])

        XCTAssertTrue(sut.isDescendant(potentialChildID: "c", ofFolderID: "p"))
    }

    func test_isDescendant_grandchild_returnsTrue() {
        let gp = makeFolder(id: "gp", name: "Grandparent")
        let p  = makeFolder(id: "p",  name: "Parent",     parentID: "gp")
        let c  = makeFolder(id: "c",  name: "Child",      parentID: "p")
        let sut = NotesDriveService(myNotes: [gp, p, c])

        XCTAssertTrue(sut.isDescendant(potentialChildID: "c", ofFolderID: "gp"))
    }

    func test_isDescendant_unrelated_returnsFalse() {
        let a = makeFolder(id: "a", name: "A")
        let b = makeFolder(id: "b", name: "B")
        let sut = NotesDriveService(myNotes: [a, b])

        XCTAssertFalse(sut.isDescendant(potentialChildID: "b", ofFolderID: "a"))
    }

    func test_isDescendant_self_returnsTrue() {
        let folder = makeFolder(id: "x", name: "X")
        let sut = NotesDriveService(myNotes: [folder])

        // Self is treated as a descendant so "move folder into itself" is rejected.
        XCTAssertTrue(sut.isDescendant(potentialChildID: "x", ofFolderID: "x"))
    }

    // MARK: - items(in:parentID:)

    func test_items_myNotes_filtersByParentID() {
        let root = makeFolder(id: "f1", name: "Root", parentID: nil)
        let sub  = makeFile(id: "f2",   name: "Sub",  parentID: "folder-a")
        let sut  = NotesDriveService(myNotes: [root, sub])

        let rootItems = sut.items(in: .myNotes, parentID: nil)
        XCTAssertTrue(rootItems.contains(where: { $0.id == "f1" }))
        XCTAssertFalse(rootItems.contains(where: { $0.id == "f2" }))
    }

    func test_items_trash_returnsTrashItems() {
        var t = makeFile(id: "t1", name: "Trashed"); t.isTrashed = true
        let sut = NotesDriveService(trash: [t])

        let result = sut.items(in: .trash, parentID: nil)
        XCTAssertTrue(result.contains(where: { $0.id == "t1" }))
    }

    // MARK: - Server-side note filtering

    /// The MIME this app writes has to be the one Drive's `type=note` listing matches, or notes
    /// created here never come back in a listing.
    func test_theNoteMIMEMatchesDrivesNativeNoteType() {
        XCTAssertEqual(NoteItem.markdownMIME, "text/markdown")
    }

    // MARK: - Epic 12: items(in: .tags)

    /// Tags browse tags, not items — `TagsView` owns that listing.
    func test_items_tags_isEmpty() {
        let sut = NotesDriveService(myNotes: [makeFile(id: "f1", name: "Note.md")])

        XCTAssertEqual(sut.items(in: .tags, parentID: nil).count, 0)
    }

    // MARK: - Epic 12: item(id:)

    func test_item_findsItemsInAllItems() {
        let sut = NotesDriveService(myNotes: [makeFile(id: "f1", name: "Note.md")])

        XCTAssertEqual(sut.item(id: "f1")?.name, "Note.md")
    }

    /// A note opened from Favorites or Recents was never part of a folder listing, so `allItems`
    /// alone would not find it.
    func test_item_findsItemsOnlyPresentInStarredOrRecents() {
        let starred = makeFile(id: "s1", name: "Starred.md")
        let recent = makeFile(id: "r1", name: "Recent.md")
        let sut = NotesDriveService(starred: [starred], recents: [recent])

        XCTAssertEqual(sut.item(id: "s1")?.name, "Starred.md")
        XCTAssertEqual(sut.item(id: "r1")?.name, "Recent.md")
    }

    func test_item_unknownID_isNil() {
        let sut = NotesDriveService()

        XCTAssertNil(sut.item(id: "nope"))
    }

    // MARK: - Epic 12: setStarred

    func test_setStarred_setsTheFlagImmediately() {
        let file = makeFile(id: "f1", name: "Note.md")
        let sut = NotesDriveService(myNotes: [file])

        sut.setStarred(itemID: "f1", isStarred: true)

        XCTAssertEqual(sut.allItems.first(where: { $0.id == "f1" })?.isStarred, true)
    }

    func test_setStarred_addsTheItemToFavorites() {
        let file = makeFile(id: "f1", name: "Note.md")
        let sut = NotesDriveService(myNotes: [file])

        sut.setStarred(itemID: "f1", isStarred: true)

        XCTAssertEqual(sut.starredItems.map(\.id), ["f1"])
    }

    func test_setStarred_putsTheNewestFavoriteFirst() {
        let first = makeFile(id: "f1", name: "First.md")
        let second = makeFile(id: "f2", name: "Second.md")
        let sut = NotesDriveService(myNotes: [first, second])

        sut.setStarred(itemID: "f1", isStarred: true)
        sut.setStarred(itemID: "f2", isStarred: true)

        XCTAssertEqual(sut.starredItems.map(\.id), ["f2", "f1"])
    }

    func test_setStarred_false_removesTheItemFromFavorites() {
        var file = makeFile(id: "f1", name: "Note.md")
        file.isStarred = true
        let sut = NotesDriveService(myNotes: [file], starred: [file])

        sut.setStarred(itemID: "f1", isStarred: false)

        XCTAssertTrue(sut.starredItems.isEmpty)
        XCTAssertEqual(sut.allItems.first(where: { $0.id == "f1" })?.isStarred, false)
    }

    func test_setStarred_updatesTheRecentsCopyToo() {
        let file = makeFile(id: "f1", name: "Note.md")
        let sut = NotesDriveService(myNotes: [file], recents: [file])

        sut.setStarred(itemID: "f1", isStarred: true)

        XCTAssertEqual(sut.recentItems.first(where: { $0.id == "f1" })?.isStarred, true)
    }

    /// Favorites and Recents are the only place a starred item lives when it was reached from
    /// those tabs, so starring must work without the item ever being in `allItems`.
    func test_setStarred_worksForAnItemKnownOnlyToRecents() {
        let file = makeFile(id: "r1", name: "Recent.md")
        let sut = NotesDriveService(recents: [file])

        sut.setStarred(itemID: "r1", isStarred: true)

        XCTAssertEqual(sut.starredItems.map(\.id), ["r1"])
    }

    func test_setStarred_unknownID_doesNothing() {
        let sut = NotesDriveService()

        sut.setStarred(itemID: "nope", isStarred: true)

        XCTAssertTrue(sut.starredItems.isEmpty)
    }

    // MARK: - Epic 12: listings react to trash / restore

    func test_delete_removesTheItemFromFavoritesAndRecents() {
        var file = makeFile(id: "f1", name: "Note.md")
        file.isStarred = true
        let sut = NotesDriveService(myNotes: [file], starred: [file], recents: [file])

        sut.delete(itemID: "f1")

        XCTAssertTrue(sut.starredItems.isEmpty)
        XCTAssertTrue(sut.recentItems.isEmpty)
    }

    func test_delete_keepsTheStarOnTheTrashedCopy() {
        var file = makeFile(id: "f1", name: "Note.md")
        file.isStarred = true
        let sut = NotesDriveService(myNotes: [file])

        sut.delete(itemID: "f1")

        XCTAssertEqual(sut.trashItems.first(where: { $0.id == "f1" })?.isStarred, true)
    }

    func test_restore_putsAStarredItemBackIntoFavorites() {
        var trashed = makeFile(id: "t1", name: "Note.md")
        trashed.isTrashed = true
        trashed.isStarred = true
        let sut = NotesDriveService(trash: [trashed])

        sut.restore(itemID: "t1")

        XCTAssertEqual(sut.starredItems.map(\.id), ["t1"])
    }

    // MARK: - Epic 12: noteContentWasSaved

    func test_noteContentWasSaved_updatesTheRecentsAndFavoritesCopies() {
        let file = makeFile(id: "f1", name: "Note.md")
        let sut = NotesDriveService(myNotes: [file], starred: [file], recents: [file])
        let savedAt = Date(timeIntervalSince1970: 1_800_000_000)

        sut.noteContentWasSaved(itemID: "f1", size: 4242, modifiedAt: savedAt)

        XCTAssertEqual(sut.recentItems.first?.modifiedAt, savedAt)
        XCTAssertEqual(sut.recentItems.first?.size, 4242)
        XCTAssertEqual(sut.starredItems.first?.modifiedAt, savedAt)
    }

    // MARK: - Epic 22: the Shared section

    private func makeSharedFile(id: String, name: String) -> NoteItem {
        NoteItem(id: id, name: name, type: .file, parentID: "their-folder", size: 1024,
                 modifiedAt: Date(), isTrashed: false, mimeType: NoteItem.markdownMIME,
                 isStarred: false, isShared: true)
    }

    func test_items_shared_returnsTheSharedListing() {
        let sut = NotesDriveService(shared: [makeSharedFile(id: "s1", name: "Theirs.md")])

        XCTAssertEqual(sut.items(in: .shared, parentID: nil).map(\.id), ["s1"])
    }

    /// Somebody else's folder cannot be listed, so every shared item sits at the top level and the
    /// section ignores `parentID` rather than filtering everything away.
    func test_items_shared_ignoresParentID() {
        let sut = NotesDriveService(shared: [makeSharedFile(id: "s1", name: "Theirs.md")])

        XCTAssertEqual(sut.items(in: .shared, parentID: "their-folder").map(\.id), ["s1"])
    }

    func test_items_shared_isEmptyWhenNothingIsShared() {
        let sut = NotesDriveService(myNotes: [makeFile(id: "f1", name: "Mine.md")])

        XCTAssertEqual(sut.items(in: .shared, parentID: nil), [])
    }

    /// The editor is pushed with an item found this way, and `isShared` is what makes it ask the
    /// server for a role instead of assuming ownership.
    func test_item_findsSharedItemsAndKeepsTheSharedFlag() {
        let sut = NotesDriveService(shared: [makeSharedFile(id: "s1", name: "Theirs.md")])

        XCTAssertEqual(sut.item(id: "s1")?.name, "Theirs.md")
        XCTAssertEqual(sut.item(id: "s1")?.isShared, true)
    }

    func test_ownedItems_areNotMarkedShared() {
        let sut = NotesDriveService(myNotes: [makeFile(id: "f1", name: "Mine.md")])

        XCTAssertEqual(sut.item(id: "f1")?.isShared, false)
    }
}

// MARK: - Search (issue #6)

@MainActor
final class NotesDriveServiceSearchTests: XCTestCase {

    private func item(_ id: String, _ name: String, _ type: NoteItem.ItemType = .file,
                      parent: String? = nil, trashed: Bool = false) -> NoteItem {
        NoteItem(id: id, name: name, type: type, parentID: parent,
                 size: type == .file ? 1 : nil, modifiedAt: Date(), isTrashed: trashed,
                 mimeType: type == .file ? NoteItem.markdownMIME : nil)
    }

    func test_search_myNotesFindsNotesInFoldersNeverOpened() {
        let sut = NotesDriveService(myNotes: [item("top", "Inbox.md")],
                                    indexed: [item("f", "Archive", .folder),
                                              item("deep", "Old inbox.md", parent: "f")])

        XCTAssertEqual(Set(sut.search("inbox", in: .myNotes).map(\.id)), ["top", "deep"])
    }

    func test_search_myNotesPrefersTheBrowserCacheOverTheIndex() {
        let sut = NotesDriveService(myNotes: [item("n", "Renamed.md")],
                                    indexed: [item("n", "Original.md")])

        XCTAssertEqual(sut.search("renamed", in: .myNotes).map(\.id), ["n"])
        XCTAssertTrue(sut.search("original", in: .myNotes).isEmpty)
    }

    func test_search_myNotesLeavesOutTrashedItems() {
        let sut = NotesDriveService(trash: [item("n", "Gone.md", trashed: true)],
                                    indexed: [item("n", "Gone.md")])

        XCTAssertTrue(sut.search("gone", in: .myNotes).isEmpty)
    }

    func test_search_trashingAFolderDropsItsIndexedContents() {
        let folder = item("f", "Old", .folder)
        let sut = NotesDriveService(myNotes: [folder],
                                    indexed: [folder,
                                              item("sub", "Sub", .folder, parent: "f"),
                                              item("n", "Old idea.md", parent: "sub")])

        sut.delete(itemID: "f")

        XCTAssertTrue(sut.search("old", in: .myNotes).isEmpty)
        XCTAssertTrue(sut.indexedNotes.isEmpty)
        XCTAssertTrue(sut.indexedFolders.isEmpty)
    }

    func test_search_withinAFolderSearchesItsSubtree() {
        let sut = NotesDriveService(indexed: [item("f", "Work", .folder),
                                              item("in", "Plan.md", parent: "f"),
                                              item("out", "Plan B.md")])

        XCTAssertEqual(sut.search("plan", in: .myNotes, within: "f").map(\.id), ["in"])
    }

    func test_search_sharedAndTrashFilterTheirOwnListings() {
        let sut = NotesDriveService(myNotes: [item("mine", "Recipe.md")],
                                    trash: [item("t", "Recipe old.md", trashed: true)],
                                    shared: [item("s", "Recipe from Sam.md")])

        XCTAssertEqual(sut.search("recipe", in: .shared).map(\.id), ["s"])
        XCTAssertEqual(sut.search("recipe", in: .trash).map(\.id), ["t"])
        XCTAssertTrue(sut.search("recipe", in: .tags).isEmpty)
    }

    func test_folderName_readsBrowserCacheThenIndex() {
        let sut = NotesDriveService(myNotes: [item("a", "Loaded", .folder)],
                                    indexed: [item("b", "Walked", .folder)])

        XCTAssertEqual(sut.folderName(id: "a"), "Loaded")
        XCTAssertEqual(sut.folderName(id: "b"), "Walked")
        XCTAssertNil(sut.folderName(id: nil))
        XCTAssertNil(sut.folderName(id: "missing"))
    }
}
