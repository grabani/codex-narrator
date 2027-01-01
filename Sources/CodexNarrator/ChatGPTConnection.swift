import AppKit
import Combine
import Foundation

@MainActor
final class ChatGPTConnection: ObservableObject {
    @Published private(set) var profiles: [ChatGPTProfile] = []
    @Published private(set) var activeID: String?
    @Published private(set) var models: [ChatGPTModel] = []
    @Published private(set) var isBusy = false
    @Published private(set) var isSigningIn = false
    @Published private(set) var isRefreshing = false
    var onConfigurationChange: (() -> Void)?
    @Published private(set) var errorMessage: String?
    @Published private(set) var requestsPaused = false
    @Published var selectedModelID = "" {
        didSet {
            guard oldValue != selectedModelID else { return }
            onConfigurationChange?()
            guard let activeID else { return }
            var choices = UserDefaults.standard.dictionary(forKey: "chatGPTModels") as? [String: String] ?? [:]
            choices[activeID] = selectedModelID
            UserDefaults.standard.set(choices, forKey: "chatGPTModels")
        }
    }

    @Published private var efforts = UserDefaults.standard.dictionary(forKey: "narrationReasoningByAccount")
        as? [String: [String: String]] ?? [:]

    var reasoningEffort: NarrationEffort {
        get {
            guard let activeID, let value = efforts[activeID]?[selectedModelID] else { return .automatic }
            return NarrationEffort(rawValue: value) ?? .automatic
        }
        set {
            guard let activeID, !selectedModelID.isEmpty, newValue != reasoningEffort else { return }
            onConfigurationChange?()
            efforts[activeID, default: [:]][selectedModelID] = newValue.rawValue
            UserDefaults.standard.set(efforts, forKey: "narrationReasoningByAccount")
        }
    }

    var activeProfile: ChatGPTProfile? { profiles.first { $0.id == activeID } }
    var canRewrite: Bool {
        activeProfile?.canUsePlan == true && !selectedModelID.isEmpty && !requestsPaused
            && models.contains { $0.id == selectedModelID }
    }

    private let store = ChatGPTCredentialStore()
    private var state = ChatGPTCredentialStore.State()
    private let session = ChatGPTHTTP.session()
    private let inference = ChatGPTInferenceService()
    private var operation: Task<Void, Never>?
    private var refreshTask: Task<ChatGPTProfile, any Error>?
    private var callbackListener: OAuthCallbackListener?
    private var credentialLoadFailed = false
    private var revision = 0

    init() {
        do {
            state = try store.load()
            profiles = state.profiles
            activeID = state.activeID
            selectedModelID = savedModel()
        } catch {
            credentialLoadFailed = true
            errorMessage = "ChatGPT connections could not be loaded from Keychain. Unlock your login keychain and reopen Narrator."
        }
    }

    func restoreModels() {
        if activeProfile?.canUsePlan == true { refreshModels() }
    }

    func selectProfile(_ id: String) {
        guard !isBusy, !isRefreshing, profiles.contains(where: { $0.id == id }) else { return }
        onConfigurationChange?()
        revision += 1
        refreshTask?.cancel()
        refreshTask = nil
        state.activeID = id
        activeID = id
        models = []
        selectedModelID = savedModel()
        requestsPaused = false
        errorMessage = nil
        do { try store.save(state) } catch { errorMessage = "Could not save the selected ChatGPT account in Keychain." }
        restoreModels()
    }

    func connect(newAccount: Bool = false) {
        guard !isBusy, !isRefreshing, !credentialLoadFailed else { return }
        let existing = newAccount ? nil : activeProfile
        onConfigurationChange?()
        isBusy = true
        isSigningIn = true
        errorMessage = nil
        revision += 1
        refreshTask?.cancel()
        refreshTask = nil
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isBusy = false; self.isSigningIn = false; self.operation = nil }
            do {
                try await self.authorize(existing)
                self.requestsPaused = false
                if self.activeProfile?.canUsePlan == true {
                    try await self.loadModels()
                } else { self.errorMessage = ChatGPTError.permission.localizedDescription }
            } catch is CancellationError {
                self.errorMessage = "ChatGPT sign-in cancelled."
            } catch {
                self.report(error)
            }
        }
    }

    func cancelSignIn() {
        operation?.cancel()
        callbackListener?.cancel()
    }

    func refreshModels() {
        guard !isBusy, !isRefreshing, !credentialLoadFailed, activeProfile?.canUsePlan == true else { return }
        isBusy = true
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isBusy = false; self.operation = nil }
            do { try await self.loadModels(); self.errorMessage = nil }
            catch { self.report(error) }
        }
    }

    func resumeRequests() {
        requestsPaused = false
        errorMessage = nil
        refreshModels()
    }

    func signOut() {
        guard !isBusy, !isRefreshing, let profile = activeProfile else { return }
        onConfigurationChange?()
        revision += 1
        requestsPaused = true
        refreshTask?.cancel()
        refreshTask = nil
        isBusy = true
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isBusy = false; self.operation = nil }
            var confirmed = profile.refreshToken == nil
            if let token = profile.refreshToken {
                for attempt in 0..<2 {
                    do {
                        try await self.revoke(token: token, clientID: profile.id)
                        confirmed = true
                        break
                    } catch {
                        if attempt == 0 { try? await Task.sleep(for: .seconds(1)) }
                    }
                }
            }
            var cleared = profile
            cleared.clearTokens()
            do { try self.replace(cleared) }
            catch { self.errorMessage = "Could not clear Keychain credentials. Reopen Narrator and sign out again."; return }
            self.models = []
            self.errorMessage = confirmed ? nil : "Signed out locally. Remote revocation was not confirmed; disconnect Narrator in ChatGPT Settings → Usage."
        }
    }

    func rewrite(_ text: String, style: NarrationStyle) async throws -> String {
        guard style != .original else { return text }
        guard !isSigningIn else { throw ChatGPTError.message("Finish ChatGPT sign-in before rewriting messages.") }
        guard !requestsPaused else { throw ChatGPTError.message(errorMessage ?? "AI requests are paused. Select Resume AI requests.") }
        guard let id = activeID, activeProfile?.canUsePlan == true else { throw ChatGPTError.permission }
        guard text.utf8.count <= 200_000 else {
            throw ChatGPTError.message("This message is too long for AI narration. Use Read original for the complete text.")
        }
        let model = selectedModelID
        let effort = reasoningEffort
        guard models.contains(where: { $0.id == model }) else {
            throw ChatGPTError.message("Choose an available ChatGPT model first.")
        }
        let generation = revision
        do {
            let token = try await accessToken()
            try Task.checkCancellation()
            guard generation == revision, activeID == id else { throw CancellationError() }
            let result = try await inference.rewrite(text, style: style, model: model, effort: effort, token: token)
            try Task.checkCancellation()
            guard generation == revision, activeID == id else { throw CancellationError() }
            return result
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            report(error)
            throw error
        }
    }

    private func savedModel() -> String {
        let choices = UserDefaults.standard.dictionary(forKey: "chatGPTModels") as? [String: String] ?? [:]
        return activeID.flatMap { choices[$0] } ?? ""
    }

    private func report(_ error: any Error) {
        if let error = error as? ChatGPTError {
            errorMessage = error.localizedDescription
            if error.pausesRequests { requestsPaused = true }
        } else {
            errorMessage = "Could not contact ChatGPT. Check your internet connection and try again."
        }
    }

    private func loadModels() async throws {
        let id = activeID
        let token = try await accessToken()
        let catalog = try await inference.models(token: token)
        try Task.checkCancellation()
        guard id == activeID else { throw CancellationError() }
        models = catalog
        if !catalog.contains(where: { $0.id == selectedModelID }) {
            // Require an explicit choice rather than silently using another model.
            selectedModelID = ""
        }
        if catalog.isEmpty { throw ChatGPTError.message("No models are available for this ChatGPT connection. Reconnect or try another account.") }
    }

    private func replace(_ profile: ChatGPTProfile, activate: Bool = false) throws {
        var updated = state
        if let index = updated.profiles.firstIndex(where: { $0.id == profile.id }) { updated.profiles[index] = profile }
        else { updated.profiles.append(profile) }
        if activate { updated.activeID = profile.id }
        try store.save(updated)
        if updated.activeID != state.activeID { onConfigurationChange?() }
        state = updated
        profiles = updated.profiles
        activeID = updated.activeID
    }

    private func authorize(_ existing: ChatGPTProfile?) async throws {
        // Persist this installation's stable ID before opening the browser.
        try store.save(state)
        let verifier = try OAuthSecurity.randomValue()
        let nonce = try OAuthSecurity.randomValue()
        let stateValue = try OAuthSecurity.randomValue()
        let listener = OAuthCallbackListener(state: stateValue, clientID: existing?.id)
        callbackListener = listener
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(600)) } catch { return }
            listener.cancel()
        }
        defer { timeout.cancel(); listener.cancel(); callbackListener = nil }
        let redirect = try await listener.start()
        try Task.checkCancellation()
        var url = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
        var values: [String: String] = [
            "client_id": existing?.id ?? "dynamic_agent_client", "ext_agent_host_id": state.hostID,
            "response_type": "code", "redirect_uri": redirect.absoluteString,
            "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "resource": ChatGPTHTTP.resource, "state": stateValue, "nonce": nonce,
            "code_challenge_method": "S256", "code_challenge": OAuthSecurity.challenge(verifier)
        ]
        if let existing {
            values["id_token_hint"] = existing.idToken
            values["login_hint"] = existing.email
            if !existing.canUsePlan { values["prompt"] = "consent" }
        } else { values["agent_name_hint"] = "Codex Narrator" }
        url.queryItems = values.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let authorizationURL = url.url, NSWorkspace.shared.open(authorizationURL) else {
            throw ChatGPTError.message("Could not open your browser for ChatGPT sign-in.")
        }
        let returned = try await listener.wait()
        try Task.checkCancellation()
        // Save the issued client before exchange; an expired code must not create
        // a second registration on the next attempt.
        let retained = existing ?? profiles.first { $0.id == returned.clientID }
        var profile = retained ?? ChatGPTProfile(id: returned.clientID, label: "Connection \(profiles.count + 1)")
        try replace(profile)
        let tokens = try await tokenRequest([
            "grant_type": "authorization_code", "client_id": returned.clientID,
            "code": returned.code, "code_verifier": verifier,
            "redirect_uri": redirect.absoluteString, "resource": ChatGPTHTTP.resource
        ])
        guard let idToken = tokens.idToken else { throw ChatGPTError.invalidIdentity }
        let identity = try await ChatGPTIdentityVerifier(session: session).verify(
            idToken, clientID: returned.clientID, nonce: nonce, expectedSubject: retained?.subject
        )
        try Task.checkCancellation()
        profile.subject = identity.subject
        profile.email = identity.email
        profile = try applying(tokens, to: profile, refreshing: false)
        try replace(profile, activate: true)
        models = []
        selectedModelID = savedModel()
    }

    private func accessToken() async throws -> String {
        guard let profile = activeProfile, profile.canUsePlan else { throw ChatGPTError.permission }
        if let token = profile.accessToken, let expiry = profile.expiresAt, expiry.timeIntervalSinceNow > 60 { return token }
        if let refreshTask { return try await refreshTask.value.accessToken.unwrap() }
        let generation = revision
        let task = Task { @MainActor [self] () async throws -> ChatGPTProfile in
            guard let refreshToken = profile.refreshToken else { throw ChatGPTError.authentication }
            let tokens = try await tokenRequest([
                "grant_type": "refresh_token", "client_id": profile.id,
                "refresh_token": refreshToken, "resource": ChatGPTHTTP.resource
            ])
            if let idToken = tokens.idToken {
                _ = try await ChatGPTIdentityVerifier(session: session).verify(
                    idToken, clientID: profile.id, nonce: nil, expectedSubject: profile.subject
                )
            }
            try Task.checkCancellation()
            guard generation == revision, activeID == profile.id else { throw CancellationError() }
            let updated = try applying(tokens, to: profile, refreshing: true)
            try replace(updated)
            return updated
        }
        refreshTask = task
        isRefreshing = true
        defer {
            if generation == revision { refreshTask = nil }
            isRefreshing = false
        }
        return try await task.value.accessToken.unwrap()
    }

    private func applying(_ tokens: OAuthTokens, to profile: ChatGPTProfile, refreshing: Bool) throws -> ChatGPTProfile {
        guard tokens.tokenType.lowercased() == "bearer", !tokens.accessToken.isEmpty, tokens.expiresIn > 0,
              let refresh = tokens.refreshToken, !refresh.isEmpty else { throw ChatGPTError.authentication }
        var updated = profile
        updated.accessToken = tokens.accessToken
        updated.refreshToken = refresh
        updated.idToken = tokens.idToken ?? profile.idToken
        updated.expiresAt = Date().addingTimeInterval(tokens.expiresIn)
        updated.scopes = tokens.scope.map { $0.split(separator: " ").map(String.init) } ?? (refreshing ? profile.scopes : [])
        return updated
    }

    private func tokenRequest(_ values: [String: String]) async throws -> OAuthTokens {
        var request = URLRequest(url: URL(string: "https://auth.openai.com/api/accounts/oauth/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = ChatGPTHTTP.form(values)
        let (data, response) = try await session.data(for: request)
        try ChatGPTHTTP.validate(response, data: data)
        return try JSONDecoder().decode(OAuthTokens.self, from: data)
    }

    private func revoke(token: String, clientID: String) async throws {
        let (data, response) = try await session.data(from: URL(string: "https://auth.openai.com/.well-known/openid-configuration")!)
        try ChatGPTHTTP.validate(response, data: data)
        struct Discovery: Decodable { let revocation_endpoint: String }
        let endpoint = try JSONDecoder().decode(Discovery.self, from: data).revocation_endpoint
        guard let url = URL(string: endpoint), url.scheme == "https", url.host == "auth.openai.com",
              url.user == nil, url.password == nil, url.port == nil else { throw ChatGPTError.invalidIdentity }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = ChatGPTHTTP.form(["token": token, "token_type_hint": "refresh_token", "client_id": clientID])
        let (body, result) = try await session.data(for: request)
        try ChatGPTHTTP.validate(result, data: body)
    }
}

private extension Optional where Wrapped == String {
    func unwrap() throws -> String {
        guard let self, !self.isEmpty else { throw ChatGPTError.authentication }
        return self
    }
}
