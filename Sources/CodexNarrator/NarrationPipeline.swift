import CryptoKit
import Foundation

struct RecentNarrationMessage: Identifiable {
    let id: String
    let phase: NarrationPhase
    let text: String
    var chatID: String = ""
    var chatTitle: String = ""
    var title: String {
        let prefix = phase == .commentary ? "Progress: " : "Final: "
        let chat = chatTitle.isEmpty ? "" : chatTitle + " — "
        return chat + prefix + String(text.replacingOccurrences(of: "\n", with: " ").prefix(65))
    }
}

@MainActor
final class NarrationPipeline {
    struct Request {
        let text: String
        let style: NarrationStyle
        let cacheScope: String
        let fallback: Bool
        var chatTitle: String = ""
    }

    var rewrite: ((String, NarrationStyle) async throws -> String)?
    var speak: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onBusyChanged: ((Bool) -> Void)?
    private var pending: [Request] = []
    private var worker: Task<Void, Never>?
    private var generation = 0
    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []
    private var cacheBytes = 0

    func enqueue(_ request: Request) {
        // Bound memory and avoid narrating an unlimited backlog of stale updates.
        guard pending.count < 100 else {
            onError?("Narration queue is full. A new message was skipped; use Recent messages to replay it.")
            return
        }
        pending.append(request)
        start()
    }

    func cancel(clearCache: Bool = false) {
        generation += 1
        worker?.cancel()
        worker = nil
        pending.removeAll()
        onBusyChanged?(false)
        if clearCache { cache.removeAll(); cacheOrder.removeAll(); cacheBytes = 0 }
    }

    private func start() {
        guard worker == nil else { return }
        let currentGeneration = generation
        worker = Task { @MainActor [weak self] in
            guard let self else { return }
            while !self.pending.isEmpty, !Task.isCancelled, currentGeneration == self.generation {
                let request = self.pending.removeFirst()
                var output = request.text
                if request.style != .original {
                    self.onBusyChanged?(true)
                    let key = Self.cacheKey(request)
                    do {
                        if let existing = self.cache[key] { output = existing }
                        else {
                            guard let rewrite = self.rewrite else { throw ChatGPTError.permission }
                            output = try await rewrite(request.text, request.style)
                            try Task.checkCancellation()
                            guard currentGeneration == self.generation else { return }
                            guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ChatGPTError.incomplete }
                            self.remember(output, key: key)
                        }
                    } catch {
                        guard !Task.isCancelled, currentGeneration == self.generation else { return }
                        let description = (error as? ChatGPTError)?.localizedDescription
                            ?? "ChatGPT could not prepare this narration. Check your internet connection."
                        self.onError?(description + (request.fallback ? " Reading the original message." : " Message skipped; original fallback is disabled."))
                        if !request.fallback { self.onBusyChanged?(false); continue }
                        output = request.text
                    }
                    self.onBusyChanged?(false)
                }
                guard !Task.isCancelled, currentGeneration == self.generation else { return }
                let clean = SpeechTextCleaner.clean(output)
                if !clean.isEmpty {
                    let title = SpeechTextCleaner.clean(request.chatTitle)
                    // Add cached local attribution after rewriting so it is
                    // always spoken, including on cache hits and fallback.
                    self.speak?(title.isEmpty ? clean : "Chat: \(title). \(clean)")
                }
            }
            if currentGeneration == self.generation { self.worker = nil; self.onBusyChanged?(false) }
        }
    }

    private static func cacheKey(_ request: Request) -> String {
        OAuthSecurity.base64URL(Data(SHA256.hash(data: Data(
            (request.cacheScope + "\u{0}" + request.style.rawValue + "\u{0}"
                + (request.style.rewriteInstructions ?? "") + "\u{0}" + request.text).utf8
        ))))
    }

    private func remember(_ text: String, key: String) {
        let size = text.utf8.count
        guard size <= 1_000_000 else { return }
        while cacheOrder.count >= 100 || cacheBytes + size > 2_000_000 {
            guard !cacheOrder.isEmpty else { break }
            let oldest = cacheOrder.removeFirst()
            cacheBytes -= cache.removeValue(forKey: oldest)?.utf8.count ?? 0
        }
        cache[key] = text
        cacheOrder.append(key)
        cacheBytes += size
    }
}
