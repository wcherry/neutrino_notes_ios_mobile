import Foundation
import NeutrinoCrypto
import os.log

// MARK: - ListSession

/// One open list: carries out what ``ListEngine`` asks for, and tells it what came of that.
@MainActor
final class ListSession: ObservableObject {

    let id: String

    @Published private(set) var list: NeutrinoList?
    /// The items to show, in order.
    @Published private(set) var visible: [ListEntry] = []
    @Published private(set) var state = ListState()
    @Published var notice: String?
    /// The engine failed, which nothing here can put right.
    @Published private(set) var failure: String?

    /// Called once, when the engine has let go: whether something still waits to be sent.
    var onClosed: ((_ isWaiting: Bool) -> Void)?
    private(set) var isClosed = false

    private let store: ListStore
    private let remote: any ListRemote
    private let openSocket: (URLRequest, @escaping (ListWebSocket.Event) -> Void) -> any ListSocket
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NeutrinoNotes", category: "ListSession")

    /// The list's key, once it is known. The engine seals and opens with it through `Keyhole`.
    private final class Keyhole { var dek: [UInt8]? }
    private let keyhole = Keyhole()
    private var engine: ListEngine?
    private var sockets: [Int: any ListSocket] = [:]
    /// Those the engine still wants: it can give up on one while its connection is being made.
    private var wanted: Set<Int> = []
    private var timers: [Int: Task<Void, Never>] = [:]
    private var queue: [ListEvent] = []
    private var isRunning = false

    init(id: String, me: ListEngine.Me, store: ListStore, remote: any ListRemote, sync: Bool = false,
         openSocket: ((URLRequest, @escaping (ListWebSocket.Event) -> Void) -> any ListSocket)? = nil) {
        self.id = id
        self.store = store
        self.remote = remote
        self.openSocket = openSocket ?? { ListWebSocket($0, tell: $1) }
        do {
            let keyhole = keyhole
            let engine = try ListEngine(host: .init(
                seal: { text in
                    guard let dek = keyhole.dek, let plain = Data(base64Encoded: text) else { return "" }
                    return (try? DriveFileCrypto.encryptNEB1(plain, dek: dek))?.base64EncodedString() ?? ""
                },
                open: { text in
                    guard let dek = keyhole.dek, let sealed = Data(base64Encoded: text) else { return "" }
                    return (try? DriveFileCrypto.decrypt(sealed, dek: dek))?.base64EncodedString() ?? ""
                }))
            self.engine = engine
            isRunning = true
            carryOut(try engine.start(id: id, me: me, local: localCopy(), sync: sync))
            isRunning = false
            pump()
        } catch {
            fail(error)
        }
    }

    func edit(_ edit: ListEdit) { tell(.edit(edit)) }

    func tell(_ event: ListEvent) {
        guard engine != nil else { return }
        queue.append(event)
        pump()
    }

    /// Stores everything and lets go. The list is this session's until ``onClosed``.
    func close() { tell(.close) }

    // MARK: - The engine

    private func pump() {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        while let engine, !queue.isEmpty {
            do { carryOut(try engine.handle(queue.removeFirst())) }
            catch { fail(error) }
        }
    }

    private func carryOut(_ commands: [ListCommand]) {
        for command in commands {
            switch command {
            case let .list(list, visible):
                let items = Dictionary(list.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                self.list = list
                self.visible = visible.compactMap { items[$0] }
            case .state(let state):
                self.state = state
            case .load:
                Task { tell(await load()) }
            case let .save(body, contentVersion):
                Task { tell(await save(body, contentVersion: contentVersion)) }
            case let .keep(body, dirty):
                keep(body, isWaiting: dirty)
            case let .connect(socket, path):
                wanted.insert(socket)
                Task { await connect(socket, path: path) }
            case let .send(socket, text):
                sockets[socket]?.send(text)
            case .disconnect(let socket):
                wanted.remove(socket)
                sockets.removeValue(forKey: socket)?.close()
            case let .timer(id, ms):
                timers[id] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.timers[id] = nil
                    self.tell(.timer(id))
                }
            case .cancelTimer(let id):
                timers.removeValue(forKey: id)?.cancel()
            case .notice(let text):
                notice = text
            case .closed(let dirty):
                end(isWaiting: dirty)
            case .unknown:
                break
            }
        }
    }

    private func fail(_ error: Error) {
        logger.error("\(String(describing: error), privacy: .public)")
        failure = "This list couldn\u{2019}t be opened."
        end(isWaiting: store.entry(id)?.isWaiting ?? false)
    }

    private func end(isWaiting: Bool) {
        guard !isClosed else { return }
        isClosed = true
        engine = nil
        queue = []
        timers.values.forEach { $0.cancel() }
        timers = [:]
        sockets.values.forEach { $0.close() }
        sockets = [:]
        onClosed?(isWaiting)
    }

    // MARK: - What it asks for

    private func localCopy() -> ListEngine.Local? {
        guard let entry = store.entry(id), let sealed = entry.sealedKey, let copy = store.copy(of: id) else { return nil }
        guard let dek = try? remote.unseal(sealed, keyVersion: entry.keyVersion ?? 1),
              let body = Self.text(of: copy, dek: dek) else {
            logger.error("the copy of \(self.id, privacy: .public) can't be opened")
            return nil
        }
        keyhole.dek = dek
        return .init(body: body, dirty: entry.isWaiting)
    }

    private func load() async -> ListEvent {
        do {
            // The version before the content: see the engine's README.
            guard let info = try await remote.info(id) else { return .loadFailed(.gone) }
            guard let key = try await remote.key(id, isShared: info.isShared) else { return .loadFailed(.locked) }
            let dek: [UInt8]
            do { dek = try remote.unseal(key.sealed, keyVersion: key.keyVersion) } catch { return .loadFailed(.locked) }
            let stored = try await remote.body(id)
            guard let body = Self.text(of: stored, dek: dek) else { return .loadFailed(.locked) }
            keyhole.dek = dek
            store.update(id) {
                $0.name = info.name
                $0.isShared = info.isShared
                $0.sealedKey = key.sealed
                $0.keyVersion = key.keyVersion
            }
            return .loaded(contentVersion: info.contentVersion, canEdit: info.canEdit, body: body)
        } catch {
            logger.debug("load: \(error, privacy: .public)")
            return .loadFailed(.offline)
        }
    }

    private func save(_ body: String, contentVersion: Int) async -> ListEvent {
        guard let dek = keyhole.dek, let sealed = try? DriveFileCrypto.encryptNEB1(Data(body.utf8), dek: dek) else {
            return .saveFailed(.offline)
        }
        do {
            let version = try await remote.save(sealed, to: id, contentVersion: contentVersion)
            store.update(id) { $0.modifiedAt = Date() }
            return .saved(contentVersion: version)
        } catch NoteContentError.serverError(let status) {
            switch status {
            case 403: return .saveFailed(.forbidden)
            case 404: return .saveFailed(.gone)
            case 409: return .saveFailed(.conflict)
            default: return .saveFailed(.offline)
            }
        } catch {
            return .saveFailed(.offline)
        }
    }

    private func keep(_ body: String, isWaiting: Bool) {
        guard let dek = keyhole.dek else { return }
        do {
            try store.keep(DriveFileCrypto.encryptNEB1(Data(body.utf8), dek: dek), of: id, isWaiting: isWaiting)
        } catch {
            logger.error("keep: \(error, privacy: .public)")
            notice = "This phone couldn\u{2019}t store the list."
        }
    }

    private func connect(_ socket: Int, path: String) async {
        guard let request = await remote.socketRequest(path: path) else {
            return tell(.socketClosed(socket, code: 1006, reason: ""))
        }
        guard !isClosed, wanted.contains(socket) else { return }
        sockets[socket] = openSocket(request) { [weak self] event in
            switch event {
            case .open: self?.tell(.socketOpen(socket))
            case .text(let text): self?.tell(.socketText(socket, text))
            case let .closed(code, reason):
                self?.sockets[socket] = nil
                self?.wanted.remove(socket)
                self?.tell(.socketClosed(socket, code: code, reason: reason))
            }
        }
    }

    /// The decrypted file. Nothing is an empty new list, and a list from before encryption is read as it is.
    static func text(of stored: Data, dek: [UInt8]) -> String? {
        if stored.isEmpty { return "" }
        if let plain = try? DriveFileCrypto.decrypt(stored, dek: dek) { return String(data: plain, encoding: .utf8) }
        return stored.first == UInt8(ascii: "{") ? String(data: stored, encoding: .utf8) : nil
    }
}
