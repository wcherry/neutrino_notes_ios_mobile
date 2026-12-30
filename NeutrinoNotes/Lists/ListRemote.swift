import Foundation
import NeutrinoAuth
import NeutrinoCore
import NeutrinoCrypto

// MARK: - ListRemote

/// What an open list needs of the server.
@MainActor
protocol ListRemote: AnyObject {
    func lists() async throws -> [ListStore.Entry]
    /// Nil when the list is gone, or not this account's to read any more.
    func info(_ id: String) async throws -> ListInfo?
    /// This account's copy of the list's key. Nil when there is none and this account can't make one.
    func key(_ id: String, isShared: Bool) async throws -> (sealed: String, keyVersion: Int)?
    func body(_ id: String) async throws -> Data
    /// Stores `sealed` if the list is still at `contentVersion`, and gives its new one.
    func save(_ sealed: Data, to id: String, contentVersion: Int) async throws -> Int
    func socketRequest(path: String) async -> URLRequest?
    func unseal(_ sealed: String, keyVersion: Int) throws -> [UInt8]
}

struct ListInfo: Decodable {
    let name: String
    let contentVersion: Int
    let yourRole: String?
    let deletedAt: Date?

    var canEdit: Bool { ["owner", "editor"].contains(yourRole ?? "owner") }
    var isShared: Bool { (yourRole ?? "owner") != "owner" }
}

enum ListFormat {
    static let mimeType = "application/x-neutrino-list"
    static let fileName = "list.json"
}

extension NoteContentService: ListRemote {

    private struct File: Decodable {
        let id: String
        let name: String
        let folderId: String?
        let updatedAt: Date
        let contentVersion: Int

        func entry(isShared: Bool) -> ListStore.Entry {
            ListStore.Entry(id: id, name: name, folderID: folderId, modifiedAt: updatedAt, isShared: isShared)
        }
    }
    private struct Page: Decodable { let files: [File]; let total: Int? }

    private static let listDecoder = DriveDate.makeDecoder()

    func lists() async throws -> [ListStore.Entry] {
        var own: [File] = []
        while true {
            let page: Page = try await listRequest("GET", "files?mimeType=\(ListFormat.mimeType)&limit=200&offset=\(own.count)")
            own += page.files
            if page.files.count < 200 || own.count >= page.total ?? .max || own.count >= 10_000 { break }
        }
        let shared: Page = try await listRequest("GET", "shared-with-me?type=list")
        return own.map { $0.entry(isShared: false) } + shared.files.map { $0.entry(isShared: true) }
    }

    func info(_ id: String) async throws -> ListInfo? {
        do {
            let info: ListInfo = try await listRequest("GET", "files/\(id)/info")
            return info.deletedAt == nil ? info : nil
        } catch NoteContentError.serverError(let status) where status == 404 || status == 403 {
            return nil
        }
    }

    func key(_ id: String, isShared: Bool) async throws -> (sealed: String, keyVersion: Int)? {
        if let key = try await sealedFileKey(for: id) { return key }
        // A list that was made on the web and never opened has no key yet. Its owner makes it.
        guard !isShared else { return nil }
        _ = try await adoptOrMintFileKey(fileID: id, token: try await authorizedToken())
        return try await sealedFileKey(for: id)
    }

    func body(_ id: String) async throws -> Data {
        try await fetchEncryptedContent(fileID: id, token: try await authorizedToken())
    }

    func save(_ sealed: Data, to id: String, contentVersion: Int) async throws -> Int {
        var form = MultipartFormBody()
        form.appendFile(name: "file", fileName: ListFormat.fileName, mimeType: "application/octet-stream", data: sealed)
        let file: File = try await listRequest(
            "PUT", "files/\(id)/autosave?expectedContentVersion=\(contentVersion)", body: form.finalized(), type: form.contentType)
        return file.contentVersion
    }

    func unseal(_ sealed: String, keyVersion: Int) throws -> [UInt8] {
        try unsealDEK(sealed, keyVersion: keyVersion)
    }

    func socketRequest(path: String) async -> URLRequest? {
        guard let token = try? await authorizedToken(), var url = URLComponents(string: baseURL) else { return nil }
        url.scheme = url.scheme == "http" ? "ws" : "wss"
        url.path = path
        guard let address = url.url else { return nil }
        var request = URLRequest(url: address)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: - Changing which lists there are

    /// A new list is an empty file with a key; opening it writes its first content.
    func createList(name: String) async throws -> ListStore.Entry {
        let body = try JSONSerialization.data(withJSONObject: [
            "id": UUID().uuidString.lowercased(), "name": name, "mimeType": ListFormat.mimeType,
        ])
        let file: File = try await listRequest("POST", "files", body: body)
        let dek = try await adoptOrMintFileKey(fileID: file.id, token: try await authorizedToken())
        await FolderKeyRecipients.sealNewFile(fileID: file.id, dek: dek, folderID: file.folderId,
                                              baseURL: baseURL, token: try await authorizedToken())
        return file.entry(isShared: false)
    }

    func renameList(_ id: String, to name: String) async throws {
        let _: File = try await listRequest("PATCH", "files/\(id)", body: JSONSerialization.data(withJSONObject: ["name": name]))
    }

    func trashList(_ id: String) async throws {
        struct Result: Decodable {}
        let body = try JSONSerialization.data(withJSONObject: ["fileIds": [id], "folderIds": []])
        let _: Result = try await listRequest("POST", "bulk/trash", body: body)
    }

    private func listRequest<T: Decodable>(_ method: String, _ path: String, body: Data? = nil,
                                           type: String = "application/json") async throws -> T {
        let token = try await authorizedToken()
        guard let url = URL(string: "\(baseURL)/api/v1/drive/\(path)") else { throw NoteContentError.serverError(statusCode: 0) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.checkStatus(response)
        do { return try Self.listDecoder.decode(T.self, from: data) }
        catch { throw NoteContentError.decodingError(underlying: error) }
    }
}
