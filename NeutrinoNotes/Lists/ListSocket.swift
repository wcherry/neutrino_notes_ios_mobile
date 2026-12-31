import Foundation

// MARK: - ListSocket

/// One connection of a list to the relay.
@MainActor
protocol ListSocket: AnyObject {
    func send(_ text: String)
    func close()
}

/// `URLSessionWebSocketTask`, telling when it opened and why it closed.
@MainActor
final class ListWebSocket: NSObject, ListSocket, URLSessionWebSocketDelegate {

    enum Event {
        case open
        case text(String)
        case closed(code: Int, reason: String)
    }

    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var tell: ((Event) -> Void)?

    init(_ request: URLRequest, tell: @escaping (Event) -> Void) {
        self.tell = tell
        super.init()
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        self.session = session
        let task = session.webSocketTask(with: request)
        // What someone missed arrives in one message, and the default limit is 1 MB.
        task.maximumMessageSize = 128 * 1024 * 1024
        self.task = task
        task.resume()
        receive()
    }

    func send(_ text: String) {
        // A failure also ends the receiving, which reports it.
        task?.send(.string(text)) { _ in }
    }

    func close() {
        tell = nil
        task?.cancel(with: .normalClosure, reason: nil)
        // Sends what is still waiting, then lets go of this object.
        session?.finishTasksAndInvalidate()
        task = nil
        session = nil
    }

    private func receive() {
        task?.receive { [weak self] result in
            Task { @MainActor in
                guard let self, let task = self.task else { return }
                switch result {
                case .success(.string(let text)):
                    self.tell?(.text(text))
                    self.receive()
                case .success:
                    self.receive()
                case .failure:
                    let code = task.closeCode.rawValue
                    let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
                    let tell = self.tell
                    self.close()
                    tell?(.closed(code: code == 0 ? 1006 : code, reason: reason))
                }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                                didOpenWithProtocol protocol: String?) {
        Task { @MainActor in self.tell?(.open) }
    }
}
