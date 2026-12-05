import Foundation
import Testing
@testable import AISync

struct SyncPlannerTests {
    private let id = ItemID(provider: .codex, kind: .instructions, path: "AGENTS.md")
    private func entry(_ value: String) -> SyncEntry { SyncEntry(id: id, relativePath: "codex/instructions/AGENTS.md", content: Data(value.utf8)) }
    private func action(_ base: String?, _ local: String?, _ remote: String?, initial: Bool = false, unavailable: Bool = false, unmanaged: Bool = false) -> SyncAction? {
        let syncSetID = UUID()
        func snapshot(_ value: String?) -> Snapshot { Snapshot(entries: value.map { [id: entry($0)] } ?? [:], syncSetID: syncSetID) }
        let scan = ScanResult(snapshot: snapshot(local), unavailableScopes: unavailable ? [ItemScope(provider: .codex, kind: .instructions)] : [], unmanagedItems: unmanaged ? [id] : [])
        let remote = RemoteSnapshot(snapshot: snapshot(remote), repository: RepositoryIdentity(ownerID: 1, repositoryID: 2, owner: "test", name: "sync", isPrivate: false, defaultBranch: "main"), branch: "main", commitSHA: "head")
        return SyncPlanner.plan(base: initial ? nil : snapshot(base), local: scan, remote: remote).changes.first?.action
    }
    @Test
    func testInitialSyncNeverInfersDeletion() {
        #expect(action(nil, "local", nil, initial: true) == .upload)
        #expect(action(nil, nil, "remote", initial: true) == .download)
        #expect(action(nil, "local", "remote", initial: true) == .conflict)
    }
    @Test
    func testLocalOnlyChangeUploads() { #expect(action("a", "b", "a") == .upload) }
    @Test
    func testRemoteOnlyChangeDownloads() { #expect(action("a", "a", "b") == .download) }
    @Test
    func testEqualChangesConvergeWithoutCommit() { #expect(action("a", "b", "b") == .unchanged) }
    @Test
    func testDivergentEditsConflict() { #expect(action("a", "b", "c") == .conflict) }
    @Test
    func testDeleteVersusModifyConflicts() {
        #expect(action("a", nil, "b") == .conflict)
        #expect(action("a", "b", nil) == .conflict)
    }
    @Test
    func testDeletionRequiresKnownManagedBaseline() {
        #expect(action("a", nil, "a") == .deleteRemote)
        #expect(action("a", "a", nil) == .deleteLocal)
        #expect(action(nil, nil, "a") == .download)
    }
    @Test
    func testUnmanageKeepsBothFiles() { #expect(action("a", "a", "b", unmanaged: true) == .unmanage) }
    @Test
    func testUnreadableScopeNeverBecomesDeletion() { #expect(action("a", nil, "a", unavailable: true) == .unavailable) }
    @Test
    func testUnavailableSkillPreservesDescendantsWithoutBlockingSimilarlyNamedSkill() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = ProviderPaths(home: home)
        let root = paths.skillsRoot(for: .codex)
        let external = home.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("blocked-other"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try Data("external".utf8).write(to: external.appendingPathComponent("SKILL.md"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("blocked"), withDestinationURL: external)
        let rule = ItemID(provider: .codex, kind: .skill, path: "blocked/SKILL.md")
        let asset = ItemID(provider: .codex, kind: .skill, path: "blocked/assets/new.txt")
        let healthy = ItemID(provider: .codex, kind: .skill, path: "blocked-other/SKILL.md")
        func skill(_ id: ItemID) -> SyncEntry { SyncEntry(id: id, relativePath: "codex/skills/" + id.path, content: Data("rules".utf8)) }
        for upload in [true, false] {
            let syncSetID = UUID()
            let base = Snapshot(entries: [rule: skill(rule)], syncSetID: syncSetID)
            var remoteEntries = [rule: skill(rule), asset: skill(asset)]
            if !upload { remoteEntries[healthy] = skill(healthy) }
            let healthyFile = root.appendingPathComponent(healthy.path)
            if upload { try skill(healthy).content.write(to: healthyFile) }
            else { try FileManager.default.removeItem(at: healthyFile) }
            let local = try ProviderFiles(provider: .codex, paths: paths).scan()
            let remote = RemoteSnapshot(snapshot: Snapshot(entries: remoteEntries, syncSetID: syncSetID), repository: RepositoryIdentity(ownerID: 1, repositoryID: 2, owner: "test", name: "sync", isPrivate: false, defaultBranch: "main"), branch: "main", commitSHA: "head")
            let plan = SyncPlanner.plan(base: base, local: local, remote: remote)
            #expect(plan.changes.first { $0.id == rule }?.action == .unavailable)
            #expect(plan.changes.first { $0.id == asset }?.action == .unavailable)
            #expect(plan.changes.first { $0.id == healthy }?.action == (upload ? .upload : .download))
        }
    }
    @Test
    func testDeferredItemKeepsItsBaseline() {
        let second = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        let original = entry("old")
        let base = Snapshot(entries: [id: original, second: SyncEntry(id: second, relativePath: "claude/instructions/CLAUDE.md", content: Data("old".utf8))])
        let next = SyncPlanner.advancingBaseline(base: base, resolved: [second: SyncEntry(id: second, relativePath: "claude/instructions/CLAUDE.md", content: Data("new".utf8))], deleted: [], syncSetID: base.syncSetID)
        #expect(next.entries[id] == original)
        #expect(next.entries[second]?.content == Data("new".utf8))
    }
    @Test
    func testUnavailableSkillProtectsCaseAndUnicodeVariantsWithComponentBoundaries() {
        for (marker, protectedPath, otherPath) in [("Blocked", "blocked/SKILL.md", "BlockedOther/SKILL.md"), ("caf\u{e9}", "cafe\u{301}/SKILL.md", "caf\u{e9}Other/SKILL.md"), ("cafe\u{301}", "caf\u{e9}/SKILL.md", "cafe\u{301}Other/SKILL.md")] {
            let blocked = ItemID(provider: .codex, kind: .skill, path: marker)
            let protected = ItemID(provider: .codex, kind: .skill, path: protectedPath)
            let other = ItemID(provider: .codex, kind: .skill, path: otherPath)
            func skill(_ id: ItemID) -> SyncEntry { SyncEntry(id: id, relativePath: "codex/skills/" + id.path, content: Data("rules".utf8)) }
            let syncSetID = UUID()
            let entries = [protected: skill(protected), other: skill(other)]
            let remote = RemoteSnapshot(snapshot: Snapshot(entries: entries, syncSetID: syncSetID), repository: RepositoryIdentity(ownerID: 1, repositoryID: 2, owner: "test", name: "sync", isPrivate: false, defaultBranch: "main"), branch: "main", commitSHA: "head")
            let local = ScanResult(snapshot: Snapshot(), unavailableSkills: [blocked])
            for base in [Snapshot(entries: entries, syncSetID: syncSetID), nil] {
                let plan = SyncPlanner.plan(base: base, local: local, remote: remote)
                #expect(plan.changes.first { $0.id == protected }?.action == .unavailable)
                #expect(plan.changes.first { $0.id == other }?.action == (base == nil ? .download : .deleteRemote))
            }
        }
    }
}
