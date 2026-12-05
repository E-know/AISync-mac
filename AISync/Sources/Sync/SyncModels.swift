import Foundation
import CryptoKit

typealias CheckProgressHandler = @Sendable (CheckProgress) async -> Void

enum CheckProgress: Equatable, Sendable {
    case inspectingLocalFiles
    case readingPlugins(ProviderID)
    case readingSettings(ProviderID)
    case verifyingLocalFiles
    case fetchingRepository
    case fetchingManifest
    case fetchingFile(path: String, index: Int, total: Int)
    case verifyingRepository
    case comparing
}

enum ProviderID: String, Codable, CaseIterable, Sendable { case codex, claude }
enum ItemKind: String, Codable, CaseIterable, Sendable { case instructions, skill, mcp, plugin, localPlugin }
struct ItemID: Hashable, Codable, Sendable {
    let provider: ProviderID
    let kind: ItemKind
    let path: String
}
struct ItemScope: Hashable, Codable, Sendable {
    let provider: ProviderID
    let kind: ItemKind
}
struct SyncEntry: Codable, Equatable, Sendable {
    let id: ItemID
    let relativePath: String
    let content: Data
    let isExecutable: Bool
    var digest: String { Self.fingerprint(content: content, isExecutable: isExecutable) }
    init(id: ItemID, relativePath: String, content: Data, isExecutable: Bool = false) {
        self.id = id; self.relativePath = relativePath; self.content = content; self.isExecutable = isExecutable
    }
    static func fingerprint(content: Data, isExecutable: Bool) -> String {
        var bytes = content
        bytes.append(isExecutable ? 1 : 0)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
struct Snapshot: Codable, Equatable, Sendable {
    var entries: [ItemID: SyncEntry]
    let syncSetID: UUID
    init(entries: [ItemID: SyncEntry] = [:], syncSetID: UUID = UUID()) { self.entries = entries; self.syncSetID = syncSetID }
}
struct RepositoryIdentity: Codable, Equatable, Sendable {
    let ownerID: Int64
    let repositoryID: Int64
    let owner: String
    let name: String
    let isPrivate: Bool
    let defaultBranch: String
}
struct RemoteSnapshot: Codable, Equatable, Sendable {
    let snapshot: Snapshot
    let repository: RepositoryIdentity
    let branch: String
    let commitSHA: String
}
struct ScanDiagnostic: Codable, Equatable, Sendable {
    let path: String
    let message: String
}
struct ScanResult: Codable, Equatable, Sendable {
    var snapshot: Snapshot
    var diagnostics: [ScanDiagnostic]
    var fingerprints: [ItemID: String]
    var unavailableScopes: Set<ItemScope>
    var unmanagedItems: Set<ItemID>
    var sourceBindings: [SourceBinding]?
    var fileTargets: [ItemID: URL]?
    // Top-level skill names whose incomplete scans must not imply a deletion.
    var unavailableSkills: Set<ItemID>?
    var hasUnavailableItems: Bool { !unavailableScopes.isEmpty || !(unavailableSkills ?? []).isEmpty }
    func isUnavailable(_ id: ItemID) -> Bool {
        if unavailableScopes.contains(ItemScope(provider: id.provider, kind: id.kind)) { return true }
        let path = id.path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        return (unavailableSkills ?? []).contains {
            let skill = $0.path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            return $0.provider == id.provider && $0.kind == id.kind && (path == skill || path.hasPrefix(skill + "/"))
        }
    }
    init(snapshot: Snapshot, diagnostics: [ScanDiagnostic] = [], fingerprints: [ItemID: String] = [:], unavailableScopes: Set<ItemScope> = [], unmanagedItems: Set<ItemID> = [], sourceBindings: [SourceBinding]? = nil, fileTargets: [ItemID: URL]? = nil, unavailableSkills: Set<ItemID>? = nil) {
        self.snapshot = snapshot; self.diagnostics = diagnostics; self.fingerprints = fingerprints
        self.unavailableScopes = unavailableScopes; self.unmanagedItems = unmanagedItems
        self.sourceBindings = sourceBindings; self.fileTargets = fileTargets
        self.unavailableSkills = unavailableSkills
    }
}
enum Resolution: Codable, Equatable, Sendable { case local, remote, edited(SyncEntry), deferItem, delete }
enum SyncAction: String, Codable, Sendable { case unchanged, upload, download, deleteLocal, deleteRemote, conflict, unavailable, unmanage }
struct PlannedChange: Codable, Equatable, Sendable {
    let id: ItemID
    let base: SyncEntry?
    let local: SyncEntry?
    let remote: SyncEntry?
    let action: SyncAction
}
struct SyncPlan: Codable, Equatable, Sendable {
    var id: UUID = UUID()
    let base: Snapshot?
    let local: ScanResult
    let remote: RemoteSnapshot
    let changes: [PlannedChange]
}
struct FileMutation: Codable, Equatable, Sendable {
    let target: URL
    let relativePath: String
    let expectedFingerprint: String?
    let content: Data?
    let isExecutable: Bool
    let sourceBindings: [SourceBinding]?
    let relatedItems: [ItemID]?
    init(target: URL, relativePath: String? = nil, expectedFingerprint: String?, content: Data?, isExecutable: Bool = false, sourceBindings: [SourceBinding]? = nil, relatedItems: [ItemID]? = nil) {
        self.target = target; self.relativePath = relativePath ?? target.lastPathComponent
        self.expectedFingerprint = expectedFingerprint; self.content = content; self.isExecutable = isExecutable
        self.sourceBindings = sourceBindings; self.relatedItems = relatedItems
    }
}
