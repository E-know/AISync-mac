import Foundation
import Testing
@testable import AISync

@Suite(.serialized)
final class GitHubRepositoryTests {
    let repository = RepositoryIdentity(ownerID: 7, repositoryID: 9, owner: "octocat", name: "SyncMyAgentRules", isPrivate: false, defaultBranch: "main")
    @Test
    func testFetchReportsEachFileBeforeReadingItAndVerifiesHeadLast() async throws {
        let claude = SyncEntry(id: .init(provider: .claude, kind: .instructions, path: "CLAUDE.md"), relativePath: "claude/instructions/CLAUDE.md", content: Data("Claude rules".utf8))
        let codex = SyncEntry(id: .init(provider: .codex, kind: .instructions, path: "AGENTS.md"), relativePath: "codex/instructions/AGENTS.md", content: Data("Codex rules".utf8))
        let snapshot = Snapshot(entries: [codex.id: codex, claude.id: claude])
        let transport = try RepositoryFixtureTransport(snapshot: snapshot)
        let recorder = GitHubProgressRecorder()
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository, progress: { event in
            await recorder.append(event, requestCount: transport.captured().count)
        })

        let result = try await store.fetch()

        #expect(result.snapshot == snapshot)
        let events = await recorder.events
        #expect(events == [.fetchingRepository, .fetchingManifest,
                           .fetchingFile(path: "claude/instructions/CLAUDE.md", index: 1, total: 2),
                           .fetchingFile(path: "codex/instructions/AGENTS.md", index: 2, total: 2),
                           .verifyingRepository])
        let requestCounts = await recorder.requestCounts
        #expect(requestCounts == [0, 4, 5, 6, 7])
        let requests = await transport.captured()
        #expect(requests.count == 8)
        #expect(requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(requests.last?.url?.path == "/repos/octocat/SyncMyAgentRules/git/ref/heads/main")
    }

    @Test
    func testFetchFailureDoesNotReportLaterFilesOrVerification() async throws {
        let claude = SyncEntry(id: .init(provider: .claude, kind: .instructions, path: "CLAUDE.md"), relativePath: "claude/instructions/CLAUDE.md", content: Data("Claude rules".utf8))
        let codex = SyncEntry(id: .init(provider: .codex, kind: .instructions, path: "AGENTS.md"), relativePath: "codex/instructions/AGENTS.md", content: Data("Codex rules".utf8))
        let manifest = try RepositoryManifest.encode(Snapshot(entries: [codex.id: codex, claude.id: claude]))
        let manifestResponse = try JSONSerialization.data(withJSONObject: ["encoding": "base64", "content": manifest.base64EncodedString()])
        let transport = GitHubStub([
            .init(json: repositoryJSON), .init(json: #"{"object":{"sha":"head"}}"#),
            .init(json: #"{"sha":"head","tree":{"sha":"tree"},"parents":[]}"#),
            .init(json: #"{"sha":"tree","truncated":false,"tree":[{"path":"manifest.json","mode":"100644","type":"blob","sha":"manifest"},{"path":"claude/instructions/CLAUDE.md","mode":"100644","type":"blob","sha":"claude"},{"path":"codex/instructions/AGENTS.md","mode":"100644","type":"blob","sha":"codex"}]}"#),
            .init(json: String(decoding: manifestResponse, as: UTF8.self)),
            .init(json: #"{"encoding":"base64","content":"Y29ycnVwdA=="}"#)])
        let recorder = GitHubProgressRecorder()
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository, progress: { event in await recorder.append(event) })

        do { _ = try await store.fetch(); Issue.record("A corrupt file must stop the read") }
        catch GitHubError.corruptManifest { }

        let events = await recorder.events
        #expect(events == [.fetchingRepository, .fetchingManifest, .fetchingFile(path: "claude/instructions/CLAUDE.md", index: 1, total: 2)])
        let requests = await transport.captured()
        #expect(requests.count == 6)
        #expect(requests.last?.url?.lastPathComponent == "claude")
    }

    @Test
    func testTruncatedTreeIsRejected() async throws {
        let transport = GitHubStub([.init(json: repositoryJSON), .init(json: #"{"object":{"sha":"head"}}"#), .init(json: #"{"sha":"head","tree":{"sha":"tree"},"parents":[]}"#), .init(json: #"{"sha":"tree","truncated":true,"tree":[]}"#)])
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository)
        do { _ = try await store.fetch(); Issue.record("Must reject incomplete trees") } catch GitHubError.truncatedTree { }
    }
    @Test
    func testWritesAreLimitedToSelectedRepositoryID() async throws {
        let transport = GitHubStub([.init(json: repositoryJSON.replacingOccurrences(of: "\"id\":9", with: "\"id\":10"))])
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository)
        do { _ = try await store.fetch(); Issue.record("Test failed") } catch GitHubError.identityChanged { }
        let requests = await transport.captured()
        #expect(requests.map(\.httpMethod) == ["GET"])
    }
    @Test
    func testManifestRejectsUnsafeDuplicateAndUnsupportedEntries() throws {
        let snapshot = Snapshot()
        let encoded = try RepositoryManifest.encode(snapshot)
        let manifest = try RepositoryManifest.decode(encoded)
        #expect(manifest.syncSetID == snapshot.syncSetID)
        let text = String(data: encoded, encoding: .utf8)!.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":3")
        #expect(throws: GitHubError.unsupportedSchema) { try RepositoryManifest.decode(Data(text.utf8)) }
        let entry = SyncEntry(id: .init(provider: .codex, kind: .skill, path: "x"), relativePath: "../escape", content: Data())
        #expect(throws: (any Error).self) { try RepositoryManifest.encode(Snapshot(entries: [entry.id: entry])) }
    }

    @Test
    func testCodexOverrideUsesSchema2WithoutUpgradingLegacyOnlySnapshots() async throws {
        let base = SyncEntry(id: ItemID(provider: .codex, kind: .instructions, path: "AGENTS.md"), relativePath: "codex/instructions/AGENTS.md", content: Data("base rules".utf8))
        let overrideEntry = SyncEntry(id: ItemID(provider: .codex, kind: .instructions, path: "AGENTS.override.md"), relativePath: "codex/instructions/AGENTS.override.md", content: Data("override rules".utf8))
        let legacy = Snapshot(entries: [base.id: base])
        let legacyManifest = try RepositoryManifest.decode(RepositoryManifest.encode(legacy))
        #expect(legacyManifest.schemaVersion == 1)
        #expect(legacyManifest.entries.first?.id == base.id)

        let both = Snapshot(entries: [base.id: base, overrideEntry.id: overrideEntry], syncSetID: legacy.syncSetID)
        let manifest = try RepositoryManifest.decode(RepositoryManifest.encode(both))
        #expect(manifest.schemaVersion == 2)
        #expect(manifest.syncSetID == legacy.syncSetID)
        #expect(Set(manifest.entries.map(\.relativePath)) == [base.relativePath, overrideEntry.relativePath])
        let transport = try RepositoryFixtureTransport(snapshot: both)
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository)
        let fetched = try await store.fetch()
        #expect(fetched.snapshot.entries == both.entries)
        #expect(try RepositoryManifest.decode(RepositoryManifest.encode(Snapshot(entries: [overrideEntry.id: overrideEntry]))).schemaVersion == 2)
    }

    @Test
    func testInstructionSchemaAllowlistsRejectOverrideInSchema1AndUnknownPaths() throws {
        func document(version: Int, provider: String, path: String, relativePath: String) throws -> Data {
            let entry: [String: Any] = ["id": ["provider": provider, "kind": "instructions", "path": path], "relativePath": relativePath, "isExecutable": false, "digest": String(repeating: "0", count: 64)]
            return try JSONSerialization.data(withJSONObject: ["format": "aisync", "schemaVersion": version, "syncSetID": UUID().uuidString, "entries": [entry]] as [String: Any])
        }
        let legacyInSchema2 = try document(version: 2, provider: "codex", path: "AGENTS.md", relativePath: "codex/instructions/AGENTS.md")
        #expect(throws: Never.self) { try RepositoryManifest.decode(legacyInSchema2) }
        for (version, provider, path, relativePath) in [
            (1, "codex", "AGENTS.override.md", "codex/instructions/AGENTS.override.md"),
            (2, "claude", "AGENTS.override.md", "claude/instructions/AGENTS.override.md"),
            (2, "codex", "nested/AGENTS.override.md", "codex/instructions/nested/AGENTS.override.md"),
            (2, "codex", "../AGENTS.override.md", "codex/instructions/../AGENTS.override.md"),
            (2, "codex", "AGENTS.md", "codex/instructions/AGENTS.override.md")] {
            let data = try document(version: version, provider: provider, path: path, relativePath: relativePath)
            #expect(throws: GitHubError.unsafePath) { try RepositoryManifest.decode(data) }
        }
    }
}

private actor GitHubProgressRecorder {
    var events: [CheckProgress] = []
    var requestCounts: [Int] = []
    func append(_ event: CheckProgress, requestCount: Int = 0) {
        events.append(event); requestCounts.append(requestCount)
    }
}

let repositoryJSON = #"{"id":9,"name":"SyncMyAgentRules","private":false,"default_branch":"main","owner":{"id":7,"login":"octocat"},"permissions":{"push":true},"archived":false,"disabled":false}"#

actor RepositoryFixtureTransport: GitHubTransport {
    var requests: [URLRequest] = []
    var currentHead = "head"
    var blobs: [String: Data] = [:]
    var trees: [String: [[String: String]]] = [:]
    var commits: [String: (tree: String, parents: [String])] = [:]
    var counter = 0
    var loseRefResponse = false
    var advanceBeforeUpdate = false
    var refReads = 0
    var isPrivate = false
    let snapshot: Snapshot
    init(snapshot: Snapshot, unmanaged: [String: Data] = ["README.md": Data("preserved".utf8)], includeManifest: Bool = true) throws {
        self.snapshot = snapshot
        var nodes: [[String: String]] = []
        var files = unmanaged
        if includeManifest { files["manifest.json"] = try RepositoryManifest.encode(snapshot) }
        for entry in snapshot.entries.values { files[entry.relativePath] = entry.content }
        for (index, pair) in files.sorted(by: { $0.key < $1.key }).enumerated() {
            let sha = "blob\(index)"; blobs[sha] = pair.value
            let executable = snapshot.entries.values.first(where: { $0.relativePath == pair.key })?.isExecutable == true
            nodes.append(["path": pair.key, "mode": executable ? "100755" : "100644", "type": "blob", "sha": sha])
        }
        trees["tree"] = nodes; commits["head"] = ("tree", [])
    }
    func configure(lostResponse: Bool = false, advance: Bool = false) { loseRefResponse = lostResponse; advanceBeforeUpdate = advance }
    func captured() -> [URLRequest] { requests }
    func files() -> [String: Data] {
        Dictionary(uniqueKeysWithValues: (trees[commits[currentHead]!.tree] ?? []).map { ($0["path"]!, blobs[$0["sha"]!]!) })
    }
    func send(_ request: URLRequest) async throws -> GitHubResponse {
        requests.append(request)
        let path = request.url!.path
        let method = request.httpMethod ?? "GET"
        let body = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] } ?? [:]
        if path == "/repos/octocat/SyncMyAgentRules" { return .init(status: 200, data: Data(repositoryJSON.replacingOccurrences(of: "\"private\":false", with: "\"private\":\(isPrivate)").utf8), headers: [:]) }
        if path.hasSuffix("/git/ref/heads/main") {
            refReads += 1
            if advanceBeforeUpdate && refReads == 2 { currentHead = "other"; commits["other"] = ("tree", ["head"]) }
            return try response(["object": ["sha": currentHead]])
        }
        if path.contains("/git/commits/"), method == "GET" {
            let sha = request.url!.lastPathComponent; let commit = commits[sha]!
            return try response(["sha": sha, "tree": ["sha": commit.tree], "parents": commit.parents.map { ["sha": $0] }])
        }
        if path.contains("/git/trees/"), method == "GET" {
            let sha = request.url!.lastPathComponent
            return try response(["sha": sha, "truncated": false, "tree": trees[sha]!])
        }
        if path.contains("/git/blobs/"), method == "GET" {
            return try response(["encoding": "base64", "content": blobs[request.url!.lastPathComponent]!.base64EncodedString()])
        }
        counter += 1
        let sha = "created\(counter)"
        if path.hasSuffix("/git/blobs") { blobs[sha] = Data(base64Encoded: body["content"] as! String)!; return try response(["sha": sha], status: 201) }
        if path.hasSuffix("/git/trees") {
            var nodes = trees[body["base_tree"] as! String]!
            for node in body["tree"] as! [[String: Any]] {
                nodes.removeAll { $0["path"] == node["path"] as? String }
                if let nodeSHA = node["sha"] as? String { nodes.append(["path": node["path"] as! String, "sha": nodeSHA, "mode": node["mode"] as! String, "type": "blob"]) }
            }
            trees[sha] = nodes
            return try response(["sha": sha], status: 201)
        }
        if path.hasSuffix("/git/commits") { commits[sha] = (body["tree"] as! String, body["parents"] as! [String]); return try response(["sha": sha], status: 201) }
        if path.hasSuffix("/git/refs/heads/main") {
            guard body["force"] as? Bool == false else { throw GitHubError.invalidResponse }
            currentHead = body["sha"] as! String
            if loseRefResponse { loseRefResponse = false; throw URLError(.timedOut) }
            return try response(["object": ["sha": currentHead]])
        }
        throw GitHubError.invalidResponse
    }
    private func response(_ body: [String: Any], status: Int = 200) throws -> GitHubResponse { .init(status: status, data: try JSONSerialization.data(withJSONObject: body), headers: [:]) }
}

extension GitHubRepositoryTests {
    @Test
    func testCommitPreservesUnmanagedFilesAndExecutableMode() async throws {
        let old = Snapshot()
        let transport = try RepositoryFixtureTransport(snapshot: old)
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository)
        let parent = try await store.fetch()
        let entry = SyncEntry(id: .init(provider: .codex, kind: .skill, path: "hello/run.sh"), relativePath: "codex/skills/hello/run.sh", content: Data("echo hello".utf8), isExecutable: true)
        let desired = Snapshot(entries: [entry.id: entry], syncSetID: old.syncSetID)
        let result = try await store.commit(desired, parent: parent)
        #expect(result.snapshot == desired)
        let files = await transport.files()
        #expect(files["README.md"] == Data("preserved".utf8))
        #expect(files[entry.relativePath] == entry.content)
        let requests = await transport.captured()
        let ref = try #require(requests.first(where: { $0.httpMethod == "PATCH" }))
        let body = try JSONSerialization.jsonObject(with: ref.httpBody!) as! [String: Any]
        #expect(body["force"] as? Bool == false)
    }
    @Test
    func testNoOpDoesNotCreateCommit() async throws {
        let snapshot = Snapshot()
        let transport = try RepositoryFixtureTransport(snapshot: snapshot)
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository)
        let parent = try await store.fetch()
        let result = try await store.commit(snapshot, parent: parent)
        #expect(result.commitSHA == parent.commitSHA)
        let requests = await transport.captured()
        #expect(requests.allSatisfy { $0.httpMethod == "GET" })
    }
    @Test
    func testCommitSucceededButResponseLostDoesNotDuplicate() async throws {
        let snapshot = Snapshot()
        let transport = try RepositoryFixtureTransport(snapshot: snapshot)
        await transport.configure(lostResponse: true)
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository)
        let parent = try await store.fetch()
        let entry = SyncEntry(id: .init(provider: .claude, kind: .instructions, path: "CLAUDE.md"), relativePath: "claude/instructions/CLAUDE.md", content: Data("rules".utf8))
        let desired = Snapshot(entries: [entry.id: entry], syncSetID: snapshot.syncSetID)
        let result = try await store.commit(desired, parent: parent)
        #expect(result.snapshot == desired)
        let requests = await transport.captured()
        #expect(requests.filter { $0.httpMethod == "POST" && $0.url!.path.hasSuffix("/git/commits") }.count == 1)
        #expect(requests.filter { $0.httpMethod == "PATCH" }.count == 1)
    }
    @Test
    func testConcurrentCommitNeverForcesUpdate() async throws {
        let snapshot = Snapshot()
        let transport = try RepositoryFixtureTransport(snapshot: snapshot)
        let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: repository)
        let parent = try await store.fetch()
        await transport.configure(advance: true)
        // Advance on the next HEAD recheck by directly arranging the fixture's read counter.
        await transport.resetRefReads()
        let entry = SyncEntry(id: .init(provider: .codex, kind: .instructions, path: "AGENTS.md"), relativePath: "codex/instructions/AGENTS.md", content: Data("rules".utf8))
        do { _ = try await store.commit(.init(entries: [entry.id: entry], syncSetID: snapshot.syncSetID), parent: parent); Issue.record("Test failed") } catch GitHubError.remoteAdvanced { }
        let requests = await transport.captured()
        #expect(!(requests.contains { $0.httpMethod == "PATCH" }))
    }
}
extension RepositoryFixtureTransport { func resetRefReads() { refReads = 0 } }

extension GitHubRepositoryTests {
    @Test
    func testManifestRejectsAncestorCollisionAndIdentityPathMismatch() throws {
        func entry(_ path: String) -> SyncEntry { .init(id: .init(provider: .codex, kind: .skill, path: path), relativePath: "codex/skills/" + path, content: Data()) }
        let entries = [entry("a"), entry("a-b"), entry("a/file")]
        #expect(throws: (any Error).self) { try RepositoryManifest.encode(.init(entries: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) }))) }
        for id in [ItemID(provider: .codex, kind: .skill, path: "../outside"), ItemID(provider: .codex, kind: .instructions, path: "evil.md")] {
            let item = SyncEntry(id: id, relativePath: "codex/instructions/AGENTS.md", content: Data())
            #expect(throws: (any Error).self) { try RepositoryManifest.encode(.init(entries: [id: item])) }
        }
        let item = SyncEntry(id: .init(provider: .codex, kind: .mcp, path: "name/with/slash"), relativePath: "codex/mcp/wrong.json", content: Data())
        #expect(throws: (any Error).self) { try RepositoryManifest.encode(.init(entries: [item.id: item])) }
    }
}

extension GitHubRepositoryTests {
    @Test
    func testVisibilityDriftBeforeFetchIsRejected() async throws {
        for wasPrivate in [true, false] {
            let selected = RepositoryIdentity(ownerID: repository.ownerID, repositoryID: repository.repositoryID, owner: repository.owner, name: repository.name, isPrivate: wasPrivate, defaultBranch: "main")
            let metadata = repositoryJSON.replacingOccurrences(of: "\"private\":false", with: "\"private\":\(!wasPrivate)")
            let transport = GitHubStub([.init(json: metadata)])
            let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: selected)
            do { _ = try await store.fetch(); Issue.record("visibility must be reviewed again") } catch GitHubError.visibilityChanged { }
            let requests = await transport.captured()
            #expect(requests.count == 1)
        }
    }
    @Test
    func testVisibilityDriftBetweenPreviewAndCommitPreventsAllUploads() async throws {
        for wasPrivate in [true, false] {
            let snapshot = Snapshot()
            let transport = try RepositoryFixtureTransport(snapshot: snapshot)
            await transport.changeVisibility(wasPrivate)
            let selected = RepositoryIdentity(ownerID: repository.ownerID, repositoryID: repository.repositoryID, owner: repository.owner, name: repository.name, isPrivate: wasPrivate, defaultBranch: "main")
            let store = GitHubRepositoryStore(client: .init(transport: transport, token: { "token" }), repository: selected)
            let parent = try await store.fetch()
            await transport.changeVisibility(!wasPrivate)
            let entry = SyncEntry(id: .init(provider: .codex, kind: .instructions, path: "AGENTS.md"), relativePath: "codex/instructions/AGENTS.md", content: Data("new".utf8))
            do { _ = try await store.commit(Snapshot(entries: [entry.id: entry], syncSetID: snapshot.syncSetID), parent: parent); Issue.record("visibility drift must block uploads") } catch GitHubError.visibilityChanged { }
            let requests = await transport.captured()
            #expect(requests.allSatisfy { $0.httpMethod == "GET" })
        }
    }
    @Test
    func testManifestRejectsExcludedSkillAndLocalPluginPaths() throws {
        for provider in ProviderID.allCases {
            for kind in [ItemKind.skill, .localPlugin] {
                for path in ["source/.env", "source/nested/.ENV.production", "source/auth.json", "source/.credentials.json", "source/.git/config", "source/cache/file", "source/node_modules/file", "source/.system/file", "source/.trash/file"] {
                    let id = ItemID(provider: provider, kind: kind, path: path)
                    let entry = SyncEntry(id: id, relativePath: "\(provider.rawValue)/\(kind == .skill ? "skills" : "local-plugins")/\(path)", content: Data())
                    #expect(throws: (any Error).self, "\(path)") { try RepositoryManifest.encode(Snapshot(entries: [id: entry])) }
                }
            }
        }
    }
}
extension RepositoryFixtureTransport { func changeVisibility(_ value: Bool) { isPrivate = value } }
