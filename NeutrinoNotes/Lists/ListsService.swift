import Combine
import Foundation
import NeutrinoAuth
import NeutrinoCore
import UIKit
import os.log

// MARK: - ListsService

/// The lists of this account: which there are, the one that is open, and what waits to be sent.
@MainActor
final class ListsService: ObservableObject {

    let store: ListStore
    @Published private(set) var isLoading = false
    @Published var error: String?

    /// Set once at launch.
    var remote: (any ListRemote)?
    weak var authService: AuthService?

    /// An engine per list, whether on the screen or sending in the background: never two on one list.
    private var sessions: [String: ListSession] = [:]
    private var sending: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "NeutrinoNotes", category: "ListsService")

    /// How many copies are brought up to date at a time, so that lists nobody opened yet work offline too.
    private static let copiesPerRefresh = 50

    init(store: ListStore? = nil) {
        self.store = store ?? ListStore()
        self.store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    /// Follows the account and the network.
    func start(monitor: NetworkMonitor, authService: AuthService) {
        guard self.authService == nil else { return }
        self.authService = authService
        authService.$isAuthenticated.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.useAccount() }
        }.store(in: &cancellables)
        monitor.$isOnline.removeDuplicates().sink { [weak self] isOnline in
            guard isOnline else { return }
            Task { @MainActor in self?.isBack() }
        }.store(in: &cancellables)
    }

    private func useAccount() {
        let isSignedIn = authService?.isAuthenticated == true
        let account = isSignedIn ? AccessToken.userID() : nil
        if account == nil { sessions.values.forEach { $0.close() } }
        store.use(account: account)
        if account != nil { sendWaiting() }
    }

    /// The network is back, or the app is.
    func isBack() {
        sessions.values.forEach { $0.tell(.online) }
        sendWaiting()
    }

    /// The app is about to be suspended: gives open lists the time to be stored.
    func isLeaving() {
        let open = sessions.values.filter { !$0.isClosed }
        guard !open.isEmpty else { return }
        open.forEach { $0.tell(.pause) }
        var background = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard background != .invalid else { return }
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
        Task {
            for _ in 0..<40 where open.contains(where: { !$0.isClosed && $0.state.saved != .saved }) {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            end()
        }
    }

    // MARK: - Which lists there are

    func refresh() async {
        guard let remote else { return }
        isLoading = true
        defer { isLoading = false }
        // Who ticked something is stored with their name.
        if authService?.profile == nil { _ = await authService?.loadProfile() }
        do {
            store.merge(try await remote.lists())
            error = nil
        } catch {
            logger.error("refresh: \(error, privacy: .public)")
            // Without a signal, the lists on the phone are what there is, and they are on the screen.
            if store.entries.isEmpty { self.error = error.localizedDescription }
            return
        }
        await updateCopies()
    }

    private func updateCopies() async {
        guard let remote else { return }
        let old = store.entries
            .filter { !$0.isWaiting && sessions[$0.id] == nil && ($0.copiedAt ?? .distantPast) < $0.modifiedAt }
            .sorted { $0.modifiedAt > $1.modifiedAt }
        for entry in old.prefix(Self.copiesPerRefresh) {
            do {
                let key: (sealed: String, keyVersion: Int)
                if let sealed = entry.sealedKey { key = (sealed, entry.keyVersion ?? 1) }
                // Not `key(_:isShared:)`: making one is for when the list is opened.
                else if let content = remote as? NoteContentService, let found = try await content.sealedFileKey(for: entry.id) { key = found }
                else { continue }
                let body = try await remote.body(entry.id)
                // It may have been opened, and changed, while this was on its way.
                guard !body.isEmpty, sessions[entry.id] == nil, store.entry(entry.id)?.isWaiting == false else { continue }
                store.update(entry.id) {
                    $0.sealedKey = key.sealed
                    $0.keyVersion = key.keyVersion
                }
                try store.keep(body, of: entry.id, isWaiting: false)
            } catch {
                logger.debug("updateCopies: \(error, privacy: .public)")
                return
            }
        }
    }

    func create(name: String) async -> ListStore.Entry? {
        guard let content = remote as? NoteContentService else { return nil }
        do {
            let entry = try await content.createList(name: name)
            store.add(entry)
            return entry
        } catch {
            self.error = "A new list needs a connection. \(error.localizedDescription)"
            return nil
        }
    }

    func rename(_ id: String, to name: String) async {
        guard let content = remote as? NoteContentService, let old = store.entry(id)?.name, old != name else { return }
        store.update(id) { $0.name = name }
        do { try await content.renameList(id, to: name) } catch {
            store.update(id) { $0.name = old }
            self.error = "The list couldn\u{2019}t be renamed. \(error.localizedDescription)"
        }
    }

    func trash(_ id: String) async {
        guard let content = remote as? NoteContentService else { return }
        do {
            try await content.trashList(id)
            if let session = sessions[id] { await closed(session) }
            store.remove(id)
        } catch {
            self.error = "The list couldn\u{2019}t be moved to the Trash. \(error.localizedDescription)"
        }
    }

    // MARK: - Opening

    /// The session of a list that is now on the screen. It belongs to that screen, which closes it.
    func open(_ id: String) async -> ListSession? {
        guard remote != nil else { return nil }
        // One that is sending, or being closed, still has the list.
        while let earlier = sessions[id] { await closed(earlier) }
        return start(id, sync: false)
    }

    private func start(_ id: String, sync: Bool) -> ListSession? {
        guard let remote else { return nil }
        let me = ListEngine.Me(id: AccessToken.userID() ?? "", name: authService?.profile?.name ?? "")
        let session = ListSession(id: id, me: me, store: store, remote: remote, sync: sync)
        guard !session.isClosed else { return session }
        sessions[id] = session
        session.onClosed = { [weak self] isWaiting in
            self?.sessions[id] = nil
            if isWaiting && !sync { self?.sendWaiting() }
        }
        return session
    }

    private func closed(_ session: ListSession) async {
        session.close()
        // A task of its own: in one that was cancelled, sleeping ends at once.
        await Task { while !session.isClosed { try? await Task.sleep(nanoseconds: 20_000_000) } }.value
    }

    /// Sends what lists that aren't open have waiting, one after the other.
    func sendWaiting() {
        guard sending == nil, !store.waiting.isEmpty else { return }
        sending = Task {
            for entry in store.waiting where sessions[entry.id] == nil {
                guard let session = start(entry.id, sync: true) else { continue }
                while !session.isClosed { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
            sending = nil
        }
    }
}

// MARK: - AccessToken

enum AccessToken {
    /// Who is signed in, from the token itself, so that it is known without a signal.
    static func userID() -> String? {
        struct Claims: Decodable { let sub: String }
        guard let token = KeychainService.load(forKey: AuthService.accessTokenKey) else { return nil }
        let parts = token.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        return Data(base64Encoded: payload).flatMap { try? JSONDecoder().decode(Claims.self, from: $0) }?.sub
    }
}
