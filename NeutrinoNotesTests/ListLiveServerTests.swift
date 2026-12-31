import XCTest
import NeutrinoAuth
import NeutrinoCore
@testable import NeutrinoNotes

/// The app's own networking against a real server, with a browser on the same list. Skipped unless
/// `TEST_RUNNER_LIST_LIVE` holds `{"host", "token", "id", "dek"}`; the browser adds "Milk from the web" first,
/// and "Tea from the web" once it has "Eggs from the phone".
@MainActor
final class ListLiveServerTests: XCTestCase {

    private struct Live: Decodable { let host, token, id, dek: String }

    /// The real one, but with the list's key given: the test has no keyring.
    private final class Remote: ListRemote {
        let content: NoteContentService
        let live: Live
        var hasSignal = true
        init(_ content: NoteContentService, _ live: Live) { self.content = content; self.live = live }
        private func reach() throws { if !hasSignal { throw URLError(.notConnectedToInternet) } }
        func lists() async throws -> [ListStore.Entry] { try await content.lists() }
        func info(_ id: String) async throws -> ListInfo? { try reach(); return try await content.info(id) }
        func key(_ id: String, isShared: Bool) async throws -> (sealed: String, keyVersion: Int)? { try await content.key(id, isShared: isShared) }
        func body(_ id: String) async throws -> Data { try await content.body(id) }
        func save(_ sealed: Data, to id: String, contentVersion: Int) async throws -> Int {
            try reach()
            return try await content.save(sealed, to: id, contentVersion: contentVersion)
        }
        func socketRequest(path: String) async -> URLRequest? { hasSignal ? await content.socketRequest(path: path) : nil }
        func unseal(_ sealed: String, keyVersion: Int) throws -> [UInt8] { [UInt8](Data(base64Encoded: live.dek)!) }
    }

    func testABrowserAndThisAppOnOneList() async throws {
        guard let json = ProcessInfo.processInfo.environment["LIST_LIVE"] else { throw XCTSkip("no server given") }
        let live = try JSONDecoder().decode(Live.self, from: Data(json.utf8))
        let host = UserDefaults.standard.string(forKey: AuthService.serverHostKey)
        UserDefaults.standard.set(live.host, forKey: AuthService.serverHostKey)
        KeychainService.save(live.token, forKey: AuthService.accessTokenKey)
        defer {
            UserDefaults.standard.set(host, forKey: AuthService.serverHostKey)
            KeychainService.delete(forKey: AuthService.accessTokenKey)
        }
        let content = NoteContentService()
        let remote = Remote(content, live)
        let store = ListStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.use(account: "me")
        store.merge(try await content.lists())
        XCTAssertEqual(store.entries.map(\.id), [live.id])

        func open(sync: Bool = false) -> ListSession {
            ListSession(id: live.id, me: .init(id: AccessToken.userID()!, name: "Phone Person"), store: store, remote: remote, sync: sync)
        }
        func wait(_ what: String, _ until: () -> Bool) async {
            for _ in 0..<1500 where !until() { try? await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertTrue(until(), what)
        }

        let session = open()
        await wait("it opens, live") { session.state.live == .live && session.visible.map(\.name) == ["Milk from the web"] }
        await wait("the browser is here") { !session.state.peers.isEmpty }
        session.edit(.complete(item: session.visible[0].id, done: true))
        session.edit(.add(name: "Eggs from the phone"))
        await wait("the browser's answer") { session.visible.map(\.name).contains("Tea from the web") }
        await wait("saved") { session.state.saved == .saved }
        session.close()
        await wait("closed") { session.isClosed }

        remote.hasSignal = false
        let offline = open()
        offline.edit(.add(name: "Bread, added without a signal"))
        offline.close()
        await wait("closed offline") { offline.isClosed }
        XCTAssertTrue(store.entry(live.id)!.isWaiting)
        remote.hasSignal = true
        let sync = open(sync: true)
        await wait("sent") { sync.isClosed }
        XCTAssertFalse(store.entry(live.id)!.isWaiting)
    }
}
