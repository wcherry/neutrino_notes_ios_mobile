import XCTest
import NeutrinoCrypto
@testable import NeutrinoNotes

/// A list open on two phones, against a stand-in for the file API and the relay. The merging itself is the
/// web's code, tested there; this is about running it here, with this app's encryption, storage and timers.
@MainActor
final class ListSessionTests: XCTestCase {

    // MARK: - Stand-ins

    /// One list, stored and relayed encrypted.
    @MainActor final class Server {
        let dek = DriveFileCrypto.newDEK()
        var body = Data()
        var version = 1
        var canEdit = true
        var updates: [[String: Any]] = []
        var sockets: [Socket] = []

        func receive(_ text: String, from socket: Socket) {
            let msg = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
            switch msg["t"] as? String {
            case "hello":
                let since = msg["since"] as! Int
                socket.isSynced = true
                socket.say(["t": "sync", "updates": updates.filter { $0["seq"] as! Int > since }, "head": updates.count])
            case "update":
                let update: [String: Any] = ["t": "update", "seq": updates.count + 1, "from": "someone", "data": msg["data"]!]
                updates.append(update)
                for other in sockets where other !== socket && other.isSynced { other.say(update) }
                socket.say(["t": "ack", "id": msg["id"]!, "seq": updates.count])
            case "awareness":
                let from = sockets.firstIndex { $0 === socket }!
                for other in sockets where other !== socket && other.isSynced {
                    other.say(["t": "awareness", "conn": from, "from": "u\(from)", "data": msg["data"]!])
                }
            default: break
            }
        }
    }

    @MainActor final class Socket: ListSocket {
        let server: Server
        let tell: (ListWebSocket.Event) -> Void
        var isSynced = false

        init(_ server: Server, tell: @escaping (ListWebSocket.Event) -> Void) {
            self.server = server
            self.tell = tell
            server.sockets.append(self)
            Task { @MainActor in tell(.open) }
        }
        func say(_ msg: [String: Any]) {
            let text = String(decoding: try! JSONSerialization.data(withJSONObject: msg), as: UTF8.self)
            Task { @MainActor in self.tell(.text(text)) }
        }
        func send(_ text: String) { server.receive(text, from: self) }
        func close() { isSynced = false }
    }

    @MainActor final class Phone: ListRemote {
        let server: Server
        let name: String
        let store: ListStore
        var hasSignal = true

        init(_ name: String, _ server: Server) {
            self.name = name
            self.server = server
            store = ListStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            store.use(account: name)
            store.add(.init(id: "f", name: "Shopping", modifiedAt: Date()))
        }

        func open(sync: Bool = false) -> ListSession {
            ListSession(id: "f", me: .init(id: name, name: "Name of \(name)"), store: store, remote: self, sync: sync,
                        openSocket: { [server] _, tell in Socket(server, tell: tell) })
        }

        private func reach() throws { if !hasSignal { throw URLError(.notConnectedToInternet) } }
        func lists() async throws -> [ListStore.Entry] { [] }
        func info(_ id: String) async throws -> ListInfo? {
            try reach()
            return ListInfo(name: "Shopping", contentVersion: server.version, yourRole: server.canEdit ? "owner" : "viewer", deletedAt: nil)
        }
        func key(_ id: String, isShared: Bool) async throws -> (sealed: String, keyVersion: Int)? { ("sealed", 1) }
        func body(_ id: String) async throws -> Data { try reach(); return server.body }
        func save(_ sealed: Data, to id: String, contentVersion: Int) async throws -> Int {
            try reach()
            guard contentVersion == server.version else { throw NoteContentError.serverError(statusCode: 409) }
            server.body = sealed
            server.version += 1
            return server.version
        }
        func socketRequest(path: String) async -> URLRequest? {
            XCTAssertEqual(path, "/api/v1/relay/f")
            return hasSignal ? URLRequest(url: URL(string: "wss://test")!) : nil
        }
        func unseal(_ sealed: String, keyVersion: Int) throws -> [UInt8] { server.dek }
    }

    private func wait(_ what: String, line: UInt = #line, _ until: () -> Bool) async {
        for _ in 0..<500 {
            if until() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out: \(what)", line: line)
    }
    private func names(_ session: ListSession) -> [String] { session.visible.map(\.name) }
    private func stored(_ server: Server) -> String { ListSession.text(of: server.body, dek: server.dek) ?? "" }

    // MARK: - Tests

    func testATickShowsOnTheOtherPhoneAndIsStoredEncrypted() async throws {
        let server = Server()
        let ann = Phone("ann", server).open(), bob = Phone("bob", server).open()
        await wait("both are live") { ann.state.live == .live && bob.state.live == .live && ann.state.saved == .saved && bob.state.saved == .saved }

        ann.edit(.add(name: "Milk \u{1F95B}"))
        await wait("the item arrives") { self.names(bob) == ["Milk \u{1F95B}"] }
        ann.edit(.complete(item: ann.visible[0].id, done: true))
        await wait("the tick arrives") { bob.visible[0].isDone }
        XCTAssertEqual(bob.visible[0].completedBy, ListPerson(userId: "ann", name: "Name of ann"))
        XCTAssertEqual(bob.state.peers.map(\.name), ["Name of ann"])

        await wait("it is stored") { ann.state.saved == .saved && self.stored(server).contains("completedAt") }
        XCTAssertNil(server.body.range(of: Data("Milk".utf8)))
        XCTAssertFalse(server.updates.contains { ($0["data"] as! String).contains(Data("Milk".utf8).base64EncodedString()) })
        ann.close()
        bob.close()
        await wait("both let go") { ann.isClosed && bob.isClosed }
    }

    func testChangesWithoutASignalAreKeptEncryptedAndSentLater() async throws {
        let server = Server()
        let phone = Phone("ann", server)
        var session = phone.open()
        await wait("live") { session.state.live == .live && session.state.saved == .saved }
        session.edit(.add(name: "Milk"))
        await wait("saved") { self.stored(server).contains("Milk") && session.state.saved == .saved }
        session.close()
        await wait("closed") { session.isClosed }
        XCTAssertFalse(phone.store.entry("f")!.isWaiting)

        phone.hasSignal = false
        session = phone.open()
        XCTAssertEqual(names(session), ["Milk"], "it opens at once, from the phone")
        session.edit(.add(name: "Eggs"))
        var isWaiting: Bool?
        session.onClosed = { isWaiting = $0 }
        session.close()
        await wait("closed") { isWaiting != nil }
        XCTAssertEqual(isWaiting, true)
        XCTAssertTrue(phone.store.entry("f")!.isWaiting)
        XCTAssertNil(phone.store.copy(of: "f")!.range(of: Data("Eggs".utf8)))

        let bob = Phone("bob", server).open()
        await wait("bob is live") { bob.state.live == .live }
        phone.hasSignal = true
        let sync = phone.open(sync: true)
        await wait("the sync ends") { sync.isClosed }
        await wait("bob has it") { self.names(bob) == ["Milk", "Eggs"] }
        XCTAssertTrue(stored(server).contains("Eggs"))
        XCTAssertFalse(phone.store.entry("f")!.isWaiting)
        bob.close()
    }

    func testAViewerChangesNothing() async throws {
        let server = Server()
        let ann = Phone("ann", server).open()
        await wait("live") { ann.state.live == .live && ann.state.saved == .saved }
        server.canEdit = false
        let bob = Phone("bob", server).open()
        await wait("bob is live") { bob.state.live == .live }
        XCTAssertFalse(bob.state.canEdit)
        bob.edit(.add(name: "No"))
        ann.edit(.add(name: "Yes"))
        await wait("the item arrives") { self.names(bob) == ["Yes"] }
    }

    func testAListWhoseKeyIsNotHereIsNotWrittenOver() async throws {
        let server = Server()
        server.body = try DriveFileCrypto.encryptNEB1(Data("{}".utf8), dek: DriveFileCrypto.newDEK())
        let before = server.body
        let phone = Phone("ann", server)
        let session = phone.open()
        await wait("it says so") { session.state.content == .locked }
        session.edit(.add(name: "x"))
        session.close()
        await wait("closed") { session.isClosed }
        XCTAssertEqual(server.body, before)
        XCTAssertNil(phone.store.copy(of: "f"))
    }

    func testEveryEditReachesTheEngine() async throws {
        let session = Phone("ann", Server()).open()
        await wait("ready") { session.state.canEdit }
        for name in ["a", "b", "c"] { session.edit(.add(name: name)) }
        let ids = session.visible.map(\.id)
        session.edit(.move(item: ids[2], before: ids[0]))
        XCTAssertEqual(names(session), ["c", "a", "b"])
        session.edit(.update(item: ids[0], fields: ["due": .text("2027-01-02"), "owner": .person(.init(userId: nil, name: "Zoe")), "description": .text("x")]))
        session.edit(.update(item: ids[0], fields: ["description": nil as ListFieldValue?]))
        let item = session.visible[1]
        XCTAssertEqual([item.due, item.owner?.name, item.description], ["2027-01-02", "Zoe", nil])
        session.edit(.settings(["type": "board", "icon": "\u{1F6D2}"]))
        XCTAssertEqual(session.list?.settings.type, .board)
        session.edit(.place(item: ids[1], column: "done", before: nil))
        XCTAssertTrue(session.list!.items.first { $0.id == ids[1] }!.isDone)
        session.edit(.settings(["icon": nil]))
        XCTAssertNil(session.list?.settings.icon)
        // Edits this close together would be undone together.
        try await Task.sleep(nanoseconds: 600_000_000)
        session.edit(.remove(item: ids[0]))
        XCTAssertEqual(session.list?.items.count, 2)
        session.edit(.undo)
        XCTAssertEqual(session.list?.items.count, 3)
        session.edit(.redo)
        XCTAssertEqual(session.list?.items.count, 2)
        XCTAssertNil(session.failure)
        session.close()
    }

    // MARK: - The store

    func testAnotherAccountSeesNothingAndAWaitingListStays() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ListStore(directory: directory)
        store.use(account: "ann")
        store.merge([.init(id: "a", name: "A", modifiedAt: Date()), .init(id: "b", name: "B", modifiedAt: Date())])
        try store.keep(Data([1]), of: "a", isWaiting: true)
        try store.keep(Data([2]), of: "b", isWaiting: false)
        store.use(account: "bob")
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertNil(store.copy(of: "a"))

        let again = ListStore(directory: directory)
        again.use(account: "ann")
        XCTAssertEqual(again.copy(of: "a"), Data([1]))
        again.merge([])
        XCTAssertEqual(again.entries.map(\.id), ["a"])
        XCTAssertNil(again.copy(of: "b"))
    }

    // MARK: - Due dates

    func testDueDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 15))!
        XCTAssertEqual(ListDue.label("2026-12-30", now: now, calendar: calendar), "Today")
        XCTAssertEqual(ListDue.label("2026-12-31", now: now, calendar: calendar), "Tomorrow")
        XCTAssertEqual(ListDue.label("2026-12-29", now: now, calendar: calendar), "Yesterday")
        XCTAssertTrue(ListDue.label("2027-02-03", now: now, calendar: calendar).contains("2027"))
        XCTAssertEqual(ListDue.text(for: ListDue.date("2027-02-03")!, withTime: false), "2027-02-03")
        let moment = "2027-02-03T14:30:00.000Z"
        XCTAssertEqual(ListDue.text(for: ListDue.date(moment)!, withTime: true), moment)
        var item = ListEntry(id: "1", name: "", due: "2026-12-29")
        XCTAssertTrue(ListDue.isOverdue(item, now: now, calendar: calendar))
        item.completedAt = moment
        XCTAssertFalse(ListDue.isOverdue(item, now: now, calendar: calendar))
    }
}
