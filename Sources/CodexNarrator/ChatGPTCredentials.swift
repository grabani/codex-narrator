import CryptoKit
import Foundation
import Security

struct ChatGPTCredentialStore {
    struct State: Codable {
        var hostID = "urn:uuid:\(UUID().uuidString.lowercased())"
        var profiles: [ChatGPTProfile] = []
        var activeID: String?
    }

    private let service = "com.local.CodexNarrator.ChatGPT"
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: "connections"]
    }

    func load() throws -> State {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return State() }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ChatGPTError.message("Could not read ChatGPT credentials from Keychain. Unlock your login keychain and reopen Narrator.")
        }
        return try JSONDecoder().decode(State.self, from: data)
    }

    func save(_ state: State) throws {
        let data = try JSONEncoder().encode(state)
        let attributes: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw ChatGPTError.message("Could not save ChatGPT credentials securely in Keychain.")
        }
    }
}

enum OAuthSecurity {
    static func randomValue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ChatGPTError.message("Could not prepare secure sign-in. Please try again.")
        }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ value: String) -> Data? {
        var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text)
    }

    static func challenge(_ verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
}

struct VerifiedChatGPTIdentity: Sendable {
    let subject: String
    let email: String?
}

// Validates RS256 ID tokens with Apple's Security framework and OpenAI's
// published keys. No unverified JWT claim is used as an account identity.
struct ChatGPTIdentityVerifier: Sendable {
    let session: URLSession

    func verify(_ token: String, clientID: String, nonce: String?, expectedSubject: String? = nil) async throws -> VerifiedChatGPTIdentity {
        let (data, response) = try await session.data(from: URL(string: "https://auth.openai.com/.well-known/jwks.json")!)
        try ChatGPTHTTP.validate(response, data: data)
        return try Self.verifySignedToken(token, jwks: data, clientID: clientID, nonce: nonce, expectedSubject: expectedSubject)
    }

    static func verifySignedToken(_ token: String, jwks: Data, clientID: String, nonce: String?, expectedSubject: String? = nil, now: Date = Date()) throws -> VerifiedChatGPTIdentity {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let headerData = OAuthSecurity.decode(parts[0]),
              let claimsData = OAuthSecurity.decode(parts[1]),
              let signature = OAuthSecurity.decode(parts[2]),
              let header = try JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              header["alg"] as? String == "RS256",
              let kid = header["kid"] as? String else { throw ChatGPTError.invalidIdentity }

        struct KeySet: Decodable { let keys: [JWK] }
        struct JWK: Decodable {
            let kid: String?
            let kty: String
            let alg: String?
            let use: String?
            let n: String?
            let e: String?
        }
        let keys = try JSONDecoder().decode(KeySet.self, from: jwks)
        guard let jwk = keys.keys.first(where: { $0.kid == kid && $0.kty == "RSA" && ($0.alg == nil || $0.alg == "RS256") && ($0.use == nil || $0.use == "sig") }),
              let n = jwk.n.flatMap(OAuthSecurity.decode),
              let e = jwk.e.flatMap(OAuthSecurity.decode) else { throw ChatGPTError.invalidIdentity }

        let keyData = der(0x30, integer(n) + integer(e))
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                         kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data("\(parts[0]).\(parts[1])".utf8) as CFData,
                                    signature as CFData, nil) else { throw ChatGPTError.invalidIdentity }
        return try Self.validateClaims(claimsData, clientID: clientID, nonce: nonce, expectedSubject: expectedSubject, now: now)
    }

    static func validateClaims(_ data: Data, clientID: String, nonce: String?, expectedSubject: String?, now: Date = Date()) throws -> VerifiedChatGPTIdentity {
        guard let claims = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              claims["iss"] as? String == ChatGPTHTTP.issuer,
              let subject = claims["sub"] as? String, !subject.isEmpty,
              let expiry = claims["exp"] as? Double, expiry > now.timeIntervalSince1970 else { throw ChatGPTError.invalidIdentity }
        let audiences = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard audiences.contains(clientID) else { throw ChatGPTError.invalidIdentity }
        if audiences.count > 1 || claims["azp"] != nil {
            guard claims["azp"] as? String == clientID else { throw ChatGPTError.invalidIdentity }
        }
        if let nonce, claims["nonce"] as? String != nonce { throw ChatGPTError.invalidIdentity }
        if let expectedSubject, expectedSubject != subject { throw ChatGPTError.invalidIdentity }
        if let notBefore = claims["nbf"] as? Double, notBefore > now.timeIntervalSince1970 + 30 { throw ChatGPTError.invalidIdentity }
        return VerifiedChatGPTIdentity(subject: subject, email: claims["email"] as? String)
    }

    private static func integer(_ bytes: Data) -> Data {
        var value = bytes
        while value.count > 1 && value.first == 0 { value.removeFirst() }
        if let first = value.first, first >= 0x80 { value.insert(0, at: value.startIndex) }
        return der(0x02, value)
    }

    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        var length = content.count
        var encoded: [UInt8] = []
        repeat { encoded.insert(UInt8(length & 0xff), at: 0); length >>= 8 } while length > 0
        let prefix = content.count < 128 ? [UInt8(content.count)] : [UInt8(0x80 | encoded.count)] + encoded
        return Data([tag] + prefix) + content
    }
}
