import Foundation

struct RepositoryCreationRequest: Sendable {
    let owner: GitHubAccount
    var name = "SyncMyAgentRules"
    var isPrivate = false
    var confirmed = false
}
enum RepositoryState: Equatable, Sendable {
    case missingOrInaccessible
    case compatible(RemoteSnapshot)
    case initializationRequired(RepositoryIdentity)
    case unrelated(RepositoryIdentity, suggestedName: String)
    case blocked(RepositoryIdentity, reason: String)
    case corrupt(RepositoryIdentity, unsupported: Bool)
}
actor RepositoryOnboarding {
    let client: GitHubClient
    private let journalURL: URL?
    private var journalLoaded = false
    private var creating = false
    private var createdRepositories: [String: RepositoryIdentity] = [:]
    private var unknownCreations = Set<String>()
    private var observations: [Int64: Observation] = [:]
    private struct Observation: Sendable { let head: String?; let tree: GitTree? }
    init(client: GitHubClient, journalURL: URL? = nil) { self.client = client; self.journalURL = journalURL }
    private struct CreationJournal: Codable {
        var pending: Set<String>
        var created: [String: RepositoryIdentity]
    }
    private func loadJournal() throws {
        guard !journalLoaded else { return }
        guard let journalURL else { journalLoaded = true; return }
        do {
            let journal = try JSONDecoder().decode(CreationJournal.self, from: Data(contentsOf: journalURL))
            unknownCreations = journal.pending; createdRepositories = journal.created
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { }
        journalLoaded = true
    }
    private func saveJournal() throws {
        guard let journalURL else { return }
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(CreationJournal(pending: unknownCreations, created: createdRepositories))
        try data.write(to: journalURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journalURL.path)
    }

    func candidates(owner: GitHubAccount) async throws -> [RepositoryIdentity] {
        var result: [RepositoryIdentity] = []
        var page = 1
        while true {
            let rows = try await client.decode([GitHubRepositoryMetadata].self, path: "/user/repos?affiliation=owner&per_page=100&page=\(page)")
            result += rows.filter { $0.owner.id == owner.id && ($0.name.lowercased() == "syncmyagentrules" || $0.name.lowercased().hasPrefix("syncmyagentrules-")) }.map(\.identity)
            if rows.count < 100 { break }
            page += 1
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func inspect(owner: GitHubAccount, name: String) async throws -> RepositoryState {
        try Self.validate(name)
        try loadJournal()
        let metadata: GitHubRepositoryMetadata
        do { metadata = try await client.decode(GitHubRepositoryMetadata.self, path: Self.path(owner: owner.login, name: name)) }
        catch let GitHubError.api(status, _, _) where status == 404 { return .missingOrInaccessible }
        guard metadata.owner.id == owner.id else { throw GitHubError.identityChanged }
        let identity = metadata.identity
        observations[identity.repositoryID] = nil
        unknownCreations.remove(Self.key(owner: owner, name: name))
        try saveJournal()
        do { try metadata.requireWritable() } catch { return .blocked(identity, reason: error.localizedDescription) }
        let store = GitHubRepositoryStore(client: client, repository: identity)
        let currentHead: String
        do { currentHead = try await store.head() }
        catch let GitHubError.api(status, message, _) where status == 409 && message.lowercased().contains("empty") {
            observations[identity.repositoryID] = Observation(head: nil, tree: nil)
            return .initializationRequired(identity)
        }
        let (_, tree) = try await store.tree(at: currentHead)
        guard try await store.head() == currentHead else { throw GitHubError.remoteAdvanced }
        if tree.tree.contains(where: { $0.path == "manifest.json" }) {
            do {
                let snapshot = try await store.snapshot(from: tree)
                return .compatible(.init(snapshot: snapshot, repository: identity, branch: identity.defaultBranch, commitSHA: currentHead))
            } catch GitHubError.unsupportedSchema { return .corrupt(identity, unsupported: true) }
            catch GitHubError.corruptManifest { return .corrupt(identity, unsupported: false) }
            catch GitHubError.unsafePath { return .corrupt(identity, unsupported: false) }
        }
        if Self.isInitializable(tree) {
            observations[identity.repositoryID] = Observation(head: currentHead, tree: tree)
            return .initializationRequired(identity)
        }
        return .unrelated(identity, suggestedName: Self.suggestion(after: name))
    }
    func create(_ request: RepositoryCreationRequest) async throws -> RepositoryIdentity {
        guard request.confirmed else { throw GitHubError.confirmationRequired }
        try Self.validate(request.name)
        guard !creating else { throw GitHubError.creationInProgress }
        try loadJournal()
        let key = Self.key(owner: request.owner, name: request.name)
        if let existing = createdRepositories[key] {
            let metadata = try await GitHubRepositoryStore(client: client, repository: existing).metadata()
            try metadata.requireWritable()
            return metadata.identity
        }
        guard !unknownCreations.contains(key) else { throw GitHubError.creationOutcomeUnknown }
        try Task.checkCancellation()
        creating = true
        defer { creating = false }
        unknownCreations.insert(key)
        try saveJournal()
        let response: GitHubResponse
        do {
            response = try await client.request("POST", path: "/user/repos", body: GitHubClient.json(CreateBody(name: request.name, private: request.isPrivate, auto_init: true)))
        } catch let GitHubError.api(status, message, retryAfter) where status < 500 && status != 408 {
            unknownCreations.remove(key)
            try saveJournal()
            throw GitHubError.api(status: status, message: message, retryAfter: retryAfter)
        } catch {
            unknownCreations.insert(key)
            // Best effort observation only: never claim ownership of an ambiguous creation.
            _ = try? await inspect(owner: request.owner, name: request.name)
            unknownCreations.insert(key)
            try saveJournal()
            throw GitHubError.creationOutcomeUnknown
        }
        guard !Task.isCancelled else { unknownCreations.insert(key); throw GitHubError.creationOutcomeUnknown }
        guard response.status == 201 else { unknownCreations.insert(key); throw GitHubError.creationOutcomeUnknown }
        let created: GitHubRepositoryMetadata
        do { created = try JSONDecoder().decode(GitHubRepositoryMetadata.self, from: response.data) }
        catch { unknownCreations.insert(key); throw GitHubError.creationOutcomeUnknown }
        guard created.owner.id == request.owner.id, created.name.lowercased() == request.name.lowercased(), created.private == request.isPrivate else { throw GitHubError.identityChanged }
        createdRepositories[key] = created.identity
        unknownCreations.remove(key)
        try saveJournal()
        do {
            let checked = try await client.decode(GitHubRepositoryMetadata.self, path: Self.path(owner: request.owner.login, name: request.name))
            guard checked.id == created.id, checked.owner.id == request.owner.id, checked.private == request.isPrivate else { throw GitHubError.identityChanged }
            try checked.requireWritable()
            return checked.identity
        } catch {
            unknownCreations.insert(key)
            try saveJournal()
            throw error
        }
    }
    func initialize(_ repository: RepositoryIdentity, confirmed: Bool = false) async throws -> RemoteSnapshot {
        guard confirmed else { throw GitHubError.confirmationRequired }
        guard let observation = observations[repository.repositoryID] else { throw GitHubError.initializationNeedsReview }
        observations[repository.repositoryID] = nil
        let store = GitHubRepositoryStore(client: client, repository: repository)
        let metadata = try await store.metadata()
        try metadata.requireWritable()
        let snapshot = Snapshot()
        let data = try RepositoryManifest.encode(snapshot)
        if let originalHead = observation.head, let originalTree = observation.tree {
            guard try await store.head() == originalHead else { throw GitHubError.initializationNeedsReview }
            let (_, checkedTree) = try await store.tree(at: originalHead)
            guard checkedTree.tree == originalTree.tree, Self.isInitializable(checkedTree) else { throw GitHubError.initializationNeedsReview }
            let blob = try await client.decode(GitSHA.self, method: "POST", path: store.path + "/git/blobs", body: GitHubClient.json(ManifestBlob(content: data.base64EncodedString(), encoding: "base64")))
            return try await store.writeTree([.init(path: "manifest.json", mode: "100644", type: "blob", sha: blob.sha)], baseTree: checkedTree.sha, parentSHA: originalHead, desired: snapshot)
        }
        // A repository can cease to be empty after confirmation; never add over a new HEAD.
        do { _ = try await store.head(); throw GitHubError.initializationNeedsReview }
        catch let GitHubError.api(status, message, _) where status == 409 && message.lowercased().contains("empty") { }
        let response: ContentsResponse
        do {
            response = try await client.decode(ContentsResponse.self, method: "PUT", path: store.path + "/contents/manifest.json", body: GitHubClient.json(InitialManifest(message: "Initialize AISync", content: data.base64EncodedString())))
        } catch {
            // An ambiguous or raced PUT must return to inspection, not overwrite or retry.
            throw GitHubError.initializationNeedsReview
        }
        let result = try await store.fetch()
        let (commit, tree) = try await store.tree(at: result.commitSHA)
        guard result.commitSHA == response.commit.sha, result.snapshot == snapshot, commit.parents.isEmpty, tree.tree.count == 1, tree.tree.first?.path == "manifest.json" else { throw GitHubError.initializationNeedsReview }
        return result
    }
    static func validate(_ name: String) throws {
        guard !name.isEmpty, name.utf8.count <= 100, name != ".", name != "..", name.unicodeScalars.allSatisfy({ (65...90).contains($0.value) || (97...122).contains($0.value) || (48...57).contains($0.value) || [45, 46, 95].contains($0.value) }) else { throw GitHubError.invalidRepositoryName }
    }
    private static func isInitializable(_ tree: GitTree) -> Bool {
        tree.tree.allSatisfy { $0.type == "blob" && $0.mode == "100644" && ["readme", "readme.md", "readme.txt", "readme.rst"].contains($0.path.lowercased()) }
    }
    private static func path(owner: String, name: String) -> String { "/repos/\(GitHubClient.component(owner))/\(GitHubClient.component(name))" }
    private static func key(owner: GitHubAccount, name: String) -> String { "\(owner.id)/\(name.lowercased())" }
    private static func suggestion(after name: String) -> String {
        if name.lowercased() == "syncmyagentrules" { return "SyncMyAgentRules-2" }
        let parts = name.split(separator: "-")
        if parts.count == 2, parts[0].lowercased() == "syncmyagentrules", let suffix = Int(parts[1]), suffix >= 2, suffix < Int.max { return "SyncMyAgentRules-\(suffix + 1)" }
        return "SyncMyAgentRules-2"
    }
}
private struct CreateBody: Encodable { let name: String; let `private`: Bool; let auto_init: Bool }
private struct ManifestBlob: Encodable { let content: String; let encoding: String }
private struct InitialManifest: Encodable { let message: String; let content: String }
private struct ContentsResponse: Decodable { let commit: GitSHA }
