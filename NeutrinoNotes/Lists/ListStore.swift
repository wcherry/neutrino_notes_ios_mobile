import Foundation
import os.log

// MARK: - ListStore

/// The lists this phone knows of, and a copy of each, so that they open without a signal.
///
/// Laid out as `OfflineLists/<account>/index.json` and `<list id>.bin`. A copy is encrypted with the list's
/// own key, like the stored file, and that key is kept sealed. Names are as readable as they are on the server.
@MainActor
final class ListStore: ObservableObject {

    struct Entry: Codable, Identifiable, Hashable {
        let id: String
        var name: String
        var folderID: String?
        var modifiedAt: Date
        var isShared = false
        /// This account's copy of the key, and which of its keys opens it.
        var sealedKey: String?
        var keyVersion: Int?
        /// When the copy is from; nil when there is none.
        var copiedAt: Date?
        /// The copy has changes that were not sent yet.
        var isWaiting = false
    }

    @Published private(set) var entries: [Entry] = []

    private let root: URL
    private var account: String?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NeutrinoNotes", category: "ListStore")

    init(directory: URL? = nil) {
        root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfflineLists", isDirectory: true)
    }

    /// Shows the lists of `account`. Each has its own, so that nobody sees the last one's after signing in.
    func use(account: String?) {
        guard account != self.account else { return }
        self.account = account
        entries = []
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = directory
            try? url.setResourceValues(values)
            let index = directory.appendingPathComponent("index.json")
            if FileManager.default.fileExists(atPath: index.path) {
                entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: index))
            }
        } catch {
            logger.error("use: \(error, privacy: .public)")
        }
    }

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    var waiting: [Entry] { entries.filter(\.isWaiting) }

    /// Takes in what the server lists now. One it no longer has goes, unless it has something to send.
    func merge(_ listed: [Entry]) {
        let known = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        var merged = listed.map { new -> Entry in
            guard var entry = known[new.id] else { return new }
            entry.name = new.name
            entry.folderID = new.folderID
            entry.modifiedAt = new.modifiedAt
            entry.isShared = new.isShared
            return entry
        }
        let ids = Set(listed.map(\.id))
        for entry in entries where !ids.contains(entry.id) {
            if entry.isWaiting { merged.append(entry) } else { deleteCopy(entry.id) }
        }
        entries = merged
        saveIndex()
    }

    func update(_ id: String, _ change: (inout Entry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries[i]
        change(&entry)
        guard entry != entries[i] else { return }
        entries[i] = entry
        saveIndex()
    }

    func add(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        entries.append(entry)
        saveIndex()
    }

    func remove(_ id: String) {
        entries.removeAll { $0.id == id }
        deleteCopy(id)
        saveIndex()
    }

    // MARK: - Copies

    func copy(of id: String) -> Data? {
        directory.flatMap { try? Data(contentsOf: $0.appendingPathComponent("\(id).bin")) }
    }

    /// Puts `sealed` in place of the last copy.
    func keep(_ sealed: Data, of id: String, isWaiting: Bool) throws {
        guard let directory else { return }
        try sealed.write(to: directory.appendingPathComponent("\(id).bin"),
                         options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        update(id) {
            $0.isWaiting = isWaiting
            $0.copiedAt = Date()
        }
    }

    private func deleteCopy(_ id: String) {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id).bin"))
    }

    private var directory: URL? {
        account.map { root.appendingPathComponent($0, isDirectory: true) }
    }

    private func saveIndex() {
        guard let directory else { return }
        do {
            try JSONEncoder().encode(entries).write(to: directory.appendingPathComponent("index.json"), options: .atomic)
        } catch {
            logger.error("saveIndex: \(error, privacy: .public)")
        }
    }
}
