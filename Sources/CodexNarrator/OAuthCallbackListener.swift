import Foundation
@preconcurrency import Network

struct OAuthCallback: Sendable {
    let code: String
    let clientID: String
}

@MainActor
final class OAuthCallbackListener {
    private var listener: NWListener?
    private var ready: CheckedContinuation<URL, any Error>?
    private var callback: CheckedContinuation<OAuthCallback, any Error>?
    private var result: Result<OAuthCallback, any Error>?
    private var connections: [UUID: NWConnection] = [:]
    private var buffers: [UUID: Data] = [:]
    private var timeouts: [UUID: Task<Void, Never>] = [:]
    private let state: String
    private let clientID: String?
    private var port: UInt16 = 0

    init(state: String, clientID: String?) {
        self.state = state
        self.clientID = clientID
    }

    func start() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        return try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            listener.stateUpdateHandler = { [weak self] status in
                Task { @MainActor in self?.changed(status) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.start(queue: .main)
        }
    }

    func wait() async throws -> OAuthCallback {
        if let result { return try result.get() }
        return try await withCheckedThrowingContinuation { callback = $0 }
    }

    func cancel() {
        finish(.failure(CancellationError()))
        for id in Array(connections.keys) { close(id) }
    }

    private func changed(_ status: NWListener.State) {
        switch status {
        case .ready:
            guard let actualPort = listener?.port else { return }
            port = actualPort.rawValue
            let url = URL(string: "http://127.0.0.1:\(port)/auth/callback")!
            ready?.resume(returning: url)
            ready = nil
        case .failed:
            finish(.failure(ChatGPTError.message("Could not open the local ChatGPT sign-in callback. Please try again.")))
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard result == nil, connections.count < 8 else { connection.cancel(); return }
        let id = UUID()
        connections[id] = connection
        buffers[id] = Data()
        connection.start(queue: .main)
        timeouts[id] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.close(id)
        }
        receive(id)
    }

    private func receive(_ id: UUID) {
        connections[id]?.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.connections[id] != nil else { return }
                if let data { self.buffers[id, default: Data()].append(data) }
                let buffer = self.buffers[id] ?? Data()
                if buffer.count > 16_384 { self.respond(id, success: false); return }
                if let request = String(data: buffer, encoding: .utf8), request.contains("\r\n\r\n") {
                    self.handle(request, id: id)
                } else if complete || error != nil { self.close(id) }
                else { self.receive(id) }
            }
        }
    }

    // Returns nil for unrelated or forged requests, without consuming the attempt.
    static func parse(_ request: String, port: UInt16, state: String, clientID: String?) -> Result<OAuthCallback, ChatGPTError>? {
        let lines = request.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count == 3, first[0] == "GET",
              first[2] == "HTTP/1.1", first[1].hasPrefix("/auth/callback?"),
              let components = URLComponents(string: "http://127.0.0.1:\(port)\(first[1])"),
              components.path == "/auth/callback" else { return nil }
        let hostHeaders = lines.filter { $0.lowercased().hasPrefix("host:") }
        guard hostHeaders.count == 1,
              hostHeaders[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)" else { return nil }
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard values[item.name] == nil, let value = item.value else { return nil }
            values[item.name] = value
        }
        guard values["state"] == state else { return nil }
        if values["error"] != nil {
            return .failure(.message("ChatGPT sign-in was declined or cancelled. You can try again when ready."))
        }
        guard let code = values["code"], !code.isEmpty,
              let issued = values["client_id"] ?? clientID, !issued.isEmpty, issued != "dynamic_agent_client",
              clientID == nil || issued == clientID else { return .failure(.invalidIdentity) }
        return .success(OAuthCallback(code: code, clientID: issued))
    }

    private func handle(_ request: String, id: UUID) {
        guard let parsed = Self.parse(request, port: port, state: state, clientID: clientID) else {
            respond(id, success: false)
            return
        }
        if case .success = parsed { respond(id, success: true) } else { respond(id, success: false) }
        finish(parsed.mapError { $0 as any Error })
    }

    private func respond(_ id: UUID, success: Bool) {
        let text = success ? "Sign-in received. Return to Codex Narrator to finish connecting." : "This sign-in request could not be accepted. Return to Codex Narrator."
        let body = "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>Codex Narrator</title><p>\(text)</p></html>"
        let header = "HTTP/1.1 \(success ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'\r\nConnection: close\r\n\r\n"
        connections[id]?.send(content: Data((header + body).utf8), completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close(id) }
        })
    }

    private func close(_ id: UUID) {
        connections.removeValue(forKey: id)?.cancel()
        buffers.removeValue(forKey: id)
        timeouts.removeValue(forKey: id)?.cancel()
    }

    private func finish(_ value: Result<OAuthCallback, any Error>) {
        guard result == nil else { return }
        result = value
        listener?.cancel()
        listener = nil
        ready?.resume(throwing: ChatGPTError.message("ChatGPT sign-in could not start. Please try again."))
        ready = nil
        callback?.resume(with: value)
        callback = nil
    }
}
