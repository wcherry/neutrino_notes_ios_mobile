import Foundation
import os.log
import NeutrinoCore
import NeutrinoAuth

// MARK: - NotesDriveError

enum NotesDriveError: LocalizedError {
    case notAuthenticated
    case networkError(underlying: Error)
    case serverError(statusCode: Int)
    case decodingError(underlying: Error)

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:           return "You are not signed in."
        case .networkError:               return "A network error occurred. Please check your connection."
        case .serverError(let code):      return "Server error (\(code))."
        case .decodingError(let err):     return "Failed to read server response: \(err.localizedDescription)"
        }
    }
}

// MARK: - NotesDriveService

// Browses and organizes the Markdown documents stored in Neutrino Drive. Reuses the existing
// Drive folder/file/trash APIs — the Notes app has no backend of its own. Every listing passes
// `type=note`, so the server returns only Drive's note MIME type; folders come back unfiltered
// because a folder may hold notes whatever else is in it.
//
// There is no whole-drive `type=` listing any more — `type` always scopes to one folder (or the
// `/starred`, `/recent`, `/trash`, `/shared-with-me` views, which support it directly). A user's
// root folder has no id of its own; `currentUserId()` reads it from the access token's `sub`
// claim, mirroring `GET /api/v1/auth/me`.
@MainActor
final class NotesDriveService: ObservableObject {

    // MARK: - Published State

    /// My Notes items (hierarchical). Also used by MoveSheet for folder picker.
    @Published private(set) var allItems: [NoteItem] = []
    /// Items from GET /api/v1/drive/trash, filtered to folders and Markdown files.
    @Published private(set) var trashItems: [NoteItem] = []
    /// Epic 12: starred folders and notes from GET /api/v1/drive/starred, most recently
    /// starred first (the server orders by `starred_at` descending).
    @Published private(set) var starredItems: [NoteItem] = []
    /// Epic 12: most recently modified notes from GET /api/v1/drive/recent.
    @Published private(set) var recentItems: [NoteItem] = []
    /// Epic 22: folders and notes other people have shared with this account, from
    /// GET /api/v1/drive/shared-with-me. Every item here carries `isShared`.
    @Published private(set) var sharedItems: [NoteItem] = []

    @Published var isLoading = false
    @Published var error: String?

    // MARK: - Test Seeding

    #if DEBUG
    /// Seed state for unit tests — bypasses the network entirely.
    convenience init(myNotes: [NoteItem] = [], trash: [NoteItem] = [],
                     starred: [NoteItem] = [], recents: [NoteItem] = [],
                     shared: [NoteItem] = [], indexed: [NoteItem] = []) {
        self.init()
        self.indexedNotes = indexed.filter { $0.type == .file }
        self.indexedFolders = indexed.filter { $0.type == .folder }
        self.allItems = myNotes
        self.trashItems = trash
        self.starredItems = starred
        self.recentItems = recents
        self.sharedItems = shared
    }
    #endif

    // MARK: - Shared decoder

    private static let decoder: JSONDecoder = {
        let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NeutrinoNotes",
                            category: "NotesDriveService")
        return DriveDate.makeDecoder(convertFromSnakeCase: true) { raw in
            logger.error("date decode failed: unexpected value=\(raw, privacy: .public)")
        }
    }()

    // MARK: - Logging

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NeutrinoNotes",
                                category: "NotesDriveService")

    // MARK: - Configuration

    /// Set once at app launch by NeutrinoNotesApp so the service can refresh tokens before requests.
    weak var authService: AuthService?

    /// Set once at app launch. Metadata-only writes (rename, star) bump the server's `updatedAt`
    /// without changing a note's content, which SyncEngine would otherwise read as somebody else
    /// having edited the note — see `OfflineStore.rebasePendingEdit`.
    weak var offlineStore: OfflineStore?

    private var baseURL: String {
        UserDefaults.standard.string(forKey: AuthService.serverHostKey) ?? AuthService.defaultHost
    }

    // MARK: - Section Query

    func items(in section: NotesSection, parentID: String?) -> [NoteItem] {
        switch section {
        case .myNotes: return allItems.filter { $0.parentID == parentID }
        // Flat by necessity: someone else's folder can't be listed, so `parentID` is meaningless
        // here and every shared item sits at the top level (see loadSharedWithMe).
        case .shared:  return sharedItems
        // Tags browse tags, not items; TagsView owns that listing (see NotesSection.tags).
        case .tags, .lists: return []
        case .trash:   return trashItems
        }
    }

    /// Looks an item up wherever it currently lives. A note reached from Favorites, Recents or
    /// Shared was never part of a folder listing, so `allItems` alone would not find it.
    func item(id: String) -> NoteItem? {
        allItems.first(where: { $0.id == id })
            ?? starredItems.first(where: { $0.id == id })
            ?? recentItems.first(where: { $0.id == id })
            ?? sharedItems.first(where: { $0.id == id })
            ?? trashItems.first(where: { $0.id == id })
    }

    // MARK: - Single Item

    /// Fetches one note's metadata straight from the server.
    ///
    /// `item(id:)` reads the listings this session happens to have loaded, which is enough while
    /// the user is browsing. A Universal Link is not: it names a note that may sit in a folder
    /// nobody has opened, or one shared by another account, so there is no listing to read it out
    /// of.
    ///
    /// Throws `NotesDriveError.serverError(415)` for a file that is not a note — the app link
    /// vocabulary is per-app, so a `/open/note/…` link pointing at a spreadsheet is a malformed
    /// link rather than something to render badly.
    func fetchItem(id: String) async throws -> NoteItem {
        let file: APIFileResponse = try await get("/api/v1/drive/files/\(id)/metadata")
        guard NeutrinoAppLink.kind(forMIME: file.mimeType) == .note else {
            logger.error("fetchItem: \(id, privacy: .public) is \(file.mimeType, privacy: .public), not a note")
            throw NotesDriveError.serverError(statusCode: 415)
        }
        return NoteItem(file: file)
    }

    // MARK: - Load

    func loadSection(_ section: NotesSection, parentID: String?) async {
        logger.debug("loadSection: \(section.rawValue, privacy: .public) parentID=\(parentID ?? "root", privacy: .public)")
        isLoading = true
        error = nil
        do {
            switch section {
            case .myNotes:
                let response: APIFolderContentsResponse
                if let id = parentID {
                    response = try await get("/api/v1/drive/folders/\(id)?type=note")
                } else {
                    guard let rootId = currentUserId() else { throw NotesDriveError.notAuthenticated }
                    response = try await get("/api/v1/drive/folders/\(rootId)?type=note")
                }
                let folders = response.folders.map { NoteItem(folder: $0) }
                let files = response.files.map { NoteItem(file: $0) }
                logger.debug("loadSection myNotes: API returned \(response.folders.count) folders, \(response.files.count) notes: \(files.map { "\($0.name) [\($0.mimeType ?? "nil")]" }.joined(separator: ", "), privacy: .public)")
                // Replace cached items for this parent to avoid stale duplicates.
                allItems.removeAll { $0.parentID == parentID }
                allItems.append(contentsOf: folders)
                allItems.append(contentsOf: files)
                logger.debug("loadSection myNotes: displaying \(folders.count) folders, \(files.count) Markdown files")

            case .shared:
                let response: APISharedWithMeResponse = try await get("/api/v1/drive/shared-with-me?type=note")
                let folders = response.folders.map { NoteItem(sharedFolder: $0) }
                let files = response.files.map { NoteItem(sharedFile: $0) }
                sharedItems = folders + files
                logger.debug("loadSection shared: \(folders.count) folders, \(files.count) notes")

            case .tags, .lists:
                // Nothing to fetch here — TagsService and ListsService load theirs.
                break

            case .trash:
                let response: APITrashContentsResponse = try await get("/api/v1/drive/trash?type=note")
                let folders = response.folders.map { NoteItem(trashFolder: $0) }
                let files = response.files.map { NoteItem(trashFile: $0) }
                trashItems = folders + files
                logger.debug("loadSection trash: \(folders.count) folders, \(files.count) notes")
            }
        } catch {
            logger.error("loadSection \(section.rawValue, privacy: .public) failed: \(error, privacy: .public)")
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    // MARK: - Epic 12 Listings

    /// Loads the Favorites listing: every starred folder and note, most recently starred first.
    func loadStarred() async {
        logger.debug("loadStarred")
        isLoading = true
        error = nil
        do {
            let response: APIFolderContentsResponse = try await get("/api/v1/drive/starred?type=note")
            let folders = response.folders.map { NoteItem(folder: $0) }
            let files = response.files.map { NoteItem(file: $0) }
            starredItems = folders + files
            logger.debug("loadStarred: \(folders.count) folders, \(files.count) notes")
        } catch {
            logger.error("loadStarred failed: \(error, privacy: .public)")
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    /// Loads the Recents listing: the most recently modified notes, newest first. Trashed items
    /// and non-notes are excluded server-side, and `limit` counts notes rather than files of
    /// every type. Folders are never part of this view — the server returns files only — so
    /// Recents is a flat list of notes.
    func loadRecents(limit: Int = 50) async {
        logger.debug("loadRecents: limit=\(limit)")
        isLoading = true
        error = nil
        do {
            let response: APIFolderContentsResponse = try await get("/api/v1/drive/recent?type=note&limit=\(limit)")
            recentItems = response.files.map { NoteItem(file: $0) }
            logger.debug("loadRecents: \(self.recentItems.count) recent notes")
        } catch {
            logger.error("loadRecents failed: \(error, privacy: .public)")
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    // MARK: - Epic 20: Wiki-Link Index

    /// Every note this account owns, wherever it lives — the raw material for resolving a
    /// `[[title]]` on the device. Kept apart from `allItems`, which is a browser cache of the
    /// folders somebody actually opened.
    @Published private(set) var indexedNotes: [NoteItem] = []

    /// Every folder the walk below reached — what search needs to find a folder by name, and to
    /// tell which folder a note found by search lives in.
    @Published private(set) var indexedFolders: [NoteItem] = []

    /// True while `loadNoteIndex` is walking the drive, so search can say its results are still
    /// coming in rather than present a partial list as the whole answer.
    @Published private(set) var isLoadingNoteIndex = false

    /// When `indexedNotes` was last rebuilt, so opening five notes in a row doesn't walk the drive
    /// five times.
    private var noteIndexLoadedAt: Date?

    /// How long an index is considered fresh enough to reuse.
    private static let noteIndexTTL: TimeInterval = 60

    /// A ceiling on the walk below, so a pathological drive can't turn opening a note into
    /// hundreds of requests. Hitting it is logged rather than passed over in silence: the result
    /// is a partial index, and a link that quietly fails to resolve is exactly the failure this
    /// index exists to prevent.
    private static let noteIndexFolderBudget = 200

    /// Everything a `[[title]]` could name: the indexed notes, plus notes this session has seen
    /// through listings the index doesn't cover (Recents, Favorites, and notes other people
    /// shared, which are owned elsewhere and so are absent from the walk).
    var linkableNotes: [NoteItem] {
        var byID: [String: NoteItem] = [:]
        for note in indexedNotes + allItems + recentItems + starredItems + sharedItems
        where note.type == .file && !note.isTrashed {
            byID[note.id] = note
        }
        return Array(byID.values)
    }

    /// Rebuilds `indexedNotes` by walking the folder tree.
    ///
    /// There is no whole-drive listing to ask for any more: the backend's listing redesign
    /// (`136efe4`) folded the root into `/folders/{id}` and dropped the typed whole-drive route
    /// that used to answer this in one request. So the walk is the drive's own shape — one
    /// `GET /api/v1/drive/folders/{id}?type=note` per folder, which returns that folder's notes
    /// and its subfolders whatever those contain.
    ///
    /// Failures are swallowed on purpose. This feeds link rendering and an autocomplete menu; a
    /// folder that doesn't answer costs some links their highlight, which is not worth an error in
    /// front of somebody who is trying to write.
    func loadNoteIndex(force: Bool = false) async {
        if !force, let loadedAt = noteIndexLoadedAt, Date().timeIntervalSince(loadedAt) < Self.noteIndexTTL {
            return
        }
        guard let rootID = currentUserId() else { return }
        isLoadingNoteIndex = true
        defer { isLoadingNoteIndex = false }

        var notes: [NoteItem] = []
        var folders: [NoteItem] = []
        var pending: [String] = [rootID]
        var visited: Set<String> = [rootID]
        var requests = 0
        var truncated = false

        while !pending.isEmpty {
            guard requests < Self.noteIndexFolderBudget else {
                truncated = true
                break
            }
            let folderID = pending.removeFirst()
            requests += 1
            guard let response: APIFolderContentsResponse =
                    try? await get("/api/v1/drive/folders/\(folderID)?type=note") else { continue }

            notes.append(contentsOf: response.files.map { NoteItem(file: $0) })
            for folder in response.folders where visited.insert(folder.id).inserted {
                pending.append(folder.id)
                folders.append(NoteItem(folder: folder))
            }
        }

        if truncated {
            logger.error("loadNoteIndex: stopped at \(Self.noteIndexFolderBudget) folders — index is partial, \(pending.count) folder(s) unvisited")
        }
        indexedNotes = notes
        indexedFolders = folders
        noteIndexLoadedAt = Date()
        logger.debug("loadNoteIndex: \(notes.count) note(s) across \(requests) folder listing(s)")
    }

    /// Forces the next `loadNoteIndex` to do the walk — after a note is created, renamed, or
    /// trashed, since all three change what a `[[title]]` resolves to.
    func invalidateNoteIndex() {
        noteIndexLoadedAt = nil
    }

    // MARK: - Search

    /// The items of `section` whose names match `query`, best match first. See `NoteSearch`.
    ///
    /// My Notes searches the whole drive — the index walk plus whatever folders this session has
    /// opened — not just the folder on screen; `scopeFolderID` narrows it to one folder's subtree,
    /// which is what a search started inside a folder means. Shared and Trash are flat listings
    /// the server returns whole, so their search is a filter over them.
    ///
    /// `aliases` are other names a note answers to — its front-matter aliases (issue #22).
    func search(_ query: String, in section: NotesSection, within scopeFolderID: String? = nil,
                aliases: [String: [String]] = [:]) -> [NoteItem] {
        switch section {
        case .myNotes:
            let candidates = myNotesSearchCandidates()
            var parents: [String: String] = [:]
            for folder in candidates where folder.type == .folder {
                if let parentID = folder.parentID { parents[folder.id] = parentID }
            }
            return NoteSearch.results(for: query, in: candidates, within: scopeFolderID,
                                      parentOf: { parents[$0] }, aliases: aliases)
        case .shared:
            return NoteSearch.results(for: query, in: sharedItems, aliases: aliases)
        case .trash:
            return NoteSearch.results(for: query, in: trashItems, aliases: aliases)
        case .tags, .lists:
            return []
        }
    }

    /// Everything in My Notes this device knows of. The browser cache wins over the index where
    /// both hold an item, because it is the one rename, move and create write through to; items
    /// in the Trash are left out even if the index hasn't caught up with their trashing yet.
    private func myNotesSearchCandidates() -> [NoteItem] {
        var byID: [String: NoteItem] = [:]
        for item in indexedFolders + indexedNotes + allItems where !item.isTrashed {
            byID[item.id] = item
        }
        for item in trashItems { byID[item.id] = nil }
        return Array(byID.values)
    }

    /// The name of the folder an item found by search lives in, for its row's location label —
    /// `nil` for the root of My Notes and for folders this device hasn't seen.
    func folderName(id: String?) -> String? {
        guard let id else { return nil }
        return allItems.first(where: { $0.id == id && $0.type == .folder })?.name
            ?? indexedFolders.first(where: { $0.id == id })?.name
    }

    /// Takes a trashed item — and, for a folder, everything the index holds beneath it — out of the
    /// index, so search stops offering it before the next walk.
    private func removeFromNoteIndex(_ itemID: String) {
        var doomed: Set<String> = [itemID]
        var grew = true
        while grew {
            let children = (indexedFolders + indexedNotes)
                .filter { $0.parentID.map(doomed.contains) == true && !doomed.contains($0.id) }
            grew = !children.isEmpty
            doomed.formUnion(children.map(\.id))
        }
        indexedFolders.removeAll { doomed.contains($0.id) }
        indexedNotes.removeAll { doomed.contains($0.id) }
    }

    // MARK: - Mutations (fire-and-forget, optimistic)

    /// Stars or unstars an item — the Favorites model, shared with the web app, which stores the
    /// flag on the Drive file/folder itself rather than in a list of its own.
    func setStarred(itemID: String, isStarred: Bool) {
        guard var item = item(id: itemID) else { return }
        let previousModifiedAt = item.modifiedAt
        logger.debug("setStarred: id=\(itemID, privacy: .public) isStarred=\(isStarred)")
        item.isStarred = isStarred
        applyStarred(item)
        Task {
            do {
                let updatedAt: Date
                if item.type == .folder {
                    let body = APIUpdateFolderRequest(name: nil, isStarred: isStarred)
                    let folder: APIFolderResponse = try await patch("/api/v1/drive/folders/\(itemID)", body: body)
                    updatedAt = folder.updatedAt
                } else {
                    let body = APIUpdateFileRequest(name: nil, isStarred: isStarred)
                    let file: APIFileResponse = try await patch("/api/v1/drive/files/\(itemID)", body: body)
                    updatedAt = file.updatedAt
                }
                // Starring touches `updated_at`; keep the offline cache's idea of the server
                // version in step so a metadata bump isn't mistaken for a remote content edit.
                offlineStore?.rebasePendingEdit(id: itemID,
                                                previousModifiedAt: previousModifiedAt,
                                                serverModifiedAt: updatedAt)
                logger.debug("setStarred succeeded: id=\(itemID, privacy: .public)")
            } catch {
                logger.error("setStarred failed: id=\(itemID, privacy: .public) error=\(error, privacy: .public)")
                item.isStarred = !isStarred
                applyStarred(item)
                self.error = error.localizedDescription
            }
        }
    }

    /// Writes an item's star flag through every collection that holds it, and adds it to (or drops
    /// it from) the Favorites listing so that list stays correct without a refetch.
    private func applyStarred(_ item: NoteItem) {
        for idx in allItems.indices where allItems[idx].id == item.id {
            allItems[idx].isStarred = item.isStarred
        }
        for idx in recentItems.indices where recentItems[idx].id == item.id {
            recentItems[idx].isStarred = item.isStarred
        }
        if item.isStarred {
            if let idx = starredItems.firstIndex(where: { $0.id == item.id }) {
                starredItems[idx] = item
            } else {
                // Most recently starred first, matching the server's `starred_at DESC` ordering.
                starredItems.insert(item, at: 0)
            }
        } else {
            starredItems.removeAll { $0.id == item.id }
        }
    }

    func createFolder(name: String, parentID: String?) {
        logger.debug("createFolder: name=\(name, privacy: .public) parentID=\(parentID ?? "root", privacy: .public)")
        let placeholder = NoteItem(
            id: UUID().uuidString, name: name, type: .folder,
            parentID: parentID, size: nil, modifiedAt: Date(),
            isTrashed: false, mimeType: nil
        )
        allItems.append(placeholder)
        Task {
            do {
                let body = APICreateFolderRequest(name: name, parentId: parentID)
                let created: APIFolderResponse = try await post("/api/v1/drive/folders", body: body)
                // Replace placeholder with server-assigned ID.
                if let idx = allItems.firstIndex(where: { $0.id == placeholder.id }) {
                    allItems[idx] = NoteItem(folder: created)
                }
                logger.debug("createFolder succeeded: id=\(created.id, privacy: .public)")
            } catch {
                logger.error("createFolder failed: name=\(name, privacy: .public) error=\(error, privacy: .public)")
                allItems.removeAll { $0.id == placeholder.id }
                self.error = error.localizedDescription
            }
        }
    }

    func rename(itemID: String, to newName: String) {
        guard let idx = index(of: itemID) else { return }
        let old = allItems[idx].name
        let isFolder = allItems[idx].type == .folder
        let previousModifiedAt = allItems[idx].modifiedAt
        logger.debug("rename: id=\(itemID, privacy: .public) from=\(old, privacy: .public) to=\(newName, privacy: .public)")
        allItems[idx].name = newName
        allItems[idx].modifiedAt = Date()
        // A note's name *is* its wiki-link title, so a rename silently changes which `[[links]]`
        // resolve — the index has to be rebuilt rather than aged out.
        invalidateNoteIndex()
        Task {
            do {
                let updatedAt: Date
                if isFolder {
                    let body = APIUpdateFolderRequest(name: newName, isStarred: nil)
                    let folder: APIFolderResponse = try await patch("/api/v1/drive/folders/\(itemID)", body: body)
                    updatedAt = folder.updatedAt
                } else {
                    let body = APIUpdateFileRequest(name: newName, isStarred: nil)
                    let file: APIFileResponse = try await patch("/api/v1/drive/files/\(itemID)", body: body)
                    updatedAt = file.updatedAt
                }
                // A rename bumps `updated_at` without touching the note's content — same hazard
                // for a pending offline edit as starring does. See setStarred.
                offlineStore?.rebasePendingEdit(id: itemID,
                                                previousModifiedAt: previousModifiedAt,
                                                serverModifiedAt: updatedAt)
                logger.debug("rename succeeded: id=\(itemID, privacy: .public)")
            } catch {
                logger.error("rename failed: id=\(itemID, privacy: .public) error=\(error, privacy: .public)")
                if let i = index(of: itemID) { allItems[i].name = old }
                self.error = error.localizedDescription
            }
        }
    }

    /// Moves the item to Trash (first call) or permanently deletes it (if already trashed).
    func delete(itemID: String) {
        // Trashing or deleting a note takes its title out of circulation: links to it stop
        // resolving, here and server-side.
        invalidateNoteIndex()
        if let idx = trashItems.firstIndex(where: { $0.id == itemID }) {
            let item = trashItems.remove(at: idx)
            logger.debug("delete (permanent): id=\(itemID, privacy: .public) name=\(item.name, privacy: .public)")
            Task {
                do {
                    if item.type == .folder {
                        try await deleteRequest("/api/v1/drive/trash/folders/\(itemID)")
                    } else {
                        try await deleteRequest("/api/v1/drive/trash/files/\(itemID)")
                    }
                    logger.debug("delete (permanent) succeeded: id=\(itemID, privacy: .public)")
                } catch {
                    logger.error("delete (permanent) failed: id=\(itemID, privacy: .public) error=\(error, privacy: .public)")
                    trashItems.append(item)
                    self.error = error.localizedDescription
                }
            }
        } else if let idx = index(of: itemID) {
            let item = allItems.remove(at: idx)
            removeFromNoteIndex(itemID)
            logger.debug("delete (trash): id=\(itemID, privacy: .public) name=\(item.name, privacy: .public)")
            trashItems.append(NoteItem(
                id: item.id, name: item.name, type: item.type,
                parentID: item.parentID, size: item.size, modifiedAt: Date(),
                isTrashed: true, mimeType: item.mimeType, isStarred: item.isStarred
            ))
            // Trashed items are excluded from both server-side views; drop them here too rather
            // than leave a Favorites or Recents row that opens a deleted note.
            starredItems.removeAll { $0.id == itemID }
            recentItems.removeAll { $0.id == itemID }
            Task {
                do {
                    if item.type == .folder {
                        let body = APIBulkTrashRequest(fileIds: [], folderIds: [itemID])
                        let _: APIBulkResult = try await post("/api/v1/drive/bulk/trash", body: body)
                    } else {
                        let body = APIBulkTrashRequest(fileIds: [itemID], folderIds: [])
                        let _: APIBulkResult = try await post("/api/v1/drive/bulk/trash", body: body)
                    }
                    logger.debug("delete (trash) succeeded: id=\(itemID, privacy: .public)")
                } catch {
                    logger.error("delete (trash) failed: id=\(itemID, privacy: .public) error=\(error, privacy: .public)")
                    trashItems.removeAll { $0.id == itemID }
                    allItems.append(item)
                    if item.isStarred { applyStarred(item) }
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func move(itemID: String, to newParentID: String?) {
        guard let idx = index(of: itemID) else { return }
        guard !isDescendant(potentialChildID: newParentID ?? "", ofFolderID: itemID) else { return }
        let oldParent = allItems[idx].parentID
        logger.debug("move: id=\(itemID, privacy: .public) to=\(newParentID ?? "root", privacy: .public)")
        allItems[idx].parentID = newParentID
        let item = allItems[idx]
        Task {
            do {
                let body = item.type == .folder
                    ? APIBulkMoveRequest(fileIds: [], folderIds: [itemID], targetFolderId: newParentID)
                    : APIBulkMoveRequest(fileIds: [itemID], folderIds: [], targetFolderId: newParentID)
                let _: APIBulkResult = try await post("/api/v1/drive/bulk/move", body: body)
                logger.debug("move succeeded: id=\(itemID, privacy: .public)")
            } catch {
                logger.error("move failed: id=\(itemID, privacy: .public) error=\(error, privacy: .public)")
                if let i = index(of: itemID) { allItems[i].parentID = oldParent }
                self.error = error.localizedDescription
            }
        }
    }

    func restore(itemID: String) {
        guard let idx = trashItems.firstIndex(where: { $0.id == itemID }) else { return }
        var item = trashItems.remove(at: idx)
        logger.debug("restore: id=\(itemID, privacy: .public) name=\(item.name, privacy: .public)")
        item.isTrashed = false
        allItems.append(item)
        // A restored folder brings back whatever it held, which only another walk can find.
        invalidateNoteIndex()
        // A restored item keeps whatever star it had when it was trashed, so Favorites gets it back.
        if item.isStarred { applyStarred(item) }
        Task {
            do {
                if item.type == .folder {
                    try await post("/api/v1/drive/trash/folders/\(itemID)/restore")
                } else {
                    try await post("/api/v1/drive/trash/files/\(itemID)/restore")
                }
                logger.debug("restore succeeded: id=\(itemID, privacy: .public)")
            } catch {
                logger.error("restore failed: id=\(itemID, privacy: .public) error=\(error, privacy: .public)")
                allItems.removeAll { $0.id == itemID }
                starredItems.removeAll { $0.id == itemID }
                trashItems.append(item)
                self.error = error.localizedDescription
            }
        }
    }

    func emptyTrash() {
        logger.debug("emptyTrash: removing \(self.trashItems.count) items")
        let snapshot = trashItems
        trashItems = []
        Task {
            do {
                let _: APIBulkResult = try await deleteRequest("/api/v1/drive/trash")
                logger.debug("emptyTrash succeeded")
            } catch {
                logger.error("emptyTrash failed: \(error, privacy: .public)")
                trashItems = snapshot
                self.error = error.localizedDescription
            }
        }
    }

    /// Called by NoteContentService after successfully creating a note's content, to reflect
    /// the new file in allItems.
    func noteWasCreated(_ item: NoteItem) {
        allItems.append(item)
        // The new note is immediately linkable by name, so don't wait out the index's TTL.
        indexedNotes.append(item)
        logger.debug("noteWasCreated: id=\(item.id, privacy: .public) name=\(item.name, privacy: .public)")
    }

    /// Called by the editor after a successful autosave, to keep the browser's size/date in sync.
    func noteContentWasSaved(itemID: String, size: Int64, modifiedAt: Date) {
        if let idx = index(of: itemID) {
            allItems[idx].size = size
            allItems[idx].modifiedAt = modifiedAt
        }
        // Keep the Epic 12 listings honest about a note the user just edited — Recents is ordered
        // by exactly this timestamp.
        for idx in recentItems.indices where recentItems[idx].id == itemID {
            recentItems[idx].size = size
            recentItems[idx].modifiedAt = modifiedAt
        }
        for idx in starredItems.indices where starredItems[idx].id == itemID {
            starredItems[idx].size = size
            starredItems[idx].modifiedAt = modifiedAt
        }
    }

    // MARK: - Ancestry Check

    func isDescendant(potentialChildID: String, ofFolderID folderID: String) -> Bool {
        var currentID: String? = potentialChildID
        while let id = currentID {
            if id == folderID { return true }
            currentID = allItems.first(where: { $0.id == id })?.parentID
        }
        return false
    }

    // MARK: - Private Helpers

    private func index(of itemID: String) -> Int? {
        allItems.firstIndex(where: { $0.id == itemID })
    }

    /// The signed-in user's id, read from the access token's `sub` claim rather than an extra
    /// round trip to `/api/v1/auth/me` — a user's root folder id *is* their user id (see
    /// `GET /api/v1/drive/folders/{id}`), so this is enough to address the drive root. Not a
    /// verification of the token — the server still does that on every request.
    private func currentUserId() -> String? {
        guard let token = KeychainService.load(forKey: AuthService.accessTokenKey) else { return nil }
        let segments = token.split(separator: ".")
        guard segments.count > 1 else { return nil }
        var payload = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONDecoder().decode(JWTClaims.self, from: data) else { return nil }
        return claims.sub
    }

    // MARK: - HTTP

    /// Builds a URLRequest without an Authorization header; `perform` injects it after refresh.
    private func request(method: String, path: String, body: (any Encodable)? = nil) throws -> URLRequest {
        guard let url = URL(string: baseURL + path) else {
            throw NotesDriveError.serverError(statusCode: 0)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        return req
    }

    @discardableResult
    private func get<T: Decodable>(_ path: String) async throws -> T {
        let req = try request(method: "GET", path: path)
        return try await perform(req)
    }

    @discardableResult
    private func post<T: Decodable>(_ path: String, body: (any Encodable)? = nil) async throws -> T {
        let req = try request(method: "POST", path: path, body: body)
        return try await perform(req)
    }

    private func post(_ path: String) async throws {
        let req = try request(method: "POST", path: path)
        try await performVoid(req)
    }

    @discardableResult
    private func patch<T: Decodable>(_ path: String, body: some Encodable) async throws -> T {
        let req = try request(method: "PATCH", path: path, body: body)
        return try await perform(req)
    }

    @discardableResult
    private func deleteRequest<T: Decodable>(_ path: String) async throws -> T {
        let req = try request(method: "DELETE", path: path)
        return try await perform(req)
    }

    private func deleteRequest(_ path: String) async throws {
        let req = try request(method: "DELETE", path: path)
        try await performVoid(req)
    }

    /// Refreshes the token if needed, injects it, executes the request, and decodes the response.
    private func perform<T: Decodable>(_ req: URLRequest) async throws -> T {
        let req = try await authorized(req)
        logger.debug("--> \(req.httpMethod ?? "?", privacy: .public) \(req.url?.absoluteString ?? "?", privacy: .public)")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req, retry: .default)
        } catch {
            logger.error("network error: \(req.url?.absoluteString ?? "?", privacy: .public) \(error, privacy: .public)")
            throw NotesDriveError.networkError(underlying: error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw NotesDriveError.serverError(statusCode: 0)
        }
        let rawBody = String(data: data, encoding: .utf8) ?? "(binary, \(data.count) bytes)"
        logger.debug("<-- \(http.statusCode) \(req.url?.absoluteString ?? "?", privacy: .public) body=\(rawBody, privacy: .public)")
        guard (200...299).contains(http.statusCode) else {
            logger.error("server error \(http.statusCode) \(req.url?.absoluteString ?? "?", privacy: .public): \(rawBody, privacy: .public)")
            throw NotesDriveError.serverError(statusCode: http.statusCode)
        }
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            logger.error("decode error \(req.url?.absoluteString ?? "?", privacy: .public): \(error, privacy: .public) body=\(rawBody, privacy: .public)")
            throw NotesDriveError.decodingError(underlying: error)
        }
    }

    /// Same as `perform` but for endpoints that return no body.
    private func performVoid(_ req: URLRequest) async throws {
        let req = try await authorized(req)
        logger.debug("--> \(req.httpMethod ?? "?", privacy: .public) \(req.url?.path ?? "?", privacy: .public)")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req, retry: .default)
        } catch {
            logger.error("network error: \(req.url?.path ?? "?", privacy: .public) \(error, privacy: .public)")
            throw NotesDriveError.networkError(underlying: error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw NotesDriveError.serverError(statusCode: 0)
        }
        logger.debug("<-- \(http.statusCode) \(req.url?.path ?? "?", privacy: .public)")
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "(binary)"
            logger.error("server error \(http.statusCode) \(req.url?.path ?? "?", privacy: .public): \(body, privacy: .public)")
            throw NotesDriveError.serverError(statusCode: http.statusCode)
        }
    }

    /// Calls `refreshTokenIfNeeded`, then injects the fresh Bearer token into the request.
    private func authorized(_ req: URLRequest) async throws -> URLRequest {
        await authService?.refreshTokenIfNeeded()
        guard let token = KeychainService.load(forKey: AuthService.accessTokenKey) else {
            logger.error("authorized: no access token in keychain — user must re-login")
            throw NotesDriveError.notAuthenticated
        }
        var req = req
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return req
    }
}

// MARK: - NoteItem convenience initialisers

private extension NoteItem {
    init(folder: APIFolderResponse) {
        self.init(
            id: folder.id,
            name: folder.name,
            type: .folder,
            parentID: folder.parentId,
            size: nil,
            modifiedAt: folder.updatedAt,
            isTrashed: false,
            mimeType: nil,
            isStarred: folder.isStarred
        )
    }

    init(file: APIFileResponse) {
        self.init(
            id: file.id,
            name: file.name,
            type: .file,
            parentID: file.folderId,
            size: file.sizeBytes,
            modifiedAt: file.updatedAt,
            isTrashed: false,
            mimeType: file.mimeType,
            isStarred: file.isStarred
        )
    }

    /// A folder somebody else owns. `parentID` is deliberately dropped: it names a folder in the
    /// owner's drive, which this account cannot list, and leaving it in would make the item look
    /// like a child of a folder that isn't there.
    ///
    /// The star flag is dropped too. `is_starred` is a single column on the row, so it is the
    /// *owner's* star; showing it here would put a Favorites badge on somebody else's note that
    /// this account never set and cannot clear (the PATCH is owner-scoped).
    init(sharedFolder: APIFolderResponse) {
        self.init(
            id: sharedFolder.id,
            name: sharedFolder.name,
            type: .folder,
            parentID: nil,
            size: nil,
            modifiedAt: sharedFolder.updatedAt,
            isTrashed: false,
            mimeType: nil,
            isStarred: false,
            isShared: true
        )
    }

    /// A note somebody else owns. `parentID` is kept — it is the owner's folder id, which this
    /// account can't list but which `/files/{id}/info` and the content endpoints don't need.
    /// The star flag is dropped for the same reason as `init(sharedFolder:)`.
    init(sharedFile: APIFileResponse) {
        self.init(
            id: sharedFile.id,
            name: sharedFile.name,
            type: .file,
            parentID: sharedFile.folderId,
            size: sharedFile.sizeBytes,
            modifiedAt: sharedFile.updatedAt,
            isTrashed: false,
            mimeType: sharedFile.mimeType,
            isStarred: false,
            isShared: true
        )
    }

    init(trashFolder: APITrashFolderItem) {
        self.init(
            id: trashFolder.id,
            name: trashFolder.name,
            type: .folder,
            parentID: nil,
            size: nil,
            modifiedAt: trashFolder.deletedAt,
            isTrashed: true,
            mimeType: nil
        )
    }

    init(trashFile: APITrashFileItem) {
        self.init(
            id: trashFile.id,
            name: trashFile.name,
            type: .file,
            parentID: nil,
            size: trashFile.sizeBytes,
            modifiedAt: trashFile.deletedAt,
            isTrashed: true,
            mimeType: trashFile.mimeType
        )
    }
}

// MARK: - API Response / Request Models

private struct APIFolderContentsResponse: Decodable {
    let files: [APIFileResponse]
    let folders: [APIFolderResponse]
}

/// The subset of a JWT's claims `currentUserId()` needs.
private struct JWTClaims: Decodable {
    let sub: String
}

private struct APIFolderResponse: Decodable {
    let id: String
    let name: String
    let parentId: String?
    let updatedAt: Date
    let isStarred: Bool
}

private struct APIFileResponse: Decodable {
    let id: String
    let name: String
    let folderId: String?
    let sizeBytes: Int64
    let mimeType: String
    let updatedAt: Date
    let isStarred: Bool
}

/// `GET /api/v1/drive/shared-with-me` — the same file and folder shapes as a folder listing, but
/// flat and owned by other people.
private struct APISharedWithMeResponse: Decodable {
    let files: [APIFileResponse]
    let folders: [APIFolderResponse]
}

private struct APITrashContentsResponse: Decodable {
    let files: [APITrashFileItem]
    let folders: [APITrashFolderItem]
}

private struct APITrashFileItem: Decodable {
    let id: String
    let name: String
    let mimeType: String
    let sizeBytes: Int64
    let deletedAt: Date
}

private struct APITrashFolderItem: Decodable {
    let id: String
    let name: String
    let deletedAt: Date
}

private struct APICreateFolderRequest: Encodable {
    let name: String
    let parentId: String?
}

private struct APIUpdateFolderRequest: Encodable {
    let name: String?
    let isStarred: Bool?
}

private struct APIUpdateFileRequest: Encodable {
    let name: String?
    let isStarred: Bool?
}

private struct APIBulkTrashRequest: Encodable {
    let fileIds: [String]
    let folderIds: [String]
}

private struct APIBulkMoveRequest: Encodable {
    let fileIds: [String]
    let folderIds: [String]
    let targetFolderId: String?
}

private struct APIBulkResult: Decodable {
    let affected: Int
}
