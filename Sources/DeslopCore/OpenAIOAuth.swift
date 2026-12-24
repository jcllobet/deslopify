import CryptoKit
import Foundation
import Network
import Security

public struct OpenAIAccount: Codable, Equatable, Sendable {
    public var clientId: String
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var email: String?
    public var selectedModel: String?
}

public enum OpenAIOAuthError: LocalizedError, Sendable {
    case notSignedIn
    case missingPlanScope
    case accessDenied
    case invalidState
    case callbackTimeout
    case tokenExchangeFailed(String)
    case inferenceFailed(String)
    case usageLimitExceeded(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "Not signed in to ChatGPT."
        case .missingPlanScope: "ChatGPT plan usage permission was not granted. Sign in again and allow plan usage."
        case .accessDenied: "Sign in with ChatGPT was cancelled."
        case .invalidState: "OAuth state mismatch. Please try signing in again."
        case .callbackTimeout: "Timed out waiting for browser sign-in."
        case .tokenExchangeFailed(let msg): "OpenAI sign-in failed: \(msg)"
        case .inferenceFailed(let msg): "OpenAI rewrite failed: \(msg)"
        case .usageLimitExceeded(let msg): "ChatGPT plan limit reached: \(msg)"
        }
    }
}

/// Official OpenAI "Sign in with ChatGPT" dynamic-registration OAuth 2.0 + PKCE client for local desktop apps.
///
/// Implements https://developers.openai.com/siwc/token-sharing-open-source:
/// - First sign-in uses `client_id=dynamic_agent_client` + stable `ext_agent_host_id` + `agent_name_hint=Deslopify`.
/// - Stores tokens in macOS Keychain and calls `https://api.openai.com/v1/responses` (`store: false, stream: true`).
public final class OpenAIOAuth: @unchecked Sendable {
    public static let shared = OpenAIOAuth()

    private static let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    private static let tokenURL = "https://auth.openai.com/api/accounts/oauth/token"
    private static let modelsURL = "https://api.openai.com/v1/models"
    private static let responsesURL = "https://api.openai.com/v1/responses"
    private static let resourceURI = "https://api.openai.com/v1"
    private static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    private static let hostIdKey = "deslopify.siwc.hostId"
    private static let keychainService = "com.jcllobet.deslopify.openai-oauth"
    private static let keychainAccount = "chatgpt-account"

    private let lock = NSLock()
    private var activeListener: NWListener?

    public var account: OpenAIAccount? {
        lock.lock()
        defer { lock.unlock() }
        return loadFromKeychain()
    }

    public var isSignedIn: Bool { account != nil }

    public var hostId: String {
        if let existing = UserDefaults.standard.string(forKey: Self.hostIdKey), !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString.lowercased()
        UserDefaults.standard.set(fresh, forKey: Self.hostIdKey)
        return fresh
    }

    public func signOut() {
        lock.lock()
        defer { lock.unlock() }
        deleteFromKeychain()
    }

    public func selectModel(_ slug: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var acc = loadFromKeychain() else { return }
        acc.selectedModel = slug
        saveToKeychain(acc)
    }

    /// Starts the loopback OAuth callback listener, invokes `openBrowser(url)`, waits for authorization,
    /// exchanges the code for tokens, fetches available models, and saves the account in Keychain.
    public func signIn(
        openBrowser: @escaping (URL) -> Void,
        completion: @escaping (Result<OpenAIAccount, OpenAIOAuthError>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.signInSync(openBrowser: { url in DispatchQueue.main.async { openBrowser(url) } })
            DispatchQueue.main.async { completion(result) }
        }
    }

    public func cancelPendingSignIn() {
        lock.lock()
        let listener = activeListener
        activeListener = nil
        lock.unlock()
        listener?.cancel()
    }

    private func signInSync(openBrowser: @escaping @Sendable (URL) -> Void) -> Result<OpenAIAccount, OpenAIOAuthError> {
        let verifier = randomBase64URL(bytes: 32)
        let challenge = sha256Base64URL(verifier)
        let state = randomBase64URL(bytes: 24)
        let nonce = randomBase64URL(bytes: 24)
        let existingClientId = account?.clientId
        let initialClientId = existingClientId ?? "dynamic_agent_client"

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: params) else {
            return .failure(.tokenExchangeFailed("Could not open local callback port."))
        }

        let readySem = DispatchSemaphore(value: 0)
        let callbackSem = DispatchSemaphore(value: 0)
        let callbackQueue = DispatchQueue(label: "com.jcllobet.deslopify.siwc-callback")
        var boundPort: UInt16 = 0
        var callbackQuery: [String: String]?

        listener.stateUpdateHandler = { st in
            switch st {
            case .ready:
                boundPort = listener.port?.rawValue ?? 0
                readySem.signal()
            case .failed, .cancelled:
                readySem.signal()
                callbackSem.signal()
            default:
                break
            }
        }

        listener.newConnectionHandler = { conn in
            conn.start(queue: callbackQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                defer { conn.cancel() }
                guard let data, let text = String(data: data, encoding: .utf8),
                      let firstLine = text.components(separatedBy: "\r\n").first else { return }
                let parts = firstLine.split(separator: " ")
                guard parts.count >= 2 else { return }
                let rawPath = String(parts[1])
                guard rawPath.hasPrefix("/auth/callback") else {
                    let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in })
                    return
                }
                let comps = URLComponents(string: "http://127.0.0.1\(rawPath)")
                var q: [String: String] = [:]
                for item in comps?.queryItems ?? [] {
                    if let v = item.value { q[item.name] = v }
                }
                callbackQuery = q
                let ok = q["error"] == nil && q["code"] != nil
                let html = ok
                    ? "<!doctype html><meta charset=utf-8><title>Deslopify</title><body style='font:16px -apple-system,sans-serif;display:grid;place-items:center;height:90vh;color:#111'><div style='text-align:center'><div style='width:52px;height:52px;border-radius:14px;background:#f27405;color:#fff;font:700 30px/52px -apple-system,sans-serif;margin:0 auto 14px'>D</div><h2 style='margin:0 0 6px'>Connected to ChatGPT</h2><p style='color:#666;margin:0'>You can close this tab and return to Deslopify.</p></div></body>"
                    : "<!doctype html><meta charset=utf-8><title>Deslopify</title><body style='font:16px -apple-system,sans-serif;display:grid;place-items:center;height:90vh;color:#111'><div style='text-align:center'><h2>Sign-in did not complete</h2><p style='color:#666'>Return to Deslopify to try again.</p></div></body>"
                let body = Data(html.utf8)
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                var payload = Data(resp.utf8)
                payload.append(body)
                conn.send(content: payload, completion: .contentProcessed { _ in
                    callbackSem.signal()
                })
            }
        }

        lock.lock()
        activeListener?.cancel()
        activeListener = listener
        lock.unlock()

        listener.start(queue: callbackQueue)
        _ = readySem.wait(timeout: .now() + 5)
        guard boundPort > 0 else {
            listener.cancel()
            return .failure(.tokenExchangeFailed("Could not bind loopback callback port."))
        }

        let redirectURI = "http://127.0.0.1:\(boundPort)/auth/callback"
        var urlComps = URLComponents(string: Self.authorizeURL)!
        urlComps.queryItems = [
            URLQueryItem(name: "client_id", value: initialClientId),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "resource", value: Self.resourceURI),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "ext_agent_host_id", value: hostId),
            URLQueryItem(name: "agent_name_hint", value: "Deslopify"),
        ]
        guard let authURL = urlComps.url else {
            listener.cancel()
            return .failure(.tokenExchangeFailed("Invalid authorization URL."))
        }

        openBrowser(authURL)
        let waited = callbackSem.wait(timeout: .now() + 240)
        listener.cancel()
        lock.lock()
        if activeListener === listener { activeListener = nil }
        lock.unlock()

        guard waited == .success, let query = callbackQuery else {
            return .failure(.callbackTimeout)
        }
        guard query["state"] == state else {
            return .failure(.invalidState)
        }
        if let err = query["error"] {
            return .failure(err == "access_denied" ? .accessDenied : .tokenExchangeFailed(query["error_description"] ?? err))
        }
        guard let code = query["code"], !code.isEmpty else {
            return .failure(.tokenExchangeFailed("Missing authorization code."))
        }

        let issuedClientId = query["client_id"] ?? existingClientId
        guard let clientId = issuedClientId, !clientId.isEmpty, clientId != "dynamic_agent_client" else {
            return .failure(.tokenExchangeFailed("Missing issued client_id from OpenAI callback."))
        }

        let exchanged = exchangeCode(clientId: clientId, code: code, verifier: verifier, redirectURI: redirectURI)
        guard case .success(var account) = exchanged else { return exchanged }

        if let models = fetchAvailableModels(accessToken: account.accessToken), let preferred = pickDefaultModel(from: models) {
            account.selectedModel = preferred
        }
        lock.lock()
        saveToKeychain(account)
        lock.unlock()
        return .success(account)
    }

    private func exchangeCode(clientId: String, code: String, verifier: String, redirectURI: String) -> Result<OpenAIAccount, OpenAIOAuthError> {
        let fields = [
            "grant_type": "authorization_code",
            "client_id": clientId,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirectURI,
            "resource": Self.resourceURI,
        ]
        return postTokenRequest(fields: fields, clientId: clientId, fallbackRefresh: nil, fallbackEmail: nil)
    }

    private func refreshIfNeeded() -> Result<OpenAIAccount, OpenAIOAuthError> {
        guard let current = account else { return .failure(.notSignedIn) }
        if current.expiresAt.timeIntervalSinceNow > 90 {
            return .success(current)
        }
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            return .success(current)
        }
        let fields = [
            "grant_type": "refresh_token",
            "client_id": current.clientId,
            "refresh_token": refreshToken,
            "resource": Self.resourceURI,
        ]
        let refreshed = postTokenRequest(
            fields: fields,
            clientId: current.clientId,
            fallbackRefresh: refreshToken,
            fallbackEmail: current.email,
            fallbackModel: current.selectedModel
        )
        if case .success(let updated) = refreshed {
            lock.lock()
            saveToKeychain(updated)
            lock.unlock()
        }
        return refreshed
    }

    private func postTokenRequest(
        fields: [String: String],
        clientId: String,
        fallbackRefresh: String?,
        fallbackEmail: String?,
        fallbackModel: String? = nil
    ) -> Result<OpenAIAccount, OpenAIOAuthError> {
        var req = URLRequest(url: URL(string: Self.tokenURL)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode(fields).data(using: .utf8)

        guard let (data, status) = syncHTTP(req) else {
            return .failure(.tokenExchangeFailed("Network error contacting auth.openai.com."))
        }
        guard status >= 200 && status < 300 else {
            let body = String(decoding: data, as: UTF8.self)
            return .failure(.tokenExchangeFailed("HTTP \(status): \(body.prefix(180))"))
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            return .failure(.tokenExchangeFailed("Invalid token response."))
        }

        let grantedScopes = extractScopes(from: json)
        if !grantedScopes.isEmpty && !grantedScopes.contains("chatgpt.tokens.use.direct") {
            return .failure(.missingPlanScope)
        }

        let expiresIn = (json["expires_in"] as? Double) ?? Double(json["expires_in"] as? Int ?? 3600)
        let refresh = (json["refresh_token"] as? String) ?? fallbackRefresh
        let email = (json["id_token"] as? String).flatMap(extractEmailFromJWT) ?? fallbackEmail
        let account = OpenAIAccount(
            clientId: clientId,
            accessToken: accessToken,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(expiresIn),
            email: email,
            selectedModel: fallbackModel
        )
        return .success(account)
    }

    public func fetchAvailableModels(accessToken: String? = nil) -> [(slug: String, displayName: String)]? {
        let token: String
        if let accessToken {
            token = accessToken
        } else if case .success(let acc) = refreshIfNeeded() {
            token = acc.accessToken
        } else {
            return nil
        }
        var req = URLRequest(url: URL(string: Self.modelsURL)!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, status) = syncHTTP(req), status >= 200 && status < 300,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let models = json["models"] as? [[String: Any]] {
            let list = models.compactMap { item -> (String, String)? in
                if let vis = item["visibility"] as? String, vis != "list" { return nil }
                guard let slug = item["slug"] as? String else { return nil }
                let display = (item["display_name"] as? String) ?? slug
                return (slug, display)
            }
            if !list.isEmpty { return list }
        }
        if let items = json["data"] as? [[String: Any]] {
            return items.compactMap { ($0["id"] as? String).map { ($0, $0) } }
        }
        return nil
    }

    private func pickDefaultModel(from models: [(slug: String, displayName: String)]) -> String? {
        if let fast = models.first(where: { $0.slug.contains("mini") || $0.slug.contains("spark") }) {
            return fast.slug
        }
        return models.first?.slug
    }

    /// Calls `POST https://api.openai.com/v1/responses` with `store: false, stream: true` per OpenAI SIWC spec.
    public func completeStreaming(instructions: String, prompt: String, task: RewriteTask) -> Result<String, OpenAIOAuthError> {
        let accountResult = refreshIfNeeded()
        guard case .success(let acc) = accountResult else {
            if case .failure(let err) = accountResult { return .failure(err) }
            return .failure(.notSignedIn)
        }
        guard !task.cancelled else { return .failure(.inferenceFailed("Cancelled.")) }

        var model = acc.selectedModel
        if model == nil || model?.isEmpty == true {
            if let list = fetchAvailableModels(accessToken: acc.accessToken), let picked = pickDefaultModel(from: list) {
                model = picked
                selectModel(picked)
            } else {
                model = "gpt-5.4-mini"
            }
        }

        var req = URLRequest(url: URL(string: Self.responsesURL)!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(acc.accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let bodyObj: [String: Any] = [
            "model": model!,
            "instructions": instructions,
            "input": [["role": "user", "content": prompt]],
            "store": false,
            "stream": true,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: bodyObj)

        guard let (data, status) = syncHTTP(req, timeout: 45, task: task) else {
            return .failure(.inferenceFailed("Network request to api.openai.com failed."))
        }
        guard status >= 200 && status < 300 else {
            let text = String(decoding: data, as: UTF8.self)
            if status == 401 {
                return .failure(.tokenExchangeFailed("Session expired — please sign in to ChatGPT again."))
            }
            return .failure(.inferenceFailed("HTTP \(status): \(text.prefix(200))"))
        }

        return Self.parseResponsesSSE(String(decoding: data, as: UTF8.self))
    }

    /// Parses SSE frames from `POST /v1/responses` (`stream: true`), enforcing `response.completed`
    /// and surfacing `response.failed` / `subscription_sharing_usage_limit_exceeded`.
    static func parseResponsesSSE(_ sse: String) -> Result<String, OpenAIOAuthError> {
        var accumulated = ""
        var completedText: String?
        var completed = false

        for rawLine in sse.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty || payload == "[DONE]" { continue }
            guard let data = payload.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }

            switch type {
            case "response.output_text.delta":
                if let delta = obj["delta"] as? String { accumulated += delta }
            case "response.output_text.done":
                if let text = obj["text"] as? String, !text.isEmpty { completedText = text }
            case "response.completed":
                completed = true
                if completedText == nil,
                   let resp = obj["response"] as? [String: Any],
                   let output = resp["output"] as? [[String: Any]] {
                    for item in output {
                        for part in (item["content"] as? [[String: Any]]) ?? [] {
                            if let t = part["text"] as? String, !t.isEmpty { completedText = t }
                        }
                    }
                }
            case "response.failed", "error":
                let errObj = (obj["response"] as? [String: Any])?["error"] as? [String: Any] ?? obj["error"] as? [String: Any]
                let code = errObj?["code"] as? String ?? ""
                let msg = errObj?["message"] as? String ?? "Response failed"
                if code == "subscription_sharing_usage_limit_exceeded" || code == "subscription_sharing_usage_unavailable" {
                    return .failure(.usageLimitExceeded(msg))
                }
                return .failure(.inferenceFailed(msg))
            default:
                break
            }
        }

        let finalText = (completedText ?? accumulated).trimmingCharacters(in: .whitespacesAndNewlines)
        guard completed || !finalText.isEmpty else {
            return .failure(.inferenceFailed("Incomplete stream from OpenAI."))
        }
        return .success(finalText)
    }

    private func syncHTTP(_ request: URLRequest, timeout: TimeInterval = 20, task: RewriteTask? = nil) -> (Data, Int)? {
        var req = request
        req.timeoutInterval = timeout
        let sem = DispatchSemaphore(value: 0)
        var outData: Data?
        var outStatus = 0
        let urlTask = URLSession.shared.dataTask(with: req) { data, response, _ in
            outData = data
            outStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }
        if let task {
            guard task.attach(urlTask) else { return nil }
        }
        urlTask.resume()
        _ = sem.wait(timeout: .now() + timeout + 2)
        guard let data = outData, outStatus > 0 else { return nil }
        return (data, outStatus)
    }

    private func extractScopes(from json: [String: Any]) -> Set<String> {
        if let arr = json["scopes"] as? [String] { return Set(arr) }
        if let str = json["scope"] as? String { return Set(str.split(separator: " ").map(String.init)) }
        return []
    }

    private func extractEmailFromJWT(_ jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return (json["email"] as? String) ?? (json["name"] as? String)
    }

    private func formEncode(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private func randomBase64URL(bytes count: Int) -> String {
        var data = Data(count: count)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return base64URL(data)
    }

    private func sha256Base64URL(_ text: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(text.utf8))))
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func saveToKeychain(_ account: OpenAIAccount) {
        guard let data = try? JSONEncoder().encode(account) else { return }
        deleteFromKeychain()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private func loadFromKeychain() -> OpenAIAccount? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var ref: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess,
              let data = ref as? Data else { return nil }
        return try? JSONDecoder().decode(OpenAIAccount.self, from: data)
    }

    private func deleteFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
