import Foundation
import Testing
@testable import CodexNarrator

struct SimplifiedNarrationTests {
    @Test(arguments: [NarrationStyle.simplified, .summary])
    func rewriteRequestUsesOriginalTextAndStylePrompt(style: NarrationStyle) throws {
        let text = "I fixed the retry loop. All 12 tests passed. Deployment is still pending."
        let data = try ChatGPTInferenceService.rewriteBody(text, style: style, model: "sample", effort: .low)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let input = try #require(body["input"] as? [[String: String]])
        #expect(input == [["role": "user", "content": text]])
        #expect(body["instructions"] as? String == (style == .summary
            ? NarrationSummarizer.instructions : NarrationSimplifier.instructions))
        #expect(NarrationSummarizer.instructions != NarrationSimplifier.instructions)
        #expect(body["store"] as? Bool == false)
        #expect(body["stream"] as? Bool == true)
        #expect(body["model"] as? String == "sample")
    }

    @Test @MainActor func summaryIsOneDirectRewriteWithSeparateStyleCache() async throws {
        let pipeline = NarrationPipeline()
        var inputs: [String] = []
        var styles: [NarrationStyle] = []
        var spoken: [String] = []
        pipeline.rewrite = { text, style in
            inputs.append(text)
            styles.append(style)
            return style == .summary ? "Short plain summary." : "Detailed plain explanation."
        }
        pipeline.speak = { spoken.append($0) }
        for style in [NarrationStyle.summary, .simplified, .summary, .simplified, .original] {
            pipeline.enqueue(.init(text: "Original source.", style: style, cacheScope: "account:model", fallback: false))
        }
        try await waitUntil { spoken.count == 5 }
        #expect(inputs == ["Original source.", "Original source."])
        #expect(styles == [.summary, .simplified])
        #expect(spoken == ["Short plain summary.", "Detailed plain explanation.",
                           "Short plain summary.", "Detailed plain explanation.", "Original source."])
    }

    @Test func reasoningSelectionControlsRequestBody() throws {
        for effort in NarrationEffort.allCases {
            let data = try ChatGPTInferenceService.rewriteBody("Example", style: .simplified, model: "sample", effort: effort)
            let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            if effort == .automatic {
                #expect(body["reasoning"] == nil)
            } else {
                let reasoning = try #require(body["reasoning"] as? [String: String])
                #expect(reasoning == ["effort": effort.rawValue])
            }
        }
    }

    @Test func streamAcceptsOnlyCompletedText() throws {
        var parser = ResponseEventParser()
        try parser.line("data: {\"type\":\"response.reasoning_summary_text.delta\",\"delta\":\"hidden\"}")
        try parser.line("")
        try parser.line("data: {\"type\":\"response.output_text.delta\",\"delta\":\"Simpler words.\"}")
        try parser.line("")
        #expect(throws: ChatGPTError.incomplete) { try parser.finish() }
        try parser.line("data: {\"type\":\"response.completed\"}")
        #expect(try parser.finish() == "Simpler words.")
    }

    @Test func streamRejectsUsageFailureAfterText() throws {
        var parser = ResponseEventParser()
        try parser.line("data: {\"type\":\"response.output_text.delta\",\"delta\":\"Partial\"}")
        try parser.line("")
        try parser.line("data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}}")
        #expect(throws: ChatGPTError.usageLimit) { try parser.line("") }
    }

    @Test func emptyCompletedResponseIsRejected() throws {
        var parser = ResponseEventParser()
        try parser.line("data: {\"type\":\"response.completed\"}")
        #expect(throws: ChatGPTError.incomplete) { try parser.finish() }
    }


    @Test func verifiesSignatureAndRejectsTampering() throws {
        // Public fixture signed by a throwaway test key; never a real account token.
        let jwks = Data(#"{"keys":[{"kid":"synthetic-test-key","kty":"RSA","alg":"RS256","n":"qOzi71EITOoVCbs8qUrvcXQtNScQ1suxrtbRd89juAcUdHjQmySJ1u1ehTksimICnEIYo_Rx0aa9_B8pri89sd7G41HOfgXb8nCZ9kpk8-8kEN0IfvZ77pat1YptiqcjF7rSw2-IWXgALzHnqn0bLE01FXvqeDRTAsCQwBzYlA2qkuY9hpUBBOtGKOhzl3SSHGgcjqmAQvjyQipJS-9lqtvVpPdPH-v1r7AiDy6sekRyfJOt1Kf45M-UlBgP1nezMEQqHFi66zN-n6fr7LIbFTlru5s0U-XLuGTeNFW0OR6ElhXMNJtA4DL-2tZ7kyvKxTFk2jz8j0mC73GW2QIecw","e":"AQAB"}]}"#.utf8)
        let token = "eyJhbGciOiJSUzI1NiIsImtpZCI6InN5bnRoZXRpYy10ZXN0LWtleSJ9.eyJpc3MiOiJodHRwczovL2F1dGgub3BlbmFpLmNvbSIsImF1ZCI6InRlc3QtY2xpZW50Iiwic3ViIjoic3ludGhldGljLXVzZXIiLCJleHAiOjExMDAsIm5vbmNlIjoidGVzdC1ub25jZSJ9.oIbMlDNpl7Wbyg-v2K0eqSKLxbTYJ4cvtBi6DufAibMbOXr5BlJqX6Alxow7uS1DCHMJskEyJAsKYf01M32T73Hk0Dm4UFPI5rlJcVwY2qRzHhCo2aaFktC1p0IC_OVtMy3lcFYlYYDq2bqsSh5T2OWywJcUx1z92pzGubJHcs17xxivmIoGWuR13mG6aIyLPugsDt2KvvXj51d1wHY1jNozuL0zs0UE1pFJoYTuEobsJeBzQEpEkq6HrCdDxqn5xxk4gOYqEs8IMoFSOQuLTyXoY69ziDeOZ06x-isc4f1E_046ebowvCWLR32Lwizkgi5mH5-1WpHsru_AKzTQdQ"
        let identity = try ChatGPTIdentityVerifier.verifySignedToken(
            token, jwks: jwks, clientID: "test-client", nonce: "test-nonce",
            now: Date(timeIntervalSince1970: 1000)
        )
        #expect(identity.subject == "synthetic-user")
        var pieces = token.split(separator: ".").map(String.init)
        pieces[1] = OAuthSecurity.base64URL(Data(#"{"iss":"https://auth.openai.com","sub":"attacker","aud":"test-client","exp":1100,"nonce":"test-nonce"}"#.utf8))
        #expect(throws: ChatGPTError.invalidIdentity) {
            try ChatGPTIdentityVerifier.verifySignedToken(
                pieces.joined(separator: "."), jwks: jwks, clientID: "test-client",
                nonce: "test-nonce", now: Date(timeIntervalSince1970: 1000)
            )
        }
    }

    @Test func oauthFormEscapesReservedCharacters() {
        let encoded = String(data: ChatGPTHTTP.form(["code": "a+b &c=✓"]), encoding: .utf8)
        #expect(encoded == "code=a%2Bb%20%26c%3D%E2%9C%93")
    }

    @Test @MainActor func callbackRejectsWrongStateHostAndClient() throws {
        let base = "GET /auth/callback?state=expected&code=code&client_id=issued HTTP/1.1\r\nHost: 127.0.0.1:12345\r\n\r\n"
        let valid = try #require(OAuthCallbackListener.parse(base, port: 12345, state: "expected", clientID: "issued"))
        #expect(try valid.get().clientID == "issued")
        #expect(OAuthCallbackListener.parse(base, port: 12345, state: "wrong", clientID: "issued") == nil)
        #expect(OAuthCallbackListener.parse(base.replacingOccurrences(of: "Host: 127.0.0.1", with: "Host: attacker.example"), port: 12345, state: "expected", clientID: "issued") == nil)
        let mismatched = try #require(OAuthCallbackListener.parse(base, port: 12345, state: "expected", clientID: "other"))
        #expect(throws: ChatGPTError.invalidIdentity) { try mismatched.get() }
        let duplicate = base.replacingOccurrences(of: "state=expected", with: "state=expected&state=expected")
        #expect(OAuthCallbackListener.parse(duplicate, port: 12345, state: "expected", clientID: nil) == nil)
    }

    @Test func validatesIdentityClaimsAndAccountBinding() throws {
        let now = Date(timeIntervalSince1970: 1000)
        func claims(_ override: [String: Any] = [:]) throws -> Data {
            var values: [String: Any] = ["iss": "https://auth.openai.com", "sub": "person", "aud": "client", "nonce": "nonce", "exp": 1100]
            values.merge(override) { _, new in new }
            return try JSONSerialization.data(withJSONObject: values)
        }
        let verified = try ChatGPTIdentityVerifier.validateClaims(claims(), clientID: "client", nonce: "nonce", expectedSubject: "person", now: now)
        #expect(verified.subject == "person")
        let invalidClaims: [[String: Any]] = [["iss": "https://example.com"], ["aud": "wrong"], ["nonce": "wrong"], ["exp": 900], ["sub": "another"]]
        for changes in invalidClaims {
            #expect(throws: ChatGPTError.invalidIdentity) {
                try ChatGPTIdentityVerifier.validateClaims(claims(changes), clientID: "client", nonce: "nonce", expectedSubject: "person", now: now)
            }
        }
    }

    @Test(arguments: [NarrationStyle.simplified, .summary])
    @MainActor func queuePreservesOrderAndCachesByModel(style: NarrationStyle) async throws {
        let pipeline = NarrationPipeline()
        var spoken: [String] = []
        var calls = 0
        pipeline.rewrite = { text, _ in
            calls += 1
            try await Task.sleep(for: .milliseconds(5))
            return "Plain \(text)"
        }
        pipeline.speak = { spoken.append($0) }
        pipeline.enqueue(.init(text: "first", style: style, cacheScope: "account:modelA", fallback: true))
        pipeline.enqueue(.init(text: "second", style: .original, cacheScope: "account:modelA", fallback: true))
        pipeline.enqueue(.init(text: "first", style: style, cacheScope: "account:modelA", fallback: true))
        pipeline.enqueue(.init(text: "first", style: style, cacheScope: "account:modelB", fallback: true))
        try await waitUntil { spoken.count == 4 }
        #expect(spoken == ["Plain first", "second", "Plain first", "Plain first"])
        #expect(calls == 2)
    }

    @Test(arguments: [NarrationStyle.simplified, .summary])
    @MainActor func fallbackAndSkipDoNotBlockLaterMessages(style: NarrationStyle) async throws {
        let pipeline = NarrationPipeline()
        var spoken: [String] = []
        var errors: [String] = []
        pipeline.rewrite = { _, _ in throw ChatGPTError.usageLimit }
        pipeline.speak = { spoken.append($0) }
        pipeline.onError = { errors.append($0) }
        pipeline.enqueue(.init(text: "fallback", style: style, cacheScope: "m", fallback: true))
        pipeline.enqueue(.init(text: "skip", style: style, cacheScope: "m", fallback: false))
        pipeline.enqueue(.init(text: "original", style: .original, cacheScope: "m", fallback: false))
        try await waitUntil { spoken.count == 2 }
        #expect(spoken == ["fallback", "original"])
        #expect(errors.count == 2)
    }

    @Test(arguments: [NarrationStyle.simplified, .summary])
    @MainActor func stopDiscardsLateResultAndAllowsNewQueue(style: NarrationStyle) async throws {
        let pipeline = NarrationPipeline()
        var release: CheckedContinuation<String, Never>?
        var spoken: [String] = []
        pipeline.rewrite = { _, _ in await withCheckedContinuation { release = $0 } }
        pipeline.speak = { spoken.append($0) }
        pipeline.enqueue(.init(text: "old", style: style, cacheScope: "m", fallback: true))
        try await waitUntil { release != nil }
        pipeline.cancel()
        pipeline.enqueue(.init(text: "new", style: .original, cacheScope: "m", fallback: true))
        release?.resume(returning: "late result")
        try await waitUntil { spoken.count == 1 }
        #expect(spoken == ["new"])
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(condition())
    }
}

private final class HeaderlessRewriteProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                       httpVersion: "HTTP/2", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let stream = """
        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"All tests passed."}

        event: response.completed
        data: {"type":"response.completed"}

        """
        client?.urlProtocol(self, didLoad: Data(stream.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension SimplifiedNarrationTests {
    @Test(arguments: [NarrationStyle.simplified, .summary])
    func acceptsCompletedStreamWithoutContentType(style: NarrationStyle) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HeaderlessRewriteProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = ChatGPTInferenceService(session: session)
        let result = try await service.rewrite("The tests succeeded.", style: style, model: "gpt-6.1-sol",
                                                effort: .low, token: "fixture")
        #expect(result == "All tests passed.")
    }
}
