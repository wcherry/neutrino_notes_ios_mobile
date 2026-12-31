import Foundation

// MARK: - The list

/// A person on an item: a Neutrino account by id, or any name.
struct ListPerson: Codable, Hashable {
    var userId: String?
    var name: String?
}

struct ListEntry: Codable, Hashable, Identifiable {
    let id: String
    var name: String
    var description: String?
    /// A day, `2026-12-10`, or a moment, `2026-12-10T14:00:00.000Z`.
    var due: String?
    var completedAt: String?
    var completedBy: ListPerson?
    var owner: ListPerson?
    var column: String?

    var isDone: Bool { completedAt != nil }
}

/// A list as it is on the screen (`neutrino/agent_docs/lists-app.md`). Changes go to the engine as
/// ``ListEdit``s and come back as a new one of these, so what this app doesn't know is never lost.
struct NeutrinoList: Decodable, Equatable {
    struct Column: Codable, Hashable, Identifiable {
        let id: String
        var name: String
    }

    struct Settings: Decodable, Equatable {
        var type: Kind
        var color: String
        var icon: String?
        var density: String
        var completed: Placement
        var columns: [Column]
    }

    enum Kind: String, Codable, CaseIterable, Identifiable {
        case checklist, numbered, bulleted, board
        var id: String { rawValue }
        var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    /// Where finished items go.
    enum Placement: String, Codable, CaseIterable, Identifiable {
        case inline, bottom, hidden
        var id: String { rawValue }
        var title: String {
            switch self {
            case .inline: return "Stay in Place"
            case .bottom: return "Move to Bottom"
            case .hidden: return "Hide"
            }
        }
    }

    var settings: Settings
    var items: [ListEntry]

    /// The column an item shows in: its own if there still is one, or the first.
    func column(of item: ListEntry) -> String? {
        settings.columns.contains { $0.id == item.column } ? item.column : settings.columns.first?.id
    }
}

/// The names a list's colour can have. They are stored, so they are the web's.
enum ListColor {
    static let names = ["gray", "red", "orange", "amber", "green", "teal", "blue", "indigo", "purple", "pink"]
}

// MARK: - What the engine says

struct ListPeer: Decodable, Hashable, Identifiable {
    let conn: Int
    let userId: String
    let name: String
    let focus: String?
    var id: Int { conn }
}

struct ListState: Decodable, Equatable {
    enum Content: String, Decodable { case none, ready, gone, locked, unreadable }
    /// `device`: changed, and only stored on this phone for now.
    enum Saved: String, Decodable { case saved, saving, device }
    enum Live: String, Decodable { case connecting, live, offline, closed }

    var content = Content.none
    var saved = Saved.saved
    var live = Live.connecting
    var canEdit = false
    var canUndo = false
    var canRedo = false
    var peers: [ListPeer] = []
}

/// What the engine asks for. `neutrino/specs/lists/README.md` says what each means.
enum ListCommand: Decodable, Equatable {
    case list(NeutrinoList, visible: [String])
    case state(ListState)
    case load
    case save(body: String, contentVersion: Int)
    case keep(body: String, dirty: Bool)
    case connect(socket: Int, path: String)
    case send(socket: Int, text: String)
    case disconnect(socket: Int)
    case timer(id: Int, ms: Int)
    case cancelTimer(id: Int)
    case notice(String)
    case closed(dirty: Bool)
    case unknown

    private enum Keys: String, CodingKey {
        case t, list, visible, state, body, contentVersion, dirty, socket, path, text, id, ms
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(String.self, forKey: .t) {
        case "list": self = .list(try c.decode(NeutrinoList.self, forKey: .list), visible: try c.decode([String].self, forKey: .visible))
        case "state": self = .state(try c.decode(ListState.self, forKey: .state))
        case "load": self = .load
        case "save": self = .save(body: try c.decode(String.self, forKey: .body), contentVersion: try c.decode(Int.self, forKey: .contentVersion))
        case "keep": self = .keep(body: try c.decode(String.self, forKey: .body), dirty: try c.decode(Bool.self, forKey: .dirty))
        case "connect": self = .connect(socket: try c.decode(Int.self, forKey: .socket), path: try c.decode(String.self, forKey: .path))
        case "send": self = .send(socket: try c.decode(Int.self, forKey: .socket), text: try c.decode(String.self, forKey: .text))
        case "disconnect": self = .disconnect(socket: try c.decode(Int.self, forKey: .socket))
        case "timer": self = .timer(id: try c.decode(Int.self, forKey: .id), ms: try c.decode(Int.self, forKey: .ms))
        case "cancelTimer": self = .cancelTimer(id: try c.decode(Int.self, forKey: .id))
        case "notice": self = .notice(try c.decode(String.self, forKey: .text))
        case "closed": self = .closed(dirty: try c.decode(Bool.self, forKey: .dirty))
        default: self = .unknown
        }
    }
}

// MARK: - What the engine is told

enum ListEdit: Equatable {
    case add(name: String, after: String? = nil, column: String? = nil)
    /// Nil clears a field.
    case update(item: String, fields: [String: ListFieldValue?])
    case remove(item: String)
    case move(item: String, before: String?)
    case complete(item: String, done: Bool)
    case place(item: String, column: String, before: String?)
    case settings([String: String?])
    case undo
    case redo

    var json: [String: Any] {
        switch self {
        case let .add(name, after, column):
            var fields = ["name": name]
            fields["column"] = column
            return ["op": "add", "fields": fields, "after": after ?? NSNull()]
        case let .update(item, fields):
            return ["op": "update", "item": item, "fields": fields.mapValues { $0?.json ?? NSNull() }]
        case let .remove(item): return ["op": "remove", "item": item]
        case let .move(item, before): return ["op": "move", "item": item, "before": before ?? NSNull()]
        case let .complete(item, done): return ["op": "complete", "item": item, "done": done]
        case let .place(item, column, before):
            return ["op": "place", "item": item, "column": column, "before": before ?? NSNull()]
        case let .settings(settings): return ["op": "settings", "settings": settings.mapValues { $0 as Any? ?? NSNull() }]
        case .undo: return ["op": "undo"]
        case .redo: return ["op": "redo"]
        }
    }
}

enum ListFieldValue: Equatable {
    case text(String)
    case person(ListPerson)

    var json: Any {
        switch self {
        case .text(let text): return text
        case .person(let person):
            var out: [String: String] = [:]
            out["userId"] = person.userId
            out["name"] = person.name
            return out
        }
    }
}

enum ListEvent {
    enum LoadFailure: String { case offline, gone, locked }
    enum SaveFailure: String { case offline, conflict, forbidden, gone }

    case edit(ListEdit)
    case loaded(contentVersion: Int, canEdit: Bool, body: String)
    case loadFailed(LoadFailure)
    case saved(contentVersion: Int)
    case saveFailed(SaveFailure)
    case socketOpen(Int)
    case socketText(Int, String)
    case socketClosed(Int, code: Int, reason: String)
    case timer(Int)
    case focus(String?)
    case online
    case pause
    case close

    var json: [String: Any] {
        switch self {
        case .edit(let edit): return ["t": "edit", "edit": edit.json]
        case let .loaded(version, canEdit, body):
            return ["t": "loaded", "contentVersion": version, "canEdit": canEdit, "body": body]
        case .loadFailed(let reason): return ["t": "loadFailed", "reason": reason.rawValue]
        case .saved(let version): return ["t": "saved", "contentVersion": version]
        case .saveFailed(let reason): return ["t": "saveFailed", "reason": reason.rawValue]
        case .socketOpen(let id): return ["t": "socketOpen", "socket": id]
        case let .socketText(id, text): return ["t": "socketText", "socket": id, "text": text]
        case let .socketClosed(id, code, reason): return ["t": "socketClosed", "socket": id, "code": code, "reason": reason]
        case .timer(let id): return ["t": "timer", "id": id]
        case .focus(let item): return ["t": "focus", "item": item ?? NSNull()]
        case .online: return ["t": "online"]
        case .pause: return ["t": "pause"]
        case .close: return ["t": "close"]
        }
    }
}
