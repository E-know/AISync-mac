import Foundation

struct GitHubAccount: Codable, Equatable, Sendable {
    let id: Int64
    let login: String
}
struct DeviceChallenge: Sendable {
    let deviceCode: String
    let userCode: String
    let verificationURI: URL
    let expiresAt: Date
    let interval: TimeInterval
}
struct GitHubTokenPair: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    let refreshExpiresAt: Date?
    let scopes: Set<String>
}

actor GitHubAuth {
    private let clientID: String
    private let transport: any GitHubTransport
    private let store: any TokenStore
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var generation = 0
    private var refreshTask: Task<GitHubTokenPair, Error>?
    init(clientID: String, transport: any GitHubTransport = URLSessionGitHubTransport(), store: any TokenStore = KeychainStore(), sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.clientID = clientID; self.transport = transport; self.store = store; self.sleep = sleep
    }
    func beginDeviceLogin() async throws -> DeviceChallenge {
        guard !clientID.isEmpty else { throw GitHubError.missingClientID }
        let response = try await oauth(path: "/login/device/code", fields: ["client_id": clientID, "scope": "repo offline_access"])
        let value = try JSONDecoder().decode(DeviceResponse.self, from: response.data)
        guard value.verification_uri.scheme == "https", value.verification_uri.host == "github.com", value.interval > 0, value.expires_in > 0 else { throw GitHubError.invalidResponse }
        return .init(deviceCode: value.device_code, userCode: value.user_code, verificationURI: value.verification_uri, expiresAt: Date().addingTimeInterval(value.expires_in), interval: value.interval)
    }
    func completeDeviceLogin(_ challenge: DeviceChallenge) async throws -> GitHubAccount {
        let loginGeneration = generation
        var interval = challenge.interval
        while true {
            try Task.checkCancellation()
            guard Date() < challenge.expiresAt else { throw GitHubError.deviceCodeExpired }
            try await sleep(interval)
            try Task.checkCancellation()
            guard Date() < challenge.expiresAt else { throw GitHubError.deviceCodeExpired }
            let response = try await oauth(path: "/login/oauth/access_token", fields: ["client_id": clientID, "device_code": challenge.deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            let value = try JSONDecoder().decode(TokenResponse.self, from: response.data)
            switch value.error {
            case "authorization_pending": continue
            case "slow_down": interval += 5; continue
            case "access_denied": throw GitHubError.authorizationDenied
            case "expired_token": throw GitHubError.deviceCodeExpired
            case .some: throw GitHubError.loginRequired
            case nil: break
            }
            let pair = try value.pair()
            let client = GitHubClient(transport: transport, token: { pair.accessToken })
            let account = try await client.decode(GitHubAccount.self, path: "/user")
            try Task.checkCancellation()
            guard loginGeneration == generation else { throw GitHubError.loginRequired }
            try store.replace(pair)
            return account
        }
    }
    func accessToken(forceRefresh: Bool = false) async throws -> String {
        if let refreshTask { return try await refreshTask.value.accessToken }
        guard let pair = try store.load(), pair.scopes.contains("repo") else { throw GitHubError.loginRequired }
        guard !pair.accessToken.isEmpty, let expiresAt = pair.expiresAt, let storedRefresh = pair.refreshToken, !storedRefresh.isEmpty, pair.refreshExpiresAt != nil else {
            try store.delete(); throw GitHubError.loginRequired
        }
        if !forceRefresh, expiresAt > Date().addingTimeInterval(60) { return pair.accessToken }
        guard let refreshToken = pair.refreshToken, pair.refreshExpiresAt.map({ $0 > Date() }) ?? true else {
            try store.delete(); throw GitHubError.loginRequired
        }
        let refreshGeneration = generation
        let task = Task { () throws -> GitHubTokenPair in
            let response = try await self.oauth(path: "/login/oauth/access_token", fields: ["client_id": self.clientID, "grant_type": "refresh_token", "refresh_token": refreshToken])
            guard refreshGeneration == self.generation else { throw GitHubError.loginRequired }
            let value = try JSONDecoder().decode(TokenResponse.self, from: response.data)
            guard value.error == nil else { throw GitHubError.loginRequired }
            let updated = try value.pair()
            guard updated.refreshToken != nil else { throw GitHubError.loginRequired }
            try self.store.replace(updated)
            return updated
        }
        refreshTask = task
        defer { if refreshGeneration == generation { refreshTask = nil } }
        do { return try await task.value.accessToken }
        catch {
            guard refreshGeneration == generation else { throw GitHubError.loginRequired }
            if let failure = error as? GitHubError, failure == .loginRequired || failure == .insufficientScopes { try store.delete(); throw GitHubError.loginRequired }
            throw error
        }
    }
    private func oauth(path: String, fields: [String: String]) async throws -> GitHubResponse {
        guard !clientID.isEmpty else { throw GitHubError.missingClientID }
        var request = URLRequest(url: URL(string: "https://github.com" + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields.sorted(by: { $0.key < $1.key }).map { GitHubClient.component($0.key) + "=" + GitHubClient.component($0.value) }.joined(separator: "&").data(using: .utf8)
        let response = try await transport.send(request)
        guard (200..<300).contains(response.status) else { throw GitHubError.api(status: response.status, message: "OAuth request failed", retryAfter: response.headers["retry-after"]) }
        return response
    }
    func logout() throws {
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        try store.delete()
    }
}

private struct DeviceResponse: Decodable {
    let device_code: String
    let user_code: String
    let verification_uri: URL
    let expires_in: TimeInterval
    let interval: TimeInterval
}
private struct TokenResponse: Decodable {
    let access_token: String?
    let refresh_token: String?
    let expires_in: TimeInterval?
    let refresh_token_expires_in: TimeInterval?
    let scope: String?
    let error: String?
    func pair() throws -> GitHubTokenPair {
        let scopes = Set((scope ?? "").split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init))
        guard scopes.contains("repo") else { throw GitHubError.insufficientScopes }
        guard let access_token, !access_token.isEmpty else { throw GitHubError.invalidResponse }
        guard let refresh_token, !refresh_token.isEmpty, let expires_in, expires_in > 0, let refresh_token_expires_in, refresh_token_expires_in > 0 else { throw GitHubError.loginRequired }
        return .init(accessToken: access_token, refreshToken: refresh_token, expiresAt: Date().addingTimeInterval(expires_in), refreshExpiresAt: Date().addingTimeInterval(refresh_token_expires_in), scopes: scopes)
    }
}
