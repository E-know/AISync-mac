import Foundation

struct BaselineStore: Sendable {
    private struct Stored: Codable { let ownerID: Int64; let repositoryID: Int64; let snapshot: Snapshot }
    let directory: URL
    private var url: URL { directory.appendingPathComponent("baseline.json") }
    func load(repository: RepositoryIdentity, syncSetID: UUID) throws -> Snapshot? {
        guard let stored = try ProtectedFiles.load(Stored.self, from: url), stored.ownerID == repository.ownerID, stored.repositoryID == repository.repositoryID, stored.snapshot.syncSetID == syncSetID else { return nil }
        return stored.snapshot
    }
    func save(_ snapshot: Snapshot, repository: RepositoryIdentity) throws {
        try ProtectedFiles.save(Stored(ownerID: repository.ownerID, repositoryID: repository.repositoryID, snapshot: snapshot), to: url)
    }
}
