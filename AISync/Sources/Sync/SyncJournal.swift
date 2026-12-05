import Foundation

struct SyncJournal: Sendable {
    enum RemoteOutcome: String, Codable, Sendable { case prepared, attempting, committed, unknown }
    enum ItemStatus: String, Codable, Sendable { case pending, verified, deferred, failed }
    struct Record: Codable, Sendable {
        let plan: SyncPlan
        let resolutions: [ItemID: Resolution]
        let desiredRemote: Snapshot
        let desiredLocal: Snapshot
        let observations: [FileObservation]
        let mutations: [FileMutation]
        let deferred: Set<ItemID>
        let plugins: [SyncEntry]
        let removedPlugins: Set<ItemID>
        var remoteOutcome: RemoteOutcome
        var committedRemote: RemoteSnapshot?
        var writtenTargets: Set<URL> = []
        var itemStatus: [ItemID: ItemStatus] = [:]
        var lastError: String?
    }
    let directory: URL
    private var url: URL { directory.appendingPathComponent("journal.json") }
    func load() throws -> Record? { try ProtectedFiles.load(Record.self, from: url) }
    func save(_ record: Record) throws { try ProtectedFiles.save(record, to: url) }
    func clear() throws {
        try ProtectedFiles.validate(url)
        if try ProtectedFiles.attributes(url) != nil { try FileManager.default.removeItem(at: url) }
    }
}
