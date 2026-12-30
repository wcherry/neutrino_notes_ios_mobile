import Foundation
import JavaScriptCore

// MARK: - ListEngine

/// Runs one open list with the web's own code.
///
/// `list-engine.js` is that code, bundled in `wcherry/neutrino` (`specs/lists`, whose README is the contract)
/// and copied here by `scripts/sync-list-engine.sh`. It merges two people's changes, so it has to come to
/// the same list as every browser and phone: a Swift version that differed once would drift apart for good.
@MainActor
final class ListEngine {

    struct Me { let id: String; let name: String }
    struct Local { let body: String; let dirty: Bool }
    struct Failure: Error { let message: String }

    /// What the script needs of the app: to seal and open what goes over the relay, with the file's key.
    struct Host {
        /// Base64 in and out.
        let seal: (String) -> String
        let open: (String) -> String
    }

    private let context: JSContext
    private let functions: JSValue

    init(host: Host) throws {
        guard let url = Bundle.main.url(forResource: "list-engine", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext() else { throw Failure(message: "the list engine is missing") }
        let bridge = JSValue(newObjectIn: context)
        let seal: @convention(block) (String) -> String = { host.seal($0) }
        let open: @convention(block) (String) -> String = { host.open($0) }
        let random: @convention(block) (Int) -> String = { count in
            Data((0..<count).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
        }
        bridge?.setObject(seal, forKeyedSubscript: "seal" as NSString)
        bridge?.setObject(open, forKeyedSubscript: "open" as NSString)
        bridge?.setObject(random, forKeyedSubscript: "random" as NSString)
        context.setObject(bridge, forKeyedSubscript: "NeutrinoHost" as NSString)
        context.evaluateScript(script)
        guard let functions = context.objectForKeyedSubscript("NeutrinoLists"), functions.isObject else {
            throw Failure(message: context.exception?.toString() ?? "the list engine did not start")
        }
        self.context = context
        self.functions = functions
    }

    func start(id: String, me: Me, local: Local?, sync: Bool) throws -> [ListCommand] {
        try call("start", [
            "id": id, "me": ["id": me.id, "name": me.name], "sync": sync,
            "local": local.map { ["body": $0.body, "dirty": $0.dirty] as [String: Any] } ?? NSNull(),
        ])
    }

    func handle(_ event: ListEvent) throws -> [ListCommand] {
        try call("event", event.json)
    }

    /// The call, and then what came of it once its promises ran, which they do as it returns.
    private func call(_ name: String, _ argument: [String: Any]) throws -> [ListCommand] {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: argument), as: UTF8.self)
        return try invoke(name, [json]) + invoke("rest", [])
    }

    private func invoke(_ name: String, _ arguments: [Any]) throws -> [ListCommand] {
        let result = functions.invokeMethod(name, withArguments: arguments)
        if let exception = context.exception {
            context.exception = nil
            throw Failure(message: "\(name): \(exception.toString() ?? "")")
        }
        guard let text = result?.toString() else { throw Failure(message: "\(name) gave nothing") }
        return try JSONDecoder().decode([ListCommand].self, from: Data(text.utf8))
    }
}
