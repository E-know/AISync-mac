import Foundation
import Testing
@testable import AISync

@Suite(.serialized)
final class RepositoryOnboardingTests {
    @Test
    func testCreationDefaultsToPublicAndRequiresConfirmation() async throws {
        let transport = GitHubStub([])
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        let request = RepositoryCreationRequest(owner: .init(id: 7, login: "octocat"))
        #expect(!(request.isPrivate))
        do { _ = try await onboarding.create(request); Issue.record("Test failed") } catch GitHubError.confirmationRequired { }
        let requests = await transport.captured()
        #expect(requests.isEmpty)
    }
    @Test
    func testZeroRepositoryAccountCreatesWithExplicitVisibility() async throws {
        for isPrivate in [false, true] {
            let repo = repositoryJSON.replacingOccurrences(of: "\"private\":false", with: "\"private\":\(isPrivate)")
            let transport = GitHubStub([.init(status: 201, json: repo), .init(json: repo)])
            let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
            let identity = try await onboarding.create(.init(owner: .init(id: 7, login: "octocat"), isPrivate: isPrivate, confirmed: true))
            #expect(identity.isPrivate == isPrivate)
            let requests = await transport.captured()
            let body = try #require(JSONSerialization.jsonObject(with: requests[0].httpBody!) as? [String: Any])
            #expect(body["private"] as? Bool == isPrivate)
            #expect(body["auto_init"] as? Bool == true)
            #expect(requests[0].url?.path == "/user/repos")
        }
    }
    @Test
    func test404RemainsMissingOrInaccessibleAnd403IsNotCollision() async throws {
        let transport = GitHubStub([.init(status: 404, json: #"{"message":"Not Found"}"#), .init(status: 403, json: #"{"message":"Resource not accessible"}"#)])
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        let state = try await onboarding.inspect(owner: .init(id: 7, login: "octocat"), name: "SyncMyAgentRules")
        #expect(state == .missingOrInaccessible)
        do { _ = try await onboarding.create(.init(owner: .init(id: 7, login: "octocat"), confirmed: true)); Issue.record("Test failed") }
        catch let GitHubError.api(status, _, _) { #expect(status == 403) }
    }
    @Test
    func testInvalidRepositoryNameDoesNotSubmit() async throws {
        let transport = GitHubStub([])
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        for name in ["", "a/b", "한글", String(repeating: "a", count: 101), ".", ".."] {
            do { _ = try await onboarding.create(.init(owner: .init(id: 7, login: "octocat"), name: name, confirmed: true)); Issue.record("\(name)") } catch GitHubError.invalidRepositoryName { }
        }
        let requests = await transport.captured()
        #expect(requests.isEmpty)
    }
    @Test
    func test422ValidationIsNotAlwaysDuplicate() async throws {
        let transport = GitHubStub([.init(status: 422, json: #"{"message":"Repository name is invalid"}"#)])
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        do { _ = try await onboarding.create(.init(owner: .init(id: 7, login: "octocat"), confirmed: true)); Issue.record("Test failed") }
        catch let GitHubError.api(status, message, _) { #expect(status == 422); #expect(message == "Repository name is invalid") }
    }
}

extension RepositoryOnboardingTests {
    @Test
    func testReadmeOnlyInitializationRequiresConfirmationAndPreservesReadme() async throws {
        let transport = try RepositoryFixtureTransport(snapshot: Snapshot(), includeManifest: false)
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        let state = try await onboarding.inspect(owner: .init(id: 7, login: "octocat"), name: "SyncMyAgentRules")
        guard case let .initializationRequired(identity) = state else { Issue.record("README-only repository should offer initialization"); return }
        do { _ = try await onboarding.initialize(identity); Issue.record("Test failed") } catch GitHubError.confirmationRequired { }
        let result = try await onboarding.initialize(identity, confirmed: true)
        #expect(result.snapshot.entries.isEmpty)
        let files = await transport.files()
        #expect(files["README.md"] == Data("preserved".utf8))
        #expect(files["manifest.json"] != nil)
    }
    @Test
    func testCompatibleRepositoryConnectsWithoutResetAndAlternateOfferedFirst() async throws {
        let snapshot = Snapshot()
        let fixture = try RepositoryFixtureTransport(snapshot: snapshot)
        let onboarding = RepositoryOnboarding(client: .init(transport: fixture, token: { "token" }))
        guard case let .compatible(remote) = try await onboarding.inspect(owner: .init(id: 7, login: "octocat"), name: "SyncMyAgentRules") else { Issue.record("Test failed"); return }
        #expect(remote.snapshot == snapshot)
        let requests = await fixture.captured()
        #expect(requests.allSatisfy { $0.httpMethod == "GET" })
        let alternate = repositoryJSON.replacingOccurrences(of: "SyncMyAgentRules", with: "SyncMyAgentRules-2")
        let transport = GitHubStub([.init(json: "[\(alternate)]")])
        let candidates = try await RepositoryOnboarding(client: .init(transport: transport, token: { "token" })).candidates(owner: .init(id: 7, login: "octocat"))
        #expect(candidates.map(\.name) == ["SyncMyAgentRules-2"])
        let candidateRequests = await transport.captured()
        #expect(candidateRequests.count == 1)
        #expect(candidateRequests[0].httpMethod == "GET")
    }
    @Test
    func testUnrelatedCollisionSuggestsSuffixWithoutWriting() async throws {
        let transport = try RepositoryFixtureTransport(snapshot: Snapshot(), unmanaged: ["code.swift": Data("unrelated".utf8)], includeManifest: false)
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        guard case let .unrelated(identity, suggestedName) = try await onboarding.inspect(owner: .init(id: 7, login: "octocat"), name: "SyncMyAgentRules") else { Issue.record("Test failed"); return }
        #expect(suggestedName == "SyncMyAgentRules-2")
        do { _ = try await onboarding.initialize(identity, confirmed: true); Issue.record("Test failed") } catch GitHubError.initializationNeedsReview { }
        let requests = await transport.captured()
        #expect(requests.allSatisfy { $0.httpMethod == "GET" })
    }
    @Test
    func testCorruptManifestCannotInitialize() async throws {
        let transport = try RepositoryFixtureTransport(snapshot: Snapshot(), unmanaged: ["manifest.json": Data("broken".utf8)], includeManifest: false)
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        guard case let .corrupt(identity, unsupported) = try await onboarding.inspect(owner: .init(id: 7, login: "octocat"), name: "SyncMyAgentRules") else { Issue.record("Test failed"); return }
        #expect(!(unsupported))
        do { _ = try await onboarding.initialize(identity, confirmed: true); Issue.record("Test failed") } catch GitHubError.initializationNeedsReview { }
        let requests = await transport.captured()
        #expect(requests.allSatisfy { $0.httpMethod == "GET" })
    }
    @Test
    func testConcurrentInitializationDoesNotReplaceManifest() async throws {
        let transport = try RepositoryFixtureTransport(snapshot: Snapshot(), includeManifest: false)
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        guard case let .initializationRequired(identity) = try await onboarding.inspect(owner: .init(id: 7, login: "octocat"), name: "SyncMyAgentRules") else { Issue.record("Test failed"); return }
        await transport.advanceHead()
        do { _ = try await onboarding.initialize(identity, confirmed: true); Issue.record("Test failed") } catch GitHubError.initializationNeedsReview { }
        let requests = await transport.captured()
        #expect(requests.allSatisfy { $0.httpMethod == "GET" })
    }
    @Test
    func testEmptyRepositoryBecomesUnrelatedDuringInitialization() async throws {
        let transport = GitHubStub([.init(json: repositoryJSON), .init(status: 409, json: #"{"message":"Git Repository is empty."}"#), .init(json: repositoryJSON), .init(json: #"{"object":{"sha":"someone-else"}}"#)])
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        guard case let .initializationRequired(identity) = try await onboarding.inspect(owner: .init(id: 7, login: "octocat"), name: "SyncMyAgentRules") else { Issue.record("Test failed"); return }
        do { _ = try await onboarding.initialize(identity, confirmed: true); Issue.record("Test failed") } catch GitHubError.initializationNeedsReview { }
        let requests = await transport.captured()
        #expect(!(requests.contains { $0.httpMethod != "GET" }))
    }
    @Test
    func testCreationTimeoutReconcilesAndCannotBlindlyRetry() async throws {
        let transport = GitHubStub([])
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        let request = RepositoryCreationRequest(owner: .init(id: 7, login: "octocat"), confirmed: true)
        for _ in 0..<2 { do { _ = try await onboarding.create(request); Issue.record("Test failed") } catch GitHubError.creationOutcomeUnknown { } }
        let requests = await transport.captured()
        #expect(requests.filter { $0.httpMethod == "POST" }.count == 1)
        #expect(requests.filter { $0.httpMethod == "GET" }.count == 1)
    }
    @Test
    func testCreate201ValidatesOwnerAndVisibility() async throws {
        for response in [repositoryJSON.replacingOccurrences(of: "\"id\":7", with: "\"id\":8"), repositoryJSON.replacingOccurrences(of: "\"private\":false", with: "\"private\":true")] {
            let transport = GitHubStub([.init(status: 201, json: response)])
            let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
            do { _ = try await onboarding.create(.init(owner: .init(id: 7, login: "octocat"), confirmed: true)); Issue.record("Test failed") } catch GitHubError.identityChanged { }
        }
    }
    @Test
    func testCreationOutcomeUnknownSurvivesRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("creation.json")
        let firstTransport = GitHubStub([])
        let first = RepositoryOnboarding(client: .init(transport: firstTransport, token: { "token" }), journalURL: url)
        let request = RepositoryCreationRequest(owner: .init(id: 7, login: "octocat"), confirmed: true)
        do { _ = try await first.create(request); Issue.record("Test failed") } catch GitHubError.creationOutcomeUnknown { }
        let restartedTransport = GitHubStub([])
        let restarted = RepositoryOnboarding(client: .init(transport: restartedTransport, token: { "token" }), journalURL: url)
        do { _ = try await restarted.create(request); Issue.record("Test failed") } catch GitHubError.creationOutcomeUnknown { }
        let requests = await restartedTransport.captured()
        #expect(requests.isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test
    func testCreationServerFailureRequiresReconciliationBeforeRetry() async throws {
        let transport = GitHubStub([.init(status: 502, json: #"{"message":"Bad Gateway"}"#), .init(status: 404, json: #"{"message":"Not Found"}"#)])
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        let request = RepositoryCreationRequest(owner: .init(id: 7, login: "octocat"), confirmed: true)
        for _ in 0..<2 { do { _ = try await onboarding.create(request); Issue.record("Test failed") } catch GitHubError.creationOutcomeUnknown { } }
        let requests = await transport.captured()
        #expect(requests.filter { $0.httpMethod == "POST" }.count == 1)
        #expect(requests.filter { $0.httpMethod == "GET" }.count == 1)
    }

    @Test
    func testInitializationFailureDoesNotCreateAnotherRepository() async throws {
        let transport = GitHubStub([.init(status: 201, json: repositoryJSON), .init(json: repositoryJSON), .init(json: repositoryJSON)])
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        let request = RepositoryCreationRequest(owner: .init(id: 7, login: "octocat"), confirmed: true)
        let identity = try await onboarding.create(request)
        do { _ = try await onboarding.initialize(identity, confirmed: true); Issue.record("Test failed") } catch GitHubError.initializationNeedsReview { }
        let existing = try await onboarding.create(request)
        #expect(existing.repositoryID == identity.repositoryID)
        let requests = await transport.captured()
        #expect(requests.filter { $0.httpMethod == "POST" }.count == 1)
    }

    @Test
    func testDoubleSubmitSuppressedAndCancelAfterSubmitIsUnknown() async throws {
        let transport = CreationGateTransport()
        let onboarding = RepositoryOnboarding(client: .init(transport: transport, token: { "token" }))
        let request = RepositoryCreationRequest(owner: .init(id: 7, login: "octocat"), confirmed: true)
        let first = Task { try await onboarding.create(request) }
        await transport.waitForRequest()
        do { _ = try await onboarding.create(request); Issue.record("Test failed") } catch GitHubError.creationInProgress { }
        first.cancel()
        await transport.release()
        do { _ = try await first.value; Issue.record("Cancelled dispatched mutation must preserve ambiguity") } catch GitHubError.creationOutcomeUnknown { }
        let count = await transport.posts
        #expect(count == 1)
    }
}
extension RepositoryFixtureTransport { func advanceHead() { currentHead = "other"; commits["other"] = ("tree", ["head"]) } }
actor CreationGateTransport: GitHubTransport {
    var posts = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private var response: CheckedContinuation<GitHubResponse, Never>?
    func send(_ request: URLRequest) async throws -> GitHubResponse {
        if request.httpMethod != "POST" { return .init(status: 200, data: Data(repositoryJSON.utf8), headers: [:]) }
        posts += 1; waiter?.resume(); waiter = nil
        return await withCheckedContinuation { response = $0 }
    }
    func waitForRequest() async { if posts > 0 { return }; await withCheckedContinuation { waiter = $0 } }
    func release() { response?.resume(returning: .init(status: 201, data: Data(repositoryJSON.utf8), headers: [:])); response = nil }
}
