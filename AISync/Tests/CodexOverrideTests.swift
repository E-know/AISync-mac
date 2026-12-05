import Foundation
import Testing
@testable import AISync

struct CodexOverrideTests {
    private let scope = Set([ItemScope(provider: .codex, kind: .instructions)])

    private func instruction(_ name: String, _ content: String) -> SyncEntry {
        let id = ItemID(provider: .codex, kind: .instructions, path: name)
        return SyncEntry(id: id, relativePath: "codex/instructions/" + name, content: Data(content.utf8))
    }

    private func write(_ name: String, _ content: String, root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: root.appendingPathComponent(name))
    }

    private func dependencies(paths: ProviderPaths, fixture: CoordinatorFixture) -> SyncDependencies {
        let adapter = CodexAdapter(paths: paths, pluginInventory: [])
        return SyncDependencies(scan: { try adapter.scan() }, observations: { try adapter.observations() }, prepare: { desired in
            try adapter.prepare(desired: desired, bindings: LocalBindings(), scopes: [ItemScope(provider: .codex, kind: .instructions)])
        }, fetch: { await fixture.server.fetch() }, commit: { try await fixture.server.commit($0, parent: $1) }, prepareScoped: { desired, scopes in
            try adapter.prepare(desired: desired, bindings: LocalBindings(), scopes: scopes)
        })
    }

    @Test
    func testScanRetainsBaseAndOverrideAtTheirExactInstructionPaths() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "base rules", root: paths.codexRoot)
        #expect(Set(paths.instructionFiles(for: .codex).map(\.lastPathComponent)) == ["AGENTS.md", "AGENTS.override.md"])
        #expect(paths.instructionFiles(for: .claude).map(\.lastPathComponent) == ["CLAUDE.md"])
        for content in ["override rules", "", " \n\t"] {
            try write("AGENTS.override.md", content, root: paths.codexRoot)
            let scan = try CodexAdapter(paths: paths, pluginInventory: []).scan()
            #expect(!(scan.unavailableScopes.contains(ItemScope(provider: .codex, kind: .instructions))))
            for expected in [instruction("AGENTS.md", "base rules"), instruction("AGENTS.override.md", content)] {
                #expect(scan.snapshot.entries[expected.id] == expected)
            }
        }
    }

    @Test
    func testPrepareWritesBothExactFilesUnderCustomCodexRoot() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let custom = fixture.root.appendingPathComponent("custom-profile")
        let paths = ProviderPaths(home: fixture.root, codexRoot: custom)
        try write("AGENTS.md", "old base", root: custom)
        try write("AGENTS.override.md", "old override", root: custom)
        let entries = [instruction("AGENTS.md", "new base"), instruction("AGENTS.override.md", "new override")]
        let desired = Snapshot(entries: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) }))
        let adapter = CodexAdapter(paths: paths, pluginInventory: [])
        let mutations = try adapter.prepare(desired: desired, bindings: LocalBindings(), scopes: scope)
        #expect(Set(mutations.map(\.target)) == [custom.appendingPathComponent("AGENTS.md"), custom.appendingPathComponent("AGENTS.override.md")])
        for mutation in mutations { try BackupStore.applyMutation(mutation) }
        #expect(try String(contentsOf: custom.appendingPathComponent("AGENTS.md"), encoding: .utf8) == "new base")
        #expect(try String(contentsOf: custom.appendingPathComponent("AGENTS.override.md"), encoding: .utf8) == "new override")
        #expect(!(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(".codex").path)))
        let invalid = instruction("nested/AGENTS.override.md", "invalid")
        #expect(throws: (any Error).self) { try adapter.prepare(desired: Snapshot(entries: [invalid.id: invalid]), bindings: LocalBindings(), scopes: scope) }
    }

    @Test
    func testDeletingOverridePreservesBaseFilenameAndContent() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "base rules", root: paths.codexRoot)
        try write("AGENTS.override.md", "override rules", root: paths.codexRoot)
        let base = instruction("AGENTS.md", "base rules")
        let mutations = try CodexAdapter(paths: paths, pluginInventory: []).prepare(desired: Snapshot(entries: [base.id: base]), bindings: LocalBindings(), scopes: scope)
        #expect(mutations.count == 1)
        let deletion = try #require(mutations.first)
        #expect(deletion.target == paths.codexRoot.appendingPathComponent("AGENTS.override.md"))
        #expect(deletion.content == nil)
        try BackupStore.applyMutation(deletion)
        #expect(try String(contentsOf: paths.instructionFile(for: .codex), encoding: .utf8) == "base rules")
        #expect(!(FileManager.default.fileExists(atPath: deletion.target.path)))
    }

    @Test
    func testUnapprovedExternalOverrideLinkCannotBeScannedOrWritten() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "base rules", root: paths.codexRoot)
        try write("SKILL.md", "safe skill", root: paths.codexSkillsRoot.appendingPathComponent("example"))
        let outside = fixture.root.appendingPathComponent("outside")
        try write("instructions.md", "outside rules", root: outside)
        try FileManager.default.createSymbolicLink(at: paths.codexRoot.appendingPathComponent("AGENTS.override.md"), withDestinationURL: outside.appendingPathComponent("instructions.md"))
        let adapter = CodexAdapter(paths: paths, pluginInventory: [])
        let scan = try adapter.scan()
        #expect(scan.unavailableScopes.contains(ItemScope(provider: .codex, kind: .instructions)))
        #expect(!(scan.snapshot.entries.keys.contains { $0.provider == .codex && $0.kind == .instructions }))
        #expect(scan.snapshot.entries[ItemID(provider: .codex, kind: .skill, path: "example/SKILL.md")]?.content == Data("safe skill".utf8))
        let entry = instruction("AGENTS.override.md", "remote rules")
        #expect(throws: (any Error).self) { try adapter.prepare(desired: Snapshot(entries: [entry.id: entry]), bindings: LocalBindings(), scopes: scope) }
        #expect(try String(contentsOf: outside.appendingPathComponent("instructions.md"), encoding: .utf8) == "outside rules")
    }

    @Test
    func testNonregularOverrideMakesOnlyInstructionScopeUnavailable() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "base rules", root: paths.codexRoot)
        try write("SKILL.md", "safe skill", root: paths.codexSkillsRoot.appendingPathComponent("example"))
        try FileManager.default.createDirectory(at: paths.codexRoot.appendingPathComponent("AGENTS.override.md"), withIntermediateDirectories: true)
        let adapter = CodexAdapter(paths: paths, pluginInventory: [])
        let scan = try adapter.scan()
        #expect(scan.unavailableScopes.contains(ItemScope(provider: .codex, kind: .instructions)))
        #expect(!(scan.snapshot.entries.keys.contains { $0.kind == .instructions }))
        #expect(scan.snapshot.entries[ItemID(provider: .codex, kind: .skill, path: "example/SKILL.md")]?.content == Data("safe skill".utf8))
        #expect(throws: (any Error).self) { try adapter.prepare(desired: scan.snapshot, bindings: LocalBindings(), scopes: scope) }
    }

    @Test
    func testOverrideRemainsReservedFromSharedSkillAliases() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let root = fixture.root.appendingPathComponent(".codex")
        try write("AGENTS.override.md", "private override rules", root: root)
        let paths = ProviderPaths(home: fixture.root, claudeSharedSkillRoots: [root])
        let alias = paths.skillsRoot(for: .claude).appendingPathComponent("reference/linked.md")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root.appendingPathComponent("AGENTS.override.md"))
        let scan = try ProviderFiles(provider: .claude, paths: paths).scan()
        #expect(scan.isUnavailable(ItemID(provider: .claude, kind: .skill, path: "reference/linked.md")))
        #expect(!(scan.snapshot.entries.keys.contains { $0.kind == .skill }))
    }

    @Test
    func testNonregularOverrideAllowsSafeSkillComparisonAndApply() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "local base", root: paths.codexRoot)
        try FileManager.default.createDirectory(at: paths.codexRoot.appendingPathComponent("AGENTS.override.md"), withIntermediateDirectories: true)
        try write("SKILL.md", "local skill", root: paths.codexSkillsRoot.appendingPathComponent("example"))
        let id = ItemID(provider: .codex, kind: .skill, path: "example/SKILL.md")
        let remote = SyncEntry(id: id, relativePath: "codex/skills/example/SKILL.md", content: Data("remote skill".utf8))
        await fixture.server.set(remote)
        let coordinator = SyncCoordinator(dependencies: dependencies(paths: paths, fixture: fixture), directory: fixture.state)
        let plan = try await coordinator.preview()
        #expect(plan.local.unavailableScopes.contains(ItemScope(provider: .codex, kind: .instructions)))
        #expect(!(plan.local.diagnostics.isEmpty))
        #expect(plan.local.snapshot.entries[id]?.content == Data("local skill".utf8))

        let outcome = try await coordinator.apply(plan, resolutions: [id: .remote], providerIdleConfirmed: true)

        #expect(!(outcome.needsRecovery))
        #expect(outcome.verified.contains(id))
        #expect(try String(contentsOf: paths.codexSkillsRoot.appendingPathComponent("example/SKILL.md"), encoding: .utf8) == "remote skill")
        #expect(try String(contentsOf: paths.instructionFile(for: .codex), encoding: .utf8) == "local base")
    }

    @Test
    func testAbsentOverrideBecomingNonregularInvalidatesSelectedInstructionApply() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "local base", root: paths.codexRoot)
        let remote = instruction("AGENTS.md", "remote base")
        await fixture.server.set(remote)
        let coordinator = SyncCoordinator(dependencies: dependencies(paths: paths, fixture: fixture), directory: fixture.state)
        let plan = try await coordinator.preview()
        try FileManager.default.createDirectory(at: paths.codexRoot.appendingPathComponent("AGENTS.override.md"), withIntermediateDirectories: true)

        do { _ = try await coordinator.apply(plan, resolutions: [remote.id: .remote], providerIdleConfirmed: true); Issue.record("A newly unreadable override must invalidate instruction selection") }
        catch SyncCoordinator.Failure.stalePlan { }

        let commits = await fixture.server.commits
        #expect(commits == 0)
        #expect(try String(contentsOf: paths.instructionFile(for: .codex), encoding: .utf8) == "local base")
    }

    @Test
    func testRecoveryRejectsNonregularOverrideRetargetedToSelectedSkill() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "local base", root: paths.codexRoot)
        let overrideURL = paths.codexRoot.appendingPathComponent("AGENTS.override.md")
        try FileManager.default.createDirectory(at: overrideURL, withIntermediateDirectories: true)
        try write("SKILL.md", "original skill", root: paths.codexSkillsRoot.appendingPathComponent("example"))
        let skillURL = paths.codexSkillsRoot.appendingPathComponent("example/SKILL.md")
        let id = ItemID(provider: .codex, kind: .skill, path: "example/SKILL.md")
        let remote = SyncEntry(id: id, relativePath: "codex/skills/example/SKILL.md", content: Data("remote skill".utf8))
        await fixture.server.set(remote)
        var syncDependencies = dependencies(paths: paths, fixture: fixture)
        syncDependencies.write = { _ in throw CocoaError(.fileWriteUnknown) }
        let coordinator = SyncCoordinator(dependencies: syncDependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        let outcome = try await coordinator.apply(plan, resolutions: [id: .remote], providerIdleConfirmed: true)
        #expect(outcome.needsRecovery)
        let pending = try await coordinator.pendingRecovery()
        #expect(pending != nil)
        #expect(try String(contentsOf: skillURL, encoding: .utf8) == "original skill")

        try FileManager.default.removeItem(at: overrideURL)
        try FileManager.default.createSymbolicLink(at: overrideURL, withDestinationURL: skillURL)
        syncDependencies.write = { try BackupStore.applyMutation($0) }
        let resumed = SyncCoordinator(dependencies: syncDependencies, directory: fixture.state)

        do { _ = try await resumed.recover(providerIdleConfirmed: true); Issue.record("Retargeted reserved instructions must stop recovery before writing the skill") }
        catch SyncCoordinator.Failure.stalePlan { }

        #expect(try String(contentsOf: skillURL, encoding: .utf8) == "original skill")
        let retained = try await resumed.pendingRecovery()
        #expect(retained != nil)
    }

    @Test
    func testUnselectedOverridePreservesBothLocalAndRemoteWhileBaseSyncs() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "local base", root: paths.codexRoot)
        try write("AGENTS.override.md", "local override", root: paths.codexRoot)
        let remoteBase = instruction("AGENTS.md", "remote base")
        let remoteOverride = instruction("AGENTS.override.md", "remote override")
        await fixture.server.set(remoteBase); await fixture.server.set(remoteOverride)
        let coordinator = SyncCoordinator(dependencies: dependencies(paths: paths, fixture: fixture), directory: fixture.state)
        let plan = try await coordinator.preview()
        let outcome = try await coordinator.apply(plan, resolutions: [remoteBase.id: .remote, remoteOverride.id: .deferItem], providerIdleConfirmed: true)
        #expect(!(outcome.needsRecovery))
        #expect(outcome.deferred.contains(remoteOverride.id))
        #expect(try String(contentsOf: paths.instructionFile(for: .codex), encoding: .utf8) == "remote base")
        #expect(try String(contentsOf: paths.codexRoot.appendingPathComponent("AGENTS.override.md"), encoding: .utf8) == "local override")
        #expect(outcome.remote.snapshot.entries[remoteOverride.id] == remoteOverride)
    }

    @Test
    func testOverrideObservationChangeAfterPreviewBlocksCommitAndWrites() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try write("AGENTS.md", "old base", root: paths.codexRoot)
        try write("AGENTS.override.md", "old override", root: paths.codexRoot)
        let base = instruction("AGENTS.md", "remote base")
        let overrideEntry = instruction("AGENTS.override.md", "remote override")
        await fixture.server.set(base); await fixture.server.set(overrideEntry)
        let coordinator = SyncCoordinator(dependencies: dependencies(paths: paths, fixture: fixture), directory: fixture.state)
        let plan = try await coordinator.preview()
        try write("AGENTS.override.md", "external edit", root: paths.codexRoot)
        do { _ = try await coordinator.apply(plan, resolutions: [base.id: .remote, overrideEntry.id: .remote], providerIdleConfirmed: true); Issue.record("Changed override must invalidate the preview") }
        catch SyncCoordinator.Failure.stalePlan { }
        let commits = await fixture.server.commits
        #expect(commits == 0)
        #expect(try String(contentsOf: paths.instructionFile(for: .codex), encoding: .utf8) == "old base")
        #expect(try String(contentsOf: paths.codexRoot.appendingPathComponent("AGENTS.override.md"), encoding: .utf8) == "external edit")
    }

    @Test
    func testPartialSyncRecoversOrRollsBackBothInstructionFilesAndModes() async throws {
        for restore in [false, true] {
            let fixture = try CoordinatorFixture(); defer { fixture.remove() }
            let paths = ProviderPaths(home: fixture.root)
            try write("AGENTS.md", "old base", root: paths.codexRoot)
            try write("AGENTS.override.md", "old override", root: paths.codexRoot)
            let baseFile = paths.instructionFile(for: .codex)
            let overrideFile = paths.codexRoot.appendingPathComponent("AGENTS.override.md")
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: baseFile.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: overrideFile.path)
            let base = instruction("AGENTS.md", "new base")
            let overrideEntry = instruction("AGENTS.override.md", "new override")
            await fixture.server.set(base); await fixture.server.set(overrideEntry)
            var syncDependencies = dependencies(paths: paths, fixture: fixture)
            syncDependencies.write = { mutation in try BackupStore.applyMutation(mutation); throw CocoaError(.fileWriteUnknown) }
            let coordinator = SyncCoordinator(dependencies: syncDependencies, directory: fixture.state)
            let plan = try await coordinator.preview()
            let outcome = try await coordinator.apply(plan, resolutions: [base.id: .remote, overrideEntry.id: .remote], providerIdleConfirmed: true)
            #expect(outcome.needsRecovery)
            let originals = try BackupStore(directory: fixture.state.appendingPathComponent("backups")).load(id: plan.id)
            #expect(Set(originals.map(\.target)) == [baseFile, overrideFile])
            if restore {
                try await coordinator.restoreBackup(providerIdleConfirmed: true)
                #expect(try String(contentsOf: baseFile, encoding: .utf8) == "old base")
                #expect(try String(contentsOf: overrideFile, encoding: .utf8) == "old override")
                #expect(try FileManager.default.attributesOfItem(atPath: baseFile.path)[.posixPermissions] as? Int == 0o640)
                #expect(try FileManager.default.attributesOfItem(atPath: overrideFile.path)[.posixPermissions] as? Int == 0o700)
            } else {
                syncDependencies.write = { try BackupStore.applyMutation($0) }
                let resumed = SyncCoordinator(dependencies: syncDependencies, directory: fixture.state)
                let result = try await resumed.recover(providerIdleConfirmed: true)
                #expect(!(result.needsRecovery))
                #expect(try String(contentsOf: baseFile, encoding: .utf8) == "new base")
                #expect(try String(contentsOf: overrideFile, encoding: .utf8) == "new override")
            }
        }
    }
}
