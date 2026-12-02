import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// Sign-in with a Microsoft account (personal, work or school) using OAuth 2.0 with PKCE.
/// Read-only access to To Do (Tasks.Read). The refresh token is kept in the iPhone's Keychain; nothing is sent to us.
@MainActor
final class MicrosoftAuth: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    /// The app's public client ID from its Microsoft app registration (not a secret).
    static let clientID: String = Bundle.main.object(forInfoDictionaryKey: "MSClientID") as? String ?? ""
    static let redirect = "com.sithewok.movetoreminders://auth"
    static let scopes = "offline_access Tasks.Read User.Read"
    private static let authority = "https://login.microsoftonline.com/common/oauth2/v2.0"
    private static let keychainKey = "ms-refresh-token"

    @Published private(set) var isSignedIn = false
    private var accessToken: String?
    private var expiry = Date.distantPast
    private var session: ASWebAuthenticationSession?
    private var refreshing: Task<Void, Error>?

    override init() {
        super.init()
        isSignedIn = Keychain.read(Self.keychainKey) != nil
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    func signIn() async throws {
        guard !Self.clientID.isEmpty, !Self.clientID.contains("PENDING") else { throw AuthError.notConfigured }
        let verifier = Self.randomURLSafe(32)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomURLSafe(16)
        var url = URLComponents(string: Self.authority + "/authorize")!
        url.queryItems = [
            .init(name: "client_id", value: Self.clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "response_mode", value: "query"),
            .init(name: "scope", value: Self.scopes),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "prompt", value: "select_account"),
        ]
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            var resumed = false   // the completion handler and a failed start() must not both resume
            let finish: (Result<URL, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                cont.resume(with: result)
            }
            let s = ASWebAuthenticationSession(url: url.url!, callbackURLScheme: "com.sithewok.movetoreminders") { url, error in
                DispatchQueue.main.async {
                    if let url { finish(.success(url)) } else { finish(.failure(error ?? AuthError.cancelled)) }
                }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = true
            session = s
            if !s.start() { finish(.failure(AuthError.cancelled)) }
        }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let err = items.first(where: { $0.name == "error_description" })?.value { throw AuthError.microsoft(err) }
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else { throw AuthError.cancelled }
        try await redeem([
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect, "code_verifier": verifier,
        ])
    }

    func signOut() {
        Keychain.delete(Self.keychainKey)
        accessToken = nil
        expiry = .distantPast
        isSignedIn = false
    }

    /// A valid access token, refreshed when needed.
    func token(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let accessToken, expiry > Date().addingTimeInterval(60) { return accessToken }
        if let refreshing { try await refreshing.value }   // share one refresh between callers
        else {
            guard let refresh = Keychain.read(Self.keychainKey) else { isSignedIn = false; throw AuthError.signedOut }
            let job = Task { try await redeem(["grant_type": "refresh_token", "refresh_token": refresh]) }
            refreshing = job
            defer { refreshing = nil }
            try await job.value
        }
        guard let accessToken else { throw AuthError.signedOut }
        return accessToken
    }

    private func redeem(_ fields: [String: String]) async throws {
        var form = fields
        form["client_id"] = Self.clientID
        form["scope"] = Self.scopes
        var req = URLRequest(url: URL(string: Self.authority + "/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\(Self.formEncode($0.value))" }.joined(separator: "&").data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let reply = try? JSONDecoder().decode(TokenReply.self, from: data) else {
            throw AuthError.microsoft("Couldn't reach Microsoft. Check your connection and try again.")
        }
        guard let access = reply.access_token else {
            // Only a rejected refresh token means "signed out"; a passing server error doesn't.
            if fields["grant_type"] == "refresh_token", reply.error == "invalid_grant" { signOut() }
            throw AuthError.microsoft(reply.error_description ?? "Microsoft didn't accept the sign-in.")
        }
        accessToken = access
        expiry = Date().addingTimeInterval(TimeInterval(reply.expires_in ?? 3600))
        if let refresh = reply.refresh_token { Keychain.save(Self.keychainKey, refresh) }
        isSignedIn = true
    }

    private struct TokenReply: Decodable {
        let access_token: String?
        let refresh_token: String?
        let expires_in: Int?
        let error: String?
        let error_description: String?
    }

    private static func randomURLSafe(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URL
    }

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

enum AuthError: LocalizedError {
    case notConfigured, cancelled, signedOut, microsoft(String)
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "This build isn't set up for Microsoft sign-in yet."
        case .cancelled: return "Sign-in was cancelled."
        case .signedOut: return "Please sign in to Microsoft again."
        case .microsoft(let why): return why
        }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Minimal Keychain storage for one string per key (this device only).
enum Keychain {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.sithewok.movetoreminders", kSecAttrAccount as String: key]
    }
    static func save(_ key: String, _ value: String) {
        delete(key)
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
    static func read(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func delete(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
}
