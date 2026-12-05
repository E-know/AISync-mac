import Foundation

struct GitHubRepositoryStore: Sendable {
    let client: GitHubClient
    let repository: RepositoryIdentity
    var progress: CheckProgressHandler = { _ in }
    var path: String { "/repos/\(GitHubClient.component(repository.owner))/\(GitHubClient.component(repository.name))" }

    func metadata() async throws -> GitHubRepositoryMetadata {
        let metadata = try await client.decode(GitHubRepositoryMetadata.self, path: path)
        guard metadata.id == repository.repositoryID, metadata.owner.id == repository.ownerID else { throw GitHubError.identityChanged }
        guard metadata.private == repository.isPrivate else { throw GitHubError.visibilityChanged }
        guard metadata.default_branch == repository.defaultBranch else { throw GitHubError.remoteAdvanced }
        return metadata
    }
    func head() async throws -> String {
        try await client.decode(GitReference.self, path: path + "/git/ref/heads/" + GitHubClient.component(repository.defaultBranch)).object.sha
    }
    func tree(at head: String) async throws -> (GitCommit, GitTree) {
        let commit = try await client.decode(GitCommit.self, path: path + "/git/commits/" + GitHubClient.component(head))
        let tree = try await client.decode(GitTree.self, path: path + "/git/trees/" + GitHubClient.component(commit.tree.sha) + "?recursive=1")
        guard !tree.truncated else { throw GitHubError.truncatedTree }
        guard Set(tree.tree.map(\.path)).count == tree.tree.count else { throw GitHubError.invalidResponse }
        return (commit, tree)
    }
    func blob(_ sha: String) async throws -> Data {
        let blob = try await client.decode(GitBlob.self, path: path + "/git/blobs/" + GitHubClient.component(sha))
        guard blob.encoding == "base64", let data = Data(base64Encoded: blob.content, options: .ignoreUnknownCharacters) else { throw GitHubError.invalidResponse }
        return data
    }
    func fetch() async throws -> RemoteSnapshot {
        await progress(.fetchingRepository)
        _ = try await metadata()
        let currentHead = try await head()
        let (_, tree) = try await tree(at: currentHead)
        let snapshot = try await snapshot(from: tree)
        await progress(.verifyingRepository)
        guard try await head() == currentHead else { throw GitHubError.remoteAdvanced }
        return .init(snapshot: snapshot, repository: repository, branch: repository.defaultBranch, commitSHA: currentHead)
    }
    func snapshot(from tree: GitTree) async throws -> Snapshot {
        guard let manifestBlob = tree.tree.first(where: { $0.path == "manifest.json" }), manifestBlob.type == "blob", manifestBlob.mode == "100644" else { throw GitHubError.corruptManifest }
        await progress(.fetchingManifest)
        let manifest = try RepositoryManifest.decode(await blob(manifestBlob.sha))
        var entries: [ItemID: SyncEntry] = [:]
        for (index, item) in manifest.entries.enumerated() {
            guard let node = tree.tree.first(where: { $0.path == item.relativePath }), node.type == "blob", node.mode == (item.isExecutable ? "100755" : "100644") else { throw GitHubError.corruptManifest }
            await progress(.fetchingFile(path: item.relativePath, index: index + 1, total: manifest.entries.count))
            let content = try await blob(node.sha)
            let entry = SyncEntry(id: item.id, relativePath: item.relativePath, content: content, isExecutable: item.isExecutable)
            guard entry.digest == item.digest else { throw GitHubError.corruptManifest }
            entries[item.id] = entry
        }
        return .init(entries: entries, syncSetID: manifest.syncSetID)
    }
    func commit(_ snapshot: Snapshot, parent: RemoteSnapshot) async throws -> RemoteSnapshot {
        guard parent.repository.ownerID == repository.ownerID, parent.repository.repositoryID == repository.repositoryID else { throw GitHubError.identityChanged }
        guard parent.branch == repository.defaultBranch, parent.snapshot.syncSetID == snapshot.syncSetID else { throw GitHubError.remoteAdvanced }
        let metadata = try await metadata()
        try metadata.requireWritable()
        guard try await head() == parent.commitSHA else { throw GitHubError.remoteAdvanced }
        let (_, oldTree) = try await tree(at: parent.commitSHA)
        let actualParent = try await self.snapshot(from: oldTree)
        guard actualParent == parent.snapshot else { throw GitHubError.remoteAdvanced }
        if snapshot == parent.snapshot { return parent }
        let manifestData = try RepositoryManifest.encode(snapshot)
        var nodes: [TreeMutation] = []
        let oldEntries = Dictionary(uniqueKeysWithValues: parent.snapshot.entries.values.map { ($0.relativePath, $0) })
        let desiredPaths = Set(snapshot.entries.values.map(\.relativePath))
        for entry in snapshot.entries.values.sorted(by: { $0.relativePath < $1.relativePath }) {
            if oldEntries[entry.relativePath] == entry { continue }
            if let existing = oldTree.tree.first(where: { $0.path == entry.relativePath }), oldEntries[entry.relativePath] == nil {
                // Do not adopt or overwrite a file that was never managed by the previous manifest.
                guard existing.type == "blob", existing.mode == (entry.isExecutable ? "100755" : "100644"), try await blob(existing.sha) == entry.content else { throw GitHubError.unrelatedRepository }
            }
            let blob = try await client.decode(GitSHA.self, method: "POST", path: path + "/git/blobs", body: GitHubClient.json(BlobCreation(content: entry.content.base64EncodedString(), encoding: "base64")))
            nodes.append(.init(path: entry.relativePath, mode: entry.isExecutable ? "100755" : "100644", type: "blob", sha: blob.sha))
        }
        for old in oldEntries.values where !desiredPaths.contains(old.relativePath) { nodes.append(.init(path: old.relativePath, mode: old.isExecutable ? "100755" : "100644", type: "blob", sha: nil)) }
        let manifest = try await client.decode(GitSHA.self, method: "POST", path: path + "/git/blobs", body: GitHubClient.json(BlobCreation(content: manifestData.base64EncodedString(), encoding: "base64")))
        nodes.append(.init(path: "manifest.json", mode: "100644", type: "blob", sha: manifest.sha))
        return try await writeTree(nodes, baseTree: oldTree.sha, parentSHA: parent.commitSHA, desired: snapshot)
    }
    func writeTree(_ nodes: [TreeMutation], baseTree: String, parentSHA: String, desired: Snapshot) async throws -> RemoteSnapshot {
        let tree = try await client.decode(GitSHA.self, method: "POST", path: path + "/git/trees", body: GitHubClient.json(TreeCreation(base_tree: baseTree, tree: nodes)))
        let commit = try await client.decode(GitSHA.self, method: "POST", path: path + "/git/commits", body: GitHubClient.json(CommitCreation(message: "Update AISync settings", tree: tree.sha, parents: [parentSHA])))
        // The ref endpoint is not CAS. Recheck immediately before a non-force update.
        _ = try await metadata()
        guard try await head() == parentSHA else { throw GitHubError.remoteAdvanced }
        do {
            _ = try await client.request("PATCH", path: path + "/git/refs/heads/" + GitHubClient.component(repository.defaultBranch), body: GitHubClient.json(ReferenceUpdate(sha: commit.sha, force: false)))
        } catch {
            // A lost response may still have advanced the branch. Do not create a second commit.
            if let reconciled = try? await reconcile(commitSHA: commit.sha, parentSHA: parentSHA, desired: desired) { return reconciled }
            throw error
        }
        return try await reconcile(commitSHA: commit.sha, parentSHA: parentSHA, desired: desired)
    }
    private func reconcile(commitSHA: String, parentSHA: String, desired: Snapshot) async throws -> RemoteSnapshot {
        guard try await head() == commitSHA else { throw GitHubError.remoteAdvanced }
        let (commit, _) = try await tree(at: commitSHA)
        guard commit.parents.map(\.sha) == [parentSHA] else { throw GitHubError.remoteAdvanced }
        let result = try await fetch()
        guard result.commitSHA == commitSHA, result.snapshot == desired else { throw GitHubError.remoteAdvanced }
        return result
    }
}

struct RepositoryManifest: Codable, Sendable {
    let format: String
    let schemaVersion: Int
    let syncSetID: UUID
    let entries: [Entry]
    struct Entry: Codable, Sendable {
        let id: ItemID
        let relativePath: String
        let isExecutable: Bool
        let digest: String
    }
    static func encode(_ snapshot: Snapshot) throws -> Data {
        guard snapshot.entries.allSatisfy({ $0.key == $0.value.id }) else { throw GitHubError.corruptManifest }
        let hasOverride = snapshot.entries.keys.contains { $0.provider == .codex && $0.kind == .instructions && $0.path == "AGENTS.override.md" }
        let manifest = Self(format: "aisync", schemaVersion: hasOverride ? 2 : 1, syncSetID: snapshot.syncSetID, entries: snapshot.entries.values.sorted(by: { $0.relativePath < $1.relativePath }).map { .init(id: $0.id, relativePath: $0.relativePath, isExecutable: $0.isExecutable, digest: $0.digest) })
        try manifest.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(manifest)
    }
    static func decode(_ data: Data) throws -> RepositoryManifest {
        let manifest: RepositoryManifest
        do { manifest = try JSONDecoder().decode(Self.self, from: data) } catch { throw GitHubError.corruptManifest }
        guard manifest.format == "aisync" else { throw GitHubError.corruptManifest }
        guard [1, 2].contains(manifest.schemaVersion) else { throw GitHubError.unsupportedSchema }
        try manifest.validate()
        return manifest
    }
    private func validate() throws {
        do { try SafeFileStore.validateRelativePaths(entries.map(\.relativePath)) }
        catch { throw GitHubError.unsafePath }
        var ids = Set<ItemID>()
        for entry in entries {
            guard !entry.id.path.isEmpty, !entry.id.path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw GitHubError.unsafePath }
            let prefix = entry.id.provider.rawValue + "/"
            let expected: String
            switch entry.id.kind {
            case .instructions:
                let filenames = entry.id.provider == .codex ? (schemaVersion == 2 ? ["AGENTS.md", "AGENTS.override.md"] : ["AGENTS.md"]) : ["CLAUDE.md"]
                guard filenames.contains(entry.id.path) else { throw GitHubError.unsafePath }
                expected = prefix + "instructions/" + entry.id.path
            case .skill, .localPlugin:
                do { try PortableFilePolicy.validate(entry.id.path, provider: entry.id.provider, kind: entry.id.kind) } catch { throw GitHubError.unsafePath }
                expected = prefix + (entry.id.kind == .skill ? "skills/" : "local-plugins/") + entry.id.path
            case .mcp, .plugin:
                // Provider identifiers are opaque names. Encode them rather than interpreting slashes as paths.
                let encoded = entry.id.path.utf8.map { String(format: "%02x", $0) }.joined()
                expected = prefix + (entry.id.kind == .mcp ? "mcp/" : "plugins/") + encoded + ".json"
            }
            guard entry.relativePath == expected else { throw GitHubError.unsafePath }
            guard ids.insert(entry.id).inserted, entry.digest.count == 64, entry.digest.allSatisfy({ $0.isHexDigit }) else { throw GitHubError.corruptManifest }
        }
    }
}

struct GitHubRepositoryMetadata: Decodable, Sendable {
    let id: Int64
    let name: String
    let `private`: Bool
    let default_branch: String
    let owner: GitHubAccount
    let permissions: Permissions?
    let archived: Bool?
    let disabled: Bool?
    struct Permissions: Decodable, Sendable { let push: Bool? }
    var identity: RepositoryIdentity { .init(ownerID: owner.id, repositoryID: id, owner: owner.login, name: name, isPrivate: self.private, defaultBranch: default_branch) }
    func requireWritable() throws { guard permissions?.push == true, archived != true, disabled != true else { throw GitHubError.writeAccessRequired } }
}
struct GitSHA: Codable, Sendable { let sha: String }
struct GitReference: Decodable, Sendable { let object: GitSHA }
struct GitCommit: Decodable, Sendable { let sha: String; let tree: GitSHA; let parents: [GitSHA] }
struct GitTree: Decodable, Sendable {
    let sha: String
    let truncated: Bool
    let tree: [Node]
    struct Node: Decodable, Equatable, Sendable { let path: String; let mode: String; let type: String; let sha: String }
}
struct GitBlob: Decodable, Sendable { let content: String; let encoding: String }
private struct BlobCreation: Encodable { let content: String; let encoding: String }
struct TreeMutation: Encodable, Sendable {
    let path: String; let mode: String; let type: String; let sha: String?
    enum CodingKeys: String, CodingKey { case path, mode, type, sha }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path); try container.encode(mode, forKey: .mode); try container.encode(type, forKey: .type)
        if let sha { try container.encode(sha, forKey: .sha) } else { try container.encodeNil(forKey: .sha) }
    }
}
private struct TreeCreation: Encodable { let base_tree: String; let tree: [TreeMutation] }
private struct CommitCreation: Encodable { let message: String; let tree: String; let parents: [String] }
private struct ReferenceUpdate: Encodable { let sha: String; let force: Bool }
