import Foundation
import Testing
@testable import AISync

actor GitHubStub: GitHubTransport {
    struct Reply: Sendable { var status: Int = 200; var json: String }
    var replies: [Reply]
    var requests: [URLRequest] = []
    init(_ replies: [Reply]) { self.replies = replies }
    func send(_ request: URLRequest) async throws -> GitHubResponse {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.timedOut) }
        let reply = replies.removeFirst()
        return GitHubResponse(status: reply.status, data: Data(reply.json.utf8), headers: [:])
    }
    func captured() -> [URLRequest] { requests }
}

@Suite(.serialized)
final class GitHubAuthTests {
    @Test
    func testOfflineAccessRequiresExpiringTokenPair() async throws {
        let transport = GitHubStub([.init(json: #"{"access_token":"token","scope":"repo"}"#)])
        let auth = GitHubAuth(clientID: "client", transport: transport, store: MemoryTokenStore(), sleep: { _ in })
        do { _ = try await auth.completeDeviceLogin(.init(deviceCode: "d", userCode: "c", verificationURI: URL(string: "https://github.com/login/device")!, expiresAt: Date().addingTimeInterval(60), interval: 1)); Issue.record("Test failed") }
        catch GitHubError.loginRequired { }
    }

    @Test
    func testStoredTokenWithoutOfflinePairRequiresLogin() async throws {
        let auth = GitHubAuth(clientID: "client", transport: GitHubStub([]), store: MemoryTokenStore(.init(accessToken: "token", refreshToken: nil, expiresAt: nil, refreshExpiresAt: nil, scopes: ["repo"])))
        do { _ = try await auth.accessToken(); Issue.record("Missing offline pair cannot be treated as a permanent token") } catch GitHubError.loginRequired { }
    }

    @Test
    func testLogoutCannotBeUndoneByInFlightRefresh() async throws {
        let transport = SuspendedRefreshTransport()
        let store = MemoryTokenStore(.init(accessToken: "old", refreshToken: "refresh", expiresAt: .distantPast, refreshExpiresAt: .distantFuture, scopes: ["repo"]))
        let auth = GitHubAuth(clientID: "client", transport: transport, store: store)
        let refresh = Task { try await auth.accessToken() }
        await transport.waitForRequest()
        try await auth.logout()
        await transport.release()
        do { _ = try await refresh.value; Issue.record("Signed-out state must survive a stale response") } catch GitHubError.loginRequired { }
        #expect(try store.load() == nil)
    }

    @Test
    func testGrantedScopesAreValidated() async throws {
        let transport = GitHubStub([.init(json: #"{"access_token":"secret","scope":"public_repo","token_type":"bearer"}"#)])
        let auth = GitHubAuth(clientID: "public-client", transport: transport, store: MemoryTokenStore(), sleep: { _ in })
        do {
            _ = try await auth.completeDeviceLogin(.init(deviceCode: "device", userCode: "CODE", verificationURI: URL(string: "https://github.com/login/device")!, expiresAt: Date().addingTimeInterval(600), interval: 1))
            Issue.record("Insufficient scope must stop login")
        } catch GitHubError.insufficientScopes { }
    }

    @Test
    func testDeviceFlowRefreshDoesNotSendClientSecret() async throws {
        let tokens = GitHubTokenPair(accessToken: "old", refreshToken: "refresh", expiresAt: .distantPast, refreshExpiresAt: .distantFuture, scopes: ["repo"])
        let transport = GitHubStub([.init(json: #"{"access_token":"new","refresh_token":"rotated","expires_in":28800,"refresh_token_expires_in":100000,"scope":"repo","token_type":"bearer"}"#)])
        let store = MemoryTokenStore(tokens)
        let auth = GitHubAuth(clientID: "public-client", transport: transport, store: store)
        async let first = auth.accessToken()
        async let second = auth.accessToken()
        let values = try await [first, second]
        #expect(values == ["new", "new"])
        let requests = await transport.captured()
        #expect(requests.count == 1)
        let body = String(data: requests[0].httpBody!, encoding: .utf8)!
        #expect(body.contains("grant_type=refresh_token"))
        #expect(!(body.contains("client_secret")))
        #expect(!(body.contains("scope=")))
        #expect(try store.load()?.refreshToken == "rotated")
    }

    @Test
    func testDeviceFlowPendingSlowDownAndAccountWithoutProfileScope() async throws {
        let transport = GitHubStub([
            .init(json: #"{"error":"authorization_pending"}"#),
            .init(json: #"{"error":"slow_down"}"#),
            .init(json: #"{"access_token":"new","refresh_token":"r","expires_in":28800,"refresh_token_expires_in":100000,"scope":"repo","token_type":"bearer"}"#),
            .init(json: #"{"id":7,"login":"octocat"}"#)
        ])
        let clock = PollRecorder()
        let auth = GitHubAuth(clientID: "client", transport: transport, store: MemoryTokenStore(), sleep: { seconds in await clock.record(seconds) })
        let account = try await auth.completeDeviceLogin(.init(deviceCode: "device", userCode: "CODE", verificationURI: URL(string: "https://github.com/login/device")!, expiresAt: Date().addingTimeInterval(600), interval: 1))
        #expect(account.id == 7)
        let intervals = await clock.values
        #expect(intervals == [1, 1, 6])
        let requests = await transport.captured()
        #expect(requests.last?.url?.path == "/user")
    }

    @Test
    func testDeniedExpiredCancelledAndRevokedRefreshRequireLogin() async throws {
        for code in ["access_denied", "expired_token"] {
            let transport = GitHubStub([.init(json: "{\"error\":\"\(code)\"}")])
            let auth = GitHubAuth(clientID: "client", transport: transport, store: MemoryTokenStore(), sleep: { _ in })
            do { _ = try await auth.completeDeviceLogin(.init(deviceCode: "d", userCode: "c", verificationURI: URL(string: "https://github.com/login/device")!, expiresAt: Date().addingTimeInterval(60), interval: 1)); Issue.record("Test failed") }
            catch GitHubError.authorizationDenied { #expect(code == "access_denied") }
            catch GitHubError.deviceCodeExpired { #expect(code == "expired_token") }
        }
        let transport = GitHubStub([.init(json: #"{"error":"bad_refresh_token"}"#)])
        let store = MemoryTokenStore(.init(accessToken: "a", refreshToken: "r", expiresAt: .distantPast, refreshExpiresAt: .distantFuture, scopes: ["repo"]))
        let auth = GitHubAuth(clientID: "client", transport: transport, store: store)
        do { _ = try await auth.accessToken(); Issue.record("Test failed") } catch GitHubError.loginRequired { }
        #expect(try store.load() == nil)
        let cancelled = Task { try await auth.completeDeviceLogin(.init(deviceCode: "d", userCode: "c", verificationURI: URL(string: "https://github.com/login/device")!, expiresAt: Date().addingTimeInterval(60), interval: 1)) }
        cancelled.cancel()
        do { _ = try await cancelled.value; Issue.record("Test failed") } catch is CancellationError { }
    }
}

actor PollRecorder {
    var values: [TimeInterval] = []
    func record(_ value: TimeInterval) { values.append(value) }
}

actor SuspendedRefreshTransport: GitHubTransport {
    private var started = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var response: CheckedContinuation<GitHubResponse, Never>?
    func send(_ request: URLRequest) async throws -> GitHubResponse {
        started = true
        waiter?.resume(); waiter = nil
        return await withCheckedContinuation { response = $0 }
    }
    func waitForRequest() async {
        if started { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func release() {
        response?.resume(returning: .init(status: 200, data: Data(#"{"access_token":"new","refresh_token":"rotated","expires_in":28800,"refresh_token_expires_in":100000,"scope":"repo"}"#.utf8), headers: [:]))
        response = nil
    }
}
