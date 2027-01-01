import Foundation

// Refuse redirects so bearer credentials never move to a different endpoint.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum ChatGPTHTTP {
    static let resource = "https://api.openai.com/v1"
    static let issuer = "https://auth.openai.com"

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 120
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    static func form(_ values: [String: String]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return Data(values.sorted { $0.key < $1.key }.map {
            "\($0.key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&").utf8)
    }

    static func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw ChatGPTError.unavailable }
        guard (200..<300).contains(http.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = (object?["error"] as? [String: Any])?["code"] as? String
                ?? object?["error"] as? String
            // Do not display raw server bodies: they may echo submitted text or credentials.
            throw ChatGPTError.api(code: code, status: http.statusCode)
        }
    }
}

// Accumulates SSE data fields, rejects failures and interrupted streams, and only
// exposes output after response.completed. Hidden reasoning events are ignored.
struct ResponseEventParser {
    private var fields: [String] = []
    private(set) var text = ""
    private(set) var completed = false

    mutating func line(_ line: String) throws {
        if line.isEmpty {
            try dispatch()
        } else if line.hasPrefix("data:") {
            var field = String(line.dropFirst(5))
            if field.hasPrefix(" ") { field.removeFirst() }
            fields.append(field)
        }
    }

    mutating func finish() throws -> String {
        try dispatch()
        let output = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard completed, !output.isEmpty else { throw ChatGPTError.incomplete }
        return output
    }

    private mutating func dispatch() throws {
        guard !fields.isEmpty else { return }
        let data = fields.joined(separator: "\n")
        fields.removeAll()
        guard data != "[DONE]" else { return }
        guard let object = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
              let type = object["type"] as? String else { throw ChatGPTError.incomplete }
        switch type {
        case "response.output_text.delta":
            text += object["delta"] as? String ?? ""
            guard text.utf8.count <= 1_000_000 else { throw ChatGPTError.incomplete }
        case "response.completed":
            completed = true
        case "response.failed", "response.incomplete", "error":
            let response = object["response"] as? [String: Any]
            let error = response?["error"] as? [String: Any] ?? object["error"] as? [String: Any]
            throw ChatGPTError.api(code: error?["code"] as? String ?? object["code"] as? String)
        default: break
        }
    }
}

struct ChatGPTInferenceService: Sendable {
    let session: URLSession
    init(session: URLSession = ChatGPTHTTP.session()) { self.session = session }

    func models(token: String) async throws -> [ChatGPTModel] {
        var request = URLRequest(url: URL(string: "\(ChatGPTHTTP.resource)/models")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try ChatGPTHTTP.validate(response, data: data)
        struct Catalog: Decodable { let models: [ChatGPTModel] }
        var seen = Set<String>()
        return try JSONDecoder().decode(Catalog.self, from: data).models.filter {
            $0.visibility == "list" && !$0.slug.isEmpty && seen.insert($0.slug).inserted
        }
    }

    static func rewriteBody(_ text: String, style: NarrationStyle, model: String, effort: NarrationEffort) throws -> Data {
        guard let instructions = style.rewriteInstructions else {
            throw ChatGPTError.message("Original narration does not need an AI rewrite.")
        }
        var body: [String: Any] = [
            "model": model, "instructions": instructions,
            "input": [["role": "user", "content": text]], "store": false, "stream": true
        ]
        if effort != .automatic { body["reasoning"] = ["effort": effort.rawValue] }
        return try JSONSerialization.data(withJSONObject: body)
    }

    func rewrite(_ text: String, style: NarrationStyle, model: String, effort: NarrationEffort, token: String) async throws -> String {
        guard style != .original else { return text }
        var request = URLRequest(url: URL(string: "\(ChatGPTHTTP.resource)/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try Self.rewriteBody(text, style: style, model: model, effort: effort)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ChatGPTError.unavailable }
        if !(200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 32_768 { break }
            }
            try ChatGPTHTTP.validate(response, data: body)
        }
        // Plan-backed responses can stream SSE without a Content-Type header.
        // Require a completed event and nonempty output in the body itself.
        var parser = ResponseEventParser()
        var line = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A {
                if line.last == 0x0D { line.removeLast() }
                guard let decoded = String(data: line, encoding: .utf8) else { throw ChatGPTError.incomplete }
                try parser.line(decoded)
                line.removeAll(keepingCapacity: true)
                if parser.completed { return try parser.finish() }
            } else {
                line.append(byte)
                guard line.count <= 1_000_000 else { throw ChatGPTError.incomplete }
            }
        }
        if !line.isEmpty {
            guard let decoded = String(data: line, encoding: .utf8) else { throw ChatGPTError.incomplete }
            try parser.line(decoded)
        }
        return try parser.finish()
    }
}
