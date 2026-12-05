import Foundation
import Testing
@testable import AISync

private actor PreviewProgressEvents {
    enum Event: Equatable { case progress(CheckProgress), scan, fetch }
    var values: [Event] = []
    func append(_ event: Event) { values.append(event) }
}

extension SyncRecoveryTests {
    @Test func testPreviewReportsProgressBeforeTheWorkItDescribes() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("upload")
        let events = PreviewProgressEvents()
        var dependencies = fixture.dependencies()
        let scan = dependencies.scan; let fetch = dependencies.fetch
        dependencies.scan = { await events.append(.scan); return try await scan() }
        dependencies.fetch = { await events.append(.fetch); return try await fetch() }
        dependencies.progress = { await events.append(.progress($0)) }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)

        let plan = try await coordinator.preview()

        #expect(plan.changes.contains { $0.id == fixture.id && $0.action == .upload })
        #expect(await events.values == [.progress(.inspectingLocalFiles), .scan,
                                       .progress(.verifyingLocalFiles), .progress(.fetchingRepository),
                                       .fetch, .progress(.comparing)])
    }
}

extension SyncRecoveryTests {
    @Test func testPartialSkillScanUploadsHealthySkillAndPreservesUnavailableRemoteAndBaseline() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        let skillRoot = paths.skillsRoot(for: .codex)
        let healthyID = ItemID(provider: .codex, kind: .skill, path: "healthy/SKILL.md")
        let blockedID = ItemID(provider: .codex, kind: .skill, path: "blocked/SKILL.md")
        let assetID = ItemID(provider: .codex, kind: .skill, path: "blocked/assets/new.txt")
        let healthy = SyncEntry(id: healthyID, relativePath: "codex/skills/" + healthyID.path, content: Data("local rules".utf8))
        let blocked = SyncEntry(id: blockedID, relativePath: "codex/skills/" + blockedID.path, content: Data("preserved rules".utf8))
        let asset = SyncEntry(id: assetID, relativePath: "codex/skills/" + assetID.path, content: Data("remote asset".utf8))
        try FileManager.default.createDirectory(at: skillRoot.appendingPathComponent("healthy"), withIntermediateDirectories: true)
        try healthy.content.write(to: skillRoot.appendingPathComponent(healthyID.path))
        let external = fixture.root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try Data("external rules".utf8).write(to: external.appendingPathComponent("SKILL.md"))
        try FileManager.default.createSymbolicLink(at: skillRoot.appendingPathComponent("blocked"), withDestinationURL: external)
        await fixture.server.set(blocked); await fixture.server.set(asset)
        let remote = await fixture.server.fetch()
        try BaselineStore(directory: fixture.state).save(Snapshot(entries: [blockedID: blocked], syncSetID: remote.snapshot.syncSetID), repository: remote.repository)
        let files = ProviderFiles(provider: .codex, paths: paths)
        var dependencies = fixture.dependencies()
        dependencies.scan = { try files.scan() }
        dependencies.observations = { [] }
        dependencies.prepare = { desired in try files.prepare(desired: desired) }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)

        let plan = try await coordinator.preview()
        #expect(plan.local.unavailableScopes.isEmpty)
        #expect(plan.changes.first { $0.id == healthyID }?.action == .upload)
        #expect(plan.changes.first { $0.id == blockedID }?.action == .unavailable)
        #expect(plan.changes.first { $0.id == assetID }?.action == .unavailable)
        let outcome = try await coordinator.apply(plan, resolutions: [blockedID: .deferItem, assetID: .deferItem], providerIdleConfirmed: false)

        #expect(outcome.verified == [healthyID])
        #expect(outcome.deferred == [blockedID, assetID])
        #expect(!outcome.needsRecovery)
        #expect(outcome.remote.snapshot.entries == [healthyID: healthy, blockedID: blocked, assetID: asset])
        let baseline = try BaselineStore(directory: fixture.state).load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)
        #expect(baseline?.entries == [healthyID: healthy, blockedID: blocked])
        #expect(try Data(contentsOf: external.appendingPathComponent("SKILL.md")) == Data("external rules".utf8))
        #expect(!FileManager.default.fileExists(atPath: external.appendingPathComponent("assets/new.txt").path))
        #expect(await fixture.server.commits == 1)
    }

    @Test func testUploadOnlyDoesNotRequireIdleAndHasNoProviderEffects() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("upload")
        let effects = FixtureRemote()
        var dependencies = fixture.dependencies()
        dependencies.write = { _ in await effects.noteAttempt() }
        dependencies.installPlugins = { _ in await effects.noteAttempt() }
        dependencies.removePlugins = { _ in await effects.noteAttempt() }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        let outcome = try await coordinator.apply(plan, providerIdleConfirmed: false)
        #expect(!(outcome.needsRecovery)); #expect((outcome.verified) == ([fixture.id]))
        let calls = await effects.attempts; #expect((calls) == (0))
        let commits = await fixture.server.commits; #expect((commits) == (1))
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("upload"))
    }

    @Test func testLocalWritesAndPluginEffectsStillRequireIdleBeforeCommit() async throws {
        for operation in ["download", "delete", "install", "remove"] {
            let fixture = try CoordinatorFixture(); defer { fixture.remove() }
            let effects = FixtureRemote()
            var dependencies = fixture.dependencies()
            let pluginID = ItemID(provider: .claude, kind: .plugin, path: "example@market")
            let plugin = SyncEntry(id: pluginID, relativePath: "claude/plugins/example.json", content: Data("{}".utf8))
            let id: ItemID
            let resolution: Resolution?
            if operation == "install" || operation == "remove" {
                id = pluginID; resolution = operation == "remove" ? .delete : nil
                await fixture.server.set(plugin)
                dependencies.scan = { ScanResult(snapshot: Snapshot(entries: operation == "remove" ? [pluginID: plugin] : [:])) }
                dependencies.observations = { [] }; dependencies.prepare = { _ in [] }
            } else {
                id = fixture.id; resolution = operation == "delete" ? .delete : .remote
                try fixture.write("local"); await fixture.server.set(fixture.entry("remote"))
            }
            dependencies.write = { _ in await effects.noteAttempt() }
            dependencies.installPlugins = { _ in await effects.noteAttempt() }
            dependencies.removePlugins = { _ in await effects.noteAttempt() }
            let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
            let plan = try await coordinator.preview()
            do { _ = try await coordinator.apply(plan, resolutions: resolution.map { [id: $0] } ?? [:], providerIdleConfirmed: false, approvedPluginIDs: [pluginID]); Issue.record("\(operation) needs idle") }
            catch SyncCoordinator.Failure.idleConfirmationRequired { }
            let calls = await effects.attempts; #expect((calls) == (0))
            let commits = await fixture.server.commits; #expect((commits) == (0))
            let pending = try await coordinator.pendingRecovery(); #expect((pending) == nil)
        }
    }

    @Test func testUploadOnlyRecoveryWithoutIdleAndLocalRecoveryStillRequiresIdle() async throws {
        let upload = try CoordinatorFixture(); defer { upload.remove() }
        try upload.write("upload")
        let coordinator = upload.coordinator(commitFailure: true)
        let plan = try await coordinator.preview()
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: true); Issue.record("injected remote failure") }
        catch SyncCoordinator.Failure.remoteUnknown { }
        await upload.server.set(upload.entry("upload"))
        let recovered = try await coordinator.recover(providerIdleConfirmed: false)
        #expect(!(recovered.needsRecovery))
        let local = try CoordinatorFixture(); defer { local.remove() }
        await local.server.set(local.entry("download"))
        let localCoordinator = local.coordinator(failWrite: true)
        let localPlan = try await localCoordinator.preview()
        let partial = try await localCoordinator.apply(localPlan, providerIdleConfirmed: true)
        #expect((partial.needsRecovery))
        do { _ = try await localCoordinator.recover(providerIdleConfirmed: false); Issue.record("local recovery needs idle") }
        catch SyncCoordinator.Failure.idleConfirmationRequired { }
    }

    @Test func testEditedClaudeImportFailsReviewAndApplyBeforeCommitOrWrite() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try FileManager.default.createDirectory(at: paths.claudeRoot, withIntermediateDirectories: true)
        try Data("local instructions".utf8).write(to: paths.instructionFile(for: .claude))
        let id = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        let remote = SyncEntry(id: id, relativePath: "claude/instructions/CLAUDE.md", content: Data("remote instructions".utf8))
        await fixture.server.set(remote)
        let edited = SyncEntry(id: id, relativePath: remote.relativePath, content: Data("@./rules.md\n".utf8))
        let adapter = ClaudeAdapter(paths: paths, pluginInventory: [])
        let writes = FixtureRemote()
        var dependencies = fixture.dependencies()
        dependencies.scan = { try adapter.scan() }
        dependencies.observations = { try adapter.observations() }
        dependencies.prepareScoped = { desired, scopes in try adapter.prepare(desired: desired, bindings: LocalBindings(), scopes: scopes) }
        dependencies.write = { _ in await writes.noteAttempt() }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        do { _ = try await coordinator.reviewMutations(plan, resolutions: [id: .edited(edited)]); Issue.record("incoming import must fail review") }
        catch ProviderFailure.unavailableScope { }
        do { _ = try await coordinator.apply(plan, resolutions: [id: .edited(edited)], providerIdleConfirmed: true); Issue.record("incoming import must fail apply") }
        catch ProviderFailure.unavailableScope { }
        let commits = await fixture.server.commits; #expect((commits) == (0))
        let writeCount = await writes.attempts; #expect((writeCount) == (0))
        let pending = try await coordinator.pendingRecovery(); #expect((pending) == nil)
        #expect((try String(contentsOf: paths.instructionFile(for: .claude), encoding: .utf8)) == ("local instructions"))
    }

    @Test func testDeferredIncomingClaudeImportDoesNotBlockSkillDownload() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        let instructionID = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        let skillID = ItemID(provider: .claude, kind: .skill, path: "example/SKILL.md")
        await fixture.server.set(SyncEntry(id: instructionID, relativePath: "claude/instructions/CLAUDE.md", content: Data("@./rules.md\n".utf8)))
        let skill = SyncEntry(id: skillID, relativePath: "claude/skills/example/SKILL.md", content: Data("skill instructions".utf8))
        await fixture.server.set(skill)
        let adapter = ClaudeAdapter(paths: paths, pluginInventory: [])
        var dependencies = fixture.dependencies()
        dependencies.scan = { try adapter.scan() }
        dependencies.observations = { try adapter.observations() }
        dependencies.prepareScoped = { desired, scopes in try adapter.prepare(desired: desired, bindings: LocalBindings(), scopes: scopes) }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        let outcome = try await coordinator.apply(plan, resolutions: [instructionID: .deferItem], providerIdleConfirmed: true)
        #expect((outcome.verified) == ([skillID])); #expect((outcome.deferred) == ([instructionID])); #expect(!(outcome.needsRecovery))
        #expect((try Data(contentsOf: paths.skillsRoot(for: .claude).appendingPathComponent(skillID.path))) == (skill.content))
        #expect(!(FileManager.default.fileExists(atPath: paths.instructionFile(for: .claude).path)))
        let commits = await fixture.server.commits; #expect((commits) == (0))
    }

    @Test func testPluginRemovalUnknownInventoryRetainsJournalAndBaseline() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let local = FixtureRemote()
        let id = ItemID(provider: .claude, kind: .plugin, path: "fixture@marketplace")
        let plugin = SyncEntry(id: id, relativePath: "claude/plugins/fixture.json", content: Data("{}".utf8))
        await fixture.server.set(plugin); await local.set(plugin)
        var dependencies = fixture.dependencies()
        dependencies.observations = { [] }
        dependencies.scan = {
            let unknown = await local.attempts > 0
            return ScanResult(snapshot: (await local.fetch()).snapshot, unmanagedItems: unknown ? [id] : [])
        }
        dependencies.prepare = { _ in [] }
        dependencies.removePlugins = { ids in
            await local.noteAttempt()
            for id in ids { await local.remove(id) }
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        let outcome = try await coordinator.apply(plan, resolutions: [id: .delete], providerIdleConfirmed: true, approvedPluginIDs: [id])
        #expect((outcome.needsRecovery))
        #expect((outcome.failed.contains(id)))
        let pending = try await coordinator.pendingRecovery(); #expect((pending) != nil)
        let remote = await fixture.server.fetch()
        let baseline = try BaselineStore(directory: fixture.state).load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)
        #expect((baseline?.entries[id]) == (plugin))
    }

    @Test func testMutationReviewIsReadOnlyAndApplyUsesReviewedPreparation() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("old"); await fixture.server.set(fixture.entry("remote"))
        let coordinator = fixture.coordinator()
        let plan = try await coordinator.preview()
        let mutations = try await coordinator.reviewMutations(plan, resolutions: [fixture.id: .remote])
        #expect((mutations.count) == (1))
        #expect((mutations.first?.content) == (Data("remote".utf8)))
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("old"))
        #expect(!(FileManager.default.fileExists(atPath: fixture.state.appendingPathComponent("staging").path)))
        #expect(!(FileManager.default.fileExists(atPath: fixture.state.appendingPathComponent("backups").path)))
        let pending = try await coordinator.pendingRecovery(); #expect((pending) == nil)
        let commits = await fixture.server.commits; #expect((commits) == (0))
        let outcome = try await coordinator.apply(plan, resolutions: [fixture.id: .remote], providerIdleConfirmed: true)
        #expect(!(outcome.needsRecovery))
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("remote"))
    }

    @Test func testPreparationConflictBlocksReviewAndApplyBeforeSideEffects() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("old"); await fixture.server.set(fixture.entry("remote"))
        var dependencies = fixture.dependencies()
        dependencies.prepare = { _ in throw ProviderFailure.unsafeDestination }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        do { _ = try await coordinator.reviewMutations(plan, resolutions: [fixture.id: .remote]); Issue.record("conflicting preparation") }
        catch ProviderFailure.unsafeDestination { }
        do { _ = try await coordinator.apply(plan, resolutions: [fixture.id: .remote], providerIdleConfirmed: true); Issue.record("conflicting preparation") }
        catch ProviderFailure.unsafeDestination { }
        let commits = await fixture.server.commits; #expect((commits) == (0))
        let pending = try await coordinator.pendingRecovery(); #expect((pending) == nil)
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("old"))
    }

    @Test func testMutationReviewRejectsAndInvalidatesStalePlan() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("old"); await fixture.server.set(fixture.entry("remote"))
        let coordinator = fixture.coordinator()
        let plan = try await coordinator.preview()
        try fixture.write("external")
        do { _ = try await coordinator.reviewMutations(plan, resolutions: [fixture.id: .remote]); Issue.record("stale review") }
        catch SyncCoordinator.Failure.stalePlan { }
        try fixture.write("old")
        do { _ = try await coordinator.apply(plan, resolutions: [fixture.id: .remote], providerIdleConfirmed: true); Issue.record("invalidated plan") }
        catch SyncCoordinator.Failure.stalePlan { }
        let commits = await fixture.server.commits; #expect((commits) == (0))
    }

    @Test func testCoordinatedMutationRecoversAndRollsBackOnePhysicalTarget() async throws {
        for restore in [false, true] {
            let fixture = try CoordinatorFixture(); defer { fixture.remove() }
            try fixture.write("old")
            let ids = [ItemID(provider: .codex, kind: .skill, path: "design/SKILL.md"), ItemID(provider: .claude, kind: .skill, path: "review/SKILL.md")]
            let entries: @Sendable (Data) -> [ItemID: SyncEntry] = { content in
                Dictionary(uniqueKeysWithValues: ids.map { ($0, SyncEntry(id: $0, relativePath: "\($0.provider.rawValue)/skills/\($0.path)", content: content)) })
            }
            for entry in entries(Data("new".utf8)).values { await fixture.server.set(entry) }
            var dependencies = fixture.dependencies()
            dependencies.scan = {
                let content = try Data(contentsOf: fixture.file)
                let values = entries(content)
                return ScanResult(snapshot: Snapshot(entries: values), fingerprints: values.mapValues(\.digest), fileTargets: Dictionary(uniqueKeysWithValues: ids.map { ($0, fixture.file) }))
            }
            dependencies.observations = { [] }
            dependencies.prepare = { desired in
                let content = try #require(desired.entries[ids[0]]).content
                return [FileMutation(target: fixture.file, relativePath: "codex/skills/design/SKILL.md", expectedFingerprint: try SafeFileStore.fingerprint(of: fixture.file), content: content, relatedItems: ids)]
            }
            dependencies.write = { mutation in try BackupStore.applyMutation(mutation); throw CocoaError(.fileWriteUnknown) }
            let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
            let plan = try await coordinator.preview()
            let resolutions = Dictionary(uniqueKeysWithValues: ids.map { ($0, Resolution.remote) })
            let reviewed = try await coordinator.reviewMutations(plan, resolutions: resolutions)
            #expect((reviewed.count) == (1))
            #expect((Set(reviewed[0].relatedItems ?? [])) == (Set(ids)))
            let outcome = try await coordinator.apply(plan, resolutions: resolutions, providerIdleConfirmed: true)
            #expect((outcome.needsRecovery))
            #expect((try BackupStore(directory: fixture.state.appendingPathComponent("backups")).load(id: plan.id).count) == (1))
            if restore {
                try await coordinator.restoreBackup(providerIdleConfirmed: true)
                #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("old"))
            } else {
                dependencies.write = { try BackupStore.applyMutation($0) }
                let resumed = try await SyncCoordinator(dependencies: dependencies, directory: fixture.state).recover(providerIdleConfirmed: true)
                #expect((resumed.verified) == (Set(ids))); #expect(!(resumed.needsRecovery))
                let remote = await fixture.server.fetch()
                let baseline = try BaselineStore(directory: fixture.state).load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)
                #expect((Set(baseline?.entries.keys.map { $0 } ?? [])) == (Set(ids)))
            }
        }
    }

    @Test func testSourceBindingRejectsCyclesAndInvalidPaths() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let alias = fixture.root.appendingPathComponent("cycle")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: alias)
        #expect(throws: (any Error).self) { try SourceBinding.resolve(alias) }
        #expect(throws: (any Error).self) { try SourceBinding.resolve(URL(string: "https://example.com/skill")!) }
    }

    @Test func testOldLocalModelsDecodeWithoutSourceBindings() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let mutation = FileMutation(target: fixture.file, expectedFingerprint: nil, content: nil)
        let decodedMutation = try JSONDecoder().decode(FileMutation.self, from: JSONEncoder().encode(mutation))
        #expect((decodedMutation.sourceBindings) == nil)
        let scan = ScanResult(snapshot: Snapshot())
        let decodedScan = try JSONDecoder().decode(ScanResult.self, from: JSONEncoder().encode(scan))
        #expect((decodedScan.sourceBindings) == nil)
    }

    @Test func testSourceBindingResolvesAbsentDescendantsAndDeletedFinalAliasTarget() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("original")
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.root)
        let missing = fixture.root.appendingPathComponent("new/skill/SKILL.md")
        #expect((try SourceBinding.resolve(alias.appendingPathComponent("new/skill/SKILL.md"))) == (missing))
        let fileAlias = fixture.root.appendingPathComponent("file-alias")
        try FileManager.default.createSymbolicLink(at: fileAlias, withDestinationURL: fixture.file)
        let binding = SourceBinding(logical: fileAlias, resolved: try SourceBinding.resolve(fileAlias))
        try FileManager.default.removeItem(at: fixture.file)
        #expect((try SourceBinding.resolve(fileAlias)) == (fixture.file))
        #expect(throws: Never.self) { try binding.validate() }
    }

    @Test func testSourceBindingDestinationStaysStableWhenMissingDirectoryAppearsAndDisappears() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let target = fixture.root.appendingPathComponent("new/skills", isDirectory: true)
        let binding = SourceBinding(logical: target, resolved: try SourceBinding.resolve(target))
        let saved = try JSONDecoder().decode(SourceBinding.self, from: JSONEncoder().encode(binding))

        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        #expect((try SourceBinding.resolve(target)) == (binding.resolved))
        #expect(throws: Never.self) { try saved.validate() }

        try FileManager.default.removeItem(at: target)
        #expect((try SourceBinding.resolve(target)) == (binding.resolved))
        #expect(throws: Never.self) { try saved.validate() }
    }

    @Test func testSameContentSourceRetargetAfterPreviewBlocksUpload() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("upload")
        let alias = fixture.root.appendingPathComponent("alias")
        let first = fixture.root.appendingPathComponent("first")
        let second = fixture.root.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: first)
        var dependencies = fixture.dependencies()
        let scan = dependencies.scan
        dependencies.scan = {
            var result = try await scan()
            result.sourceBindings = [SourceBinding(logical: alias, resolved: try SourceBinding.resolve(alias))]
            return result
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: second)
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: true); Issue.record("source destination changed") }
        catch SyncCoordinator.Failure.stalePlan { }
        let commits = await fixture.server.commits
        #expect((commits) == (0))
    }

    @Test func testMutationBindingRejectsRetargetBeforeDirectWrite() throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("original")
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.file)
        let binding = SourceBinding(logical: alias, resolved: try SourceBinding.resolve(alias))
        let mutation = FileMutation(target: fixture.file, expectedFingerprint: try SafeFileStore.fingerprint(of: fixture.file), content: Data("replacement".utf8), sourceBindings: [binding])
        let other = fixture.root.appendingPathComponent("other")
        try Data("original".utf8).write(to: other)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: other)
        #expect(throws: (any Error).self) { try BackupStore.applyMutation(mutation) }
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("original"))
    }

    @Test func testCommittedRecoveryAndRollbackRejectRetargetedSource() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("original")
        await fixture.server.set(fixture.entry("remote"))
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.file)
        let binding = SourceBinding(logical: alias, resolved: try SourceBinding.resolve(alias))
        var dependencies = fixture.dependencies(failWrite: true)
        let scan = dependencies.scan
        dependencies.scan = {
            var result = try await scan(); result.sourceBindings = [binding]; return result
        }
        let prepare = dependencies.prepare
        dependencies.prepare = { desired in
            try await prepare(desired).map { FileMutation(target: $0.target, relativePath: $0.relativePath, expectedFingerprint: $0.expectedFingerprint, content: $0.content, isExecutable: $0.isExecutable, sourceBindings: [binding]) }
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        let outcome = try await coordinator.apply(plan, resolutions: [fixture.id: .remote], providerIdleConfirmed: true)
        #expect((outcome.needsRecovery))
        let other = fixture.root.appendingPathComponent("other")
        try Data("original".utf8).write(to: other)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: other)
        dependencies.write = { try BackupStore.applyMutation($0) }
        let resumed = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        do { _ = try await resumed.recover(providerIdleConfirmed: true); Issue.record("recovery source changed") }
        catch SyncCoordinator.Failure.stalePlan { }
        do { try await resumed.restoreBackup(providerIdleConfirmed: true); Issue.record("rollback source changed") }
        catch SyncCoordinator.Failure.stalePlan { }
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("original"))
        let pending = try await resumed.pendingRecovery()
        #expect((pending) != nil)
    }
}

@Suite(.serialized)
struct SyncRecoveryTests {
    @Test func testRemoteCommitFailureNeverWritesLocalOrAdvancesBaseline() async throws {
        let fixture = try CoordinatorFixture()
        defer { fixture.remove() }
        let entry = fixture.entry("remote")
        await fixture.server.set(entry)
        let coordinator = fixture.coordinator(commitFailure: true)
        let plan = try await coordinator.preview()
        // A local upload forces a remote operation rather than a download-only no-op.
        try fixture.write("local")
        let upload = try await coordinator.preview()
        do { _ = try await coordinator.apply(upload, resolutions: [fixture.id: .local], providerIdleConfirmed: true); Issue.record("expected failure") } catch {}
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("local"))
        #expect((try BaselineStore(directory: fixture.state).load(repository: plan.remote.repository, syncSetID: plan.remote.snapshot.syncSetID)) == nil)
        let pending = try await coordinator.pendingRecovery()
        #expect((pending?.remoteOutcome) == (.unknown))
        do { _ = try await coordinator.recover(providerIdleConfirmed: true); Issue.record("unknown outcome must not be retried") } catch {}
        let attempts = await fixture.server.attempts
        #expect((attempts) == (1))
    }

    @Test func testDownloadRequiresIdleConfirmationAndRejectsEditAfterPreview() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        await fixture.server.set(fixture.entry("remote"))
        let coordinator = fixture.coordinator()
        let plan = try await coordinator.preview()
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: false); Issue.record("expected idle confirmation") } catch {}
        try fixture.write("external edit")
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: true); Issue.record("expected stale plan") } catch {}
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("external edit"))
    }

    @Test func testCommittedJournalResumesWithoutAnotherCommitAndPreservesBackupMode() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("old")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: fixture.file.path)
        await fixture.server.set(fixture.entry("remote"))
        let coordinator = fixture.coordinator(failWrite: true)
        let plan = try await coordinator.preview()
        let outcome = try await coordinator.apply(plan, resolutions: [fixture.id: .edited(fixture.entry("merged"))], providerIdleConfirmed: true)
        #expect((outcome.needsRecovery))
        let first = await fixture.server.commits
        let resumed = try await fixture.coordinator().recover(providerIdleConfirmed: true)
        #expect(!(resumed.needsRecovery))
        let second = await fixture.server.commits
        #expect((first) == (second))
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("merged"))
        #expect((first) == (1))
        let backup = try #require(try BackupStore(directory: fixture.state.appendingPathComponent("backups")).load(id: plan.id).first)
        #expect((backup.mode) == (0o640))
        #expect((backup.content) == (Data("old".utf8)))
        let backupDirectory = fixture.state.appendingPathComponent("backups").appendingPathComponent(plan.id.uuidString)
        #expect((try FileManager.default.attributesOfItem(atPath: backupDirectory.path)[.posixPermissions] as? Int) == (0o700))
        #expect((try FileManager.default.attributesOfItem(atPath: backupDirectory.appendingPathComponent("originals.json").path)[.posixPermissions] as? Int) == (0o600))
    }

    @Test func testUnresolvedConflictAndDeleteDoNotApplyAndDeferPreservesBaseline() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("local")
        await fixture.server.set(fixture.entry("remote"))
        let coordinator = fixture.coordinator()
        let plan = try await coordinator.preview()
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: true); Issue.record("expected conflict") } catch {}
        let result = try await coordinator.apply(plan, resolutions: [fixture.id: .deferItem], providerIdleConfirmed: true)
        #expect((result.deferred) == ([fixture.id]))
        #expect((try BaselineStore(directory: fixture.state).load(repository: plan.remote.repository, syncSetID: plan.remote.snapshot.syncSetID)?.entries[fixture.id]) == nil)
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("local"))
    }
    @Test func testRawConfigurationEditBlocksUploadEvenWhenPortableEntriesMatch() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("local upload")
        let config = fixture.root.appendingPathComponent("secret.json")
        try Data("first local secret".utf8).write(to: config)
        var dependencies = fixture.dependencies()
        dependencies.observations = { [FileObservation(url: config, fingerprint: try SafeFileStore.fingerprint(of: config))] }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        try Data("changed local secret".utf8).write(to: config)
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: true); Issue.record("expected stale raw config") } catch {}
        let count = await fixture.server.commits
        #expect((count) == (0))
    }

    @Test func testLostCommitResponseReconcilesDesiredSnapshotOnce() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("upload")
        var dependencies = fixture.dependencies()
        dependencies.commit = { snapshot, parent in
            _ = try await fixture.server.commit(snapshot, parent: parent)
            throw CocoaError(.fileReadUnknown)
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let outcome = try await coordinator.apply(coordinator.preview(), providerIdleConfirmed: true)
        #expect(!(outcome.needsRecovery))
        let count = await fixture.server.commits
        #expect((count) == (1))
        let pending = try await coordinator.pendingRecovery()
        #expect((pending) == nil)
    }

    @Test func testDeletionRequiresExplicitChoice() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("initial")
        let coordinator = fixture.coordinator()
        _ = try await coordinator.apply(coordinator.preview(), providerIdleConfirmed: true)
        try FileManager.default.removeItem(at: fixture.file)
        let plan = try await coordinator.preview()
        #expect((plan.changes.first?.action) == (.deleteRemote))
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: true); Issue.record("expected explicit deletion") } catch {}
        let outcome = try await coordinator.apply(plan, resolutions: [fixture.id: .delete], providerIdleConfirmed: true)
        #expect(!(outcome.needsRecovery))
        #expect((outcome.remote.snapshot.entries[fixture.id]) == nil)
    }

    @Test func testRestoreBackupVerifiesBytesAndRestoresOriginalMode() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("original")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: fixture.file.path)
        await fixture.server.set(fixture.entry("remote"))
        var dependencies = fixture.dependencies()
        dependencies.write = { mutation in try BackupStore.applyMutation(mutation); throw CocoaError(.fileWriteUnknown) }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        _ = try await coordinator.apply(plan, resolutions: [fixture.id: .edited(fixture.entry("merged"))], providerIdleConfirmed: true)
        try await coordinator.restoreBackup(providerIdleConfirmed: true)
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("original"))
        #expect((try FileManager.default.attributesOfItem(atPath: fixture.file.path)[.posixPermissions] as? Int) == (0o640))
        let pending = try await coordinator.pendingRecovery()
        #expect((pending) == nil)
        let next = try await coordinator.preview()
        #expect((next.remote.snapshot.entries[fixture.id]?.content) == (Data("merged".utf8)))
    }

    @Test func testUnavailableClaudeConfigurationDoesNotBlockHealthyCodexDownload() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let paths = ProviderPaths(home: fixture.root)
        try Data("malformed".utf8).write(to: paths.claudeConfiguration)
        await fixture.server.set(fixture.entry("download"))
        let codex = CodexAdapter(paths: paths), claude = ClaudeAdapter(paths: paths)
        let scan: @Sendable () async throws -> ScanResult = {
            var value = try codex.scan(); let other = try claude.scan()
            value.snapshot.entries.merge(other.snapshot.entries) { _, new in new }
            value.fingerprints.merge(other.fingerprints) { _, new in new }
            value.unavailableScopes.formUnion(other.unavailableScopes); value.unmanagedItems.formUnion(other.unmanagedItems)
            return value
        }
        let coordinator = SyncCoordinator(dependencies: SyncDependencies(scan: scan, observations: { try codex.observations() + claude.observations() }, prepare: { _ in throw CocoaError(.featureUnsupported) }, fetch: { await fixture.server.fetch() }, commit: { try await fixture.server.commit($0, parent: $1) }, prepareScoped: { snapshot, scopes in
            try codex.prepare(desired: snapshot, bindings: LocalBindings(), scopes: scopes) + claude.prepare(desired: snapshot, bindings: LocalBindings(), scopes: scopes)
        }), directory: fixture.state)
        let plan = try await coordinator.preview()
        #expect((plan.local.unavailableScopes.contains(ItemScope(provider: .claude, kind: .mcp))))
        let outcome = try await coordinator.apply(plan, providerIdleConfirmed: true)
        #expect(!(outcome.needsRecovery))
        #expect((try String(contentsOf: paths.instructionFile(for: .codex), encoding: .utf8)) == ("download"))
        #expect((try String(contentsOf: paths.claudeConfiguration, encoding: .utf8)) == ("malformed"))
    }

    @Test func testPluginDeletionRequiresApprovalAndVerifiesAbsentInventory() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let local = FixtureRemote()
        let id = ItemID(provider: .claude, kind: .plugin, path: "fixture@marketplace")
        let plugin = SyncEntry(id: id, relativePath: "claude/plugins/66697874757265406d61726b6574706c616365.json", content: Data("{}".utf8))
        await fixture.server.set(plugin); await local.set(plugin)
        var dependencies = fixture.dependencies()
        dependencies.scan = { ScanResult(snapshot: (await local.fetch()).snapshot) }
        dependencies.prepare = { _ in [] }
        dependencies.removePlugins = { ids in for id in ids { await local.remove(id) } }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        do { _ = try await coordinator.apply(plan, resolutions: [id: .delete], providerIdleConfirmed: true); Issue.record("uninstall requires approval") } catch {}
        let unchanged = await fixture.server.fetch()
        #expect((unchanged.snapshot.entries[id]) == (plugin))
        let outcome = try await coordinator.apply(plan, resolutions: [id: .delete], providerIdleConfirmed: true, approvedPluginIDs: [id])
        #expect(!(outcome.needsRecovery)); #expect((outcome.verified) == ([id]))
        #expect((outcome.remote.snapshot.entries[id]) == nil)
        let inventory = await local.fetch()
        #expect((inventory.snapshot.entries[id]) == nil)
    }

    @Test func testInterruptedPluginRemovalResumesWithoutDuplicateUninstall() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let local = FixtureRemote()
        let id = ItemID(provider: .claude, kind: .plugin, path: "fixture@marketplace")
        let plugin = SyncEntry(id: id, relativePath: "claude/plugins/66697874757265406d61726b6574706c616365.json", content: Data("{}".utf8))
        await fixture.server.set(plugin); await local.set(plugin)
        var dependencies = fixture.dependencies()
        dependencies.scan = { ScanResult(snapshot: (await local.fetch()).snapshot) }
        dependencies.prepare = { _ in [] }
        dependencies.removePlugins = { ids in
            await local.noteAttempt()
            for id in ids { await local.remove(id) }
            throw CocoaError(.fileWriteUnknown)
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        let partial = try await coordinator.apply(plan, resolutions: [id: .delete], providerIdleConfirmed: true, approvedPluginIDs: [id])
        #expect((partial.needsRecovery))
        let outcome = try await coordinator.recover(providerIdleConfirmed: true, approvedPluginIDs: [id])
        #expect(!(outcome.needsRecovery))
        let count = await local.attempts
        #expect((count) == (1))
    }

    @Test func testPartialFileFailureAdvancesOnlyVerifiedItemAndResumeCompletes() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let claudeID = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        let claudeFile = fixture.root.appendingPathComponent("CLAUDE.md")
        let oldClaude = SyncEntry(id: claudeID, relativePath: "claude/instructions/CLAUDE.md", content: Data("old Claude".utf8))
        let nextClaude = SyncEntry(id: claudeID, relativePath: oldClaude.relativePath, content: Data("new Claude".utf8))
        try fixture.write("old Codex"); try oldClaude.content.write(to: claudeFile)
        await fixture.server.set(fixture.entry("new Codex")); await fixture.server.set(nextClaude)
        let remote = await fixture.server.fetch()
        let oldBase = Snapshot(entries: [fixture.id: fixture.entry("old Codex"), claudeID: oldClaude], syncSetID: remote.snapshot.syncSetID)
        try BaselineStore(directory: fixture.state).save(oldBase, repository: remote.repository)
        var dependencies = fixture.dependencies()
        dependencies.scan = { try SafeFileStore(roots: [ScanRoot(url: fixture.file, provider: .codex, kind: .instructions, relativePrefix: "codex/instructions"), ScanRoot(url: claudeFile, provider: .claude, kind: .instructions, relativePrefix: "claude/instructions")]).scan() }
        dependencies.observations = { try [fixture.file, claudeFile].map { FileObservation(url: $0, fingerprint: try SafeFileStore.fingerprint(of: $0)) } }
        dependencies.prepare = { desired in
            try [(fixture.id, fixture.file), (claudeID, claudeFile)].compactMap { id, url in
                let entry = desired.entries[id], fingerprint = try SafeFileStore.fingerprint(of: url)
                if entry?.digest == fingerprint { return nil }
                return FileMutation(target: url, expectedFingerprint: fingerprint, content: entry?.content)
            }
        }
        dependencies.write = { mutation in
            if mutation.target == claudeFile { throw CocoaError(.fileWriteUnknown) }
            try BackupStore.applyMutation(mutation)
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let outcome = try await coordinator.apply(coordinator.preview(), providerIdleConfirmed: true)
        #expect((outcome.needsRecovery)); #expect((outcome.verified) == ([fixture.id])); #expect((outcome.failed) == ([claudeID]))
        let partial = try BaselineStore(directory: fixture.state).load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)
        #expect((partial?.entries[fixture.id]) == (fixture.entry("new Codex"))); #expect((partial?.entries[claudeID]) == (oldClaude))
        dependencies.write = { try BackupStore.applyMutation($0) }
        let resumed = try await SyncCoordinator(dependencies: dependencies, directory: fixture.state).recover(providerIdleConfirmed: true)
        #expect(!(resumed.needsRecovery)); #expect((resumed.verified) == ([fixture.id, claudeID]))
    }

    @Test func testBaselineCannotBeReusedForAnotherRepositoryOwnerOrSyncSet() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let remote = await fixture.server.fetch()
        let store = BaselineStore(directory: fixture.state)
        try store.save(Snapshot(entries: [fixture.id: fixture.entry("base")], syncSetID: remote.snapshot.syncSetID), repository: remote.repository)
        let otherOwner = RepositoryIdentity(ownerID: 9, repositoryID: remote.repository.repositoryID, owner: "other", name: "sync", isPrivate: true, defaultBranch: "main")
        let otherRepository = RepositoryIdentity(ownerID: remote.repository.ownerID, repositoryID: 9, owner: "fixture", name: "other", isPrivate: true, defaultBranch: "main")
        #expect((try store.load(repository: otherOwner, syncSetID: remote.snapshot.syncSetID)) == nil)
        #expect((try store.load(repository: otherRepository, syncSetID: remote.snapshot.syncSetID)) == nil)
        #expect((try store.load(repository: remote.repository, syncSetID: UUID())) == nil)
    }

    @Test func testSymlinkAncestorCannotEscapeDestination() throws {
        let fixture = try CoordinatorFixture(), outside = try CoordinatorFixture()
        defer { fixture.remove(); outside.remove() }
        let link = fixture.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.root)
        let mutation = FileMutation(target: link.appendingPathComponent("escaped"), expectedFingerprint: nil, content: Data("unsafe".utf8))
        #expect(throws: (any Error).self) { try BackupStore.applyMutation(mutation) }
        #expect(!(FileManager.default.fileExists(atPath: outside.root.appendingPathComponent("escaped").path)))
    }

    @Test func testRestoreRejectsExternalEditAndKeepsRecoveryJournal() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("original")
        await fixture.server.set(fixture.entry("remote"))
        let coordinator = fixture.coordinator(failWrite: true)
        let plan = try await coordinator.preview()
        _ = try await coordinator.apply(plan, resolutions: [fixture.id: .remote], providerIdleConfirmed: true)
        try fixture.write("external")
        do { try await coordinator.restoreBackup(providerIdleConfirmed: true); Issue.record("external edit must remain") } catch {}
        #expect((try String(contentsOf: fixture.file, encoding: .utf8)) == ("external"))
        let pending = try await coordinator.pendingRecovery()
        #expect((pending) != nil)
    }

    @Test func testPluginInstallationRequiresPostQueryBeforeBaselineAdvances() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        let id = ItemID(provider: .claude, kind: .plugin, path: "fixture@marketplace")
        let plugin = SyncEntry(id: id, relativePath: "claude/plugins/66697874757265406d61726b6574706c616365.json", content: Data("{}".utf8))
        await fixture.server.set(plugin)
        var dependencies = fixture.dependencies()
        dependencies.prepare = { _ in [] }
        dependencies.installPlugins = { _ in }
        dependencies.verifyPlugins = { _ in [] }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        let outcome = try await coordinator.apply(plan, providerIdleConfirmed: true, approvedPluginIDs: [id])
        #expect((outcome.needsRecovery)); #expect((outcome.failed) == ([id]))
        #expect((try BaselineStore(directory: fixture.state).load(repository: plan.remote.repository, syncSetID: plan.remote.snapshot.syncSetID)?.entries[id]) == nil)
    }

}

actor FixtureRemote {
    var remote: RemoteSnapshot
    var commits = 0
    var attempts = 0
    func noteAttempt() { attempts += 1 }
    init() {
        remote = RemoteSnapshot(snapshot: Snapshot(), repository: RepositoryIdentity(ownerID: 1, repositoryID: 2, owner: "fixture", name: "sync", isPrivate: true, defaultBranch: "main"), branch: "main", commitSHA: "0")
    }
    func set(_ entry: SyncEntry) {
        var entries = remote.snapshot.entries; entries[entry.id] = entry
        remote = RemoteSnapshot(snapshot: Snapshot(entries: entries, syncSetID: remote.snapshot.syncSetID), repository: remote.repository, branch: "main", commitSHA: String(Int(remote.commitSHA)! + 1))
    }
    func fetch() -> RemoteSnapshot { remote }
    func remove(_ id: ItemID) {
        var snapshot = remote.snapshot; snapshot.entries.removeValue(forKey: id)
        remote = RemoteSnapshot(snapshot: snapshot, repository: remote.repository, branch: remote.branch, commitSHA: remote.commitSHA)
    }
    func commit(_ snapshot: Snapshot, parent: RemoteSnapshot) throws -> RemoteSnapshot {
        guard parent == remote else { throw CocoaError(.fileWriteFileExists) }
        commits += 1
        remote = RemoteSnapshot(snapshot: snapshot, repository: remote.repository, branch: "main", commitSHA: String(Int(remote.commitSHA)! + 1))
        return remote
    }
}

struct CoordinatorFixture: Sendable {
    let root: URL
    let server: FixtureRemote
    let id = ItemID(provider: .codex, kind: .instructions, path: "AGENTS.md")
    var file: URL { root.appendingPathComponent("AGENTS.md") }
    var state: URL { root.appendingPathComponent("state") }
    init(server: FixtureRemote = FixtureRemote()) throws {
        self.server = server
        root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
    func entry(_ text: String) -> SyncEntry { SyncEntry(id: id, relativePath: "codex/instructions/AGENTS.md", content: Data(text.utf8)) }
    func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
    func coordinator(commitFailure: Bool = false, failWrite: Bool = false) -> SyncCoordinator {
        SyncCoordinator(dependencies: dependencies(commitFailure: commitFailure, failWrite: failWrite), directory: state)
    }
    func dependencies(commitFailure: Bool = false, failWrite: Bool = false) -> SyncDependencies {
        SyncDependencies(scan: {
            try SafeFileStore(roots: [ScanRoot(url: file, provider: .codex, kind: .instructions, relativePrefix: "codex/instructions")]).scan()
        }, observations: { [FileObservation(url: file, fingerprint: try SafeFileStore.fingerprint(of: file))] }, prepare: { desired in
            let next = desired.entries[id]
            let current = try SafeFileStore.fingerprint(of: file)
            if next?.digest == current { return [] }
            return [FileMutation(target: file, expectedFingerprint: current, content: next?.content)]
        }, fetch: { await server.fetch() }, commit: { snapshot, parent in
            await server.noteAttempt()
            if commitFailure { throw CocoaError(.fileWriteUnknown) }
            return try await server.commit(snapshot, parent: parent)
        }, write: { mutation in if failWrite { throw CocoaError(.fileWriteUnknown) }; try BackupStore.applyMutation(mutation) })
    }
}

extension SyncRecoveryTests {
    @Test func testInitialEqualPreviewEstablishesBaselineForLaterLocalAndRemoteDeletion() async throws {
        for localDeletion in [true, false] {
            let fixture = try CoordinatorFixture(); defer { fixture.remove() }
            try fixture.write("identical")
            await fixture.server.set(fixture.entry("identical"))
            let coordinator = fixture.coordinator()
            let equal = try await coordinator.preview()
            #expect((equal.changes.first?.action) == (.unchanged))
            let baseline = try BaselineStore(directory: fixture.state).load(repository: equal.remote.repository, syncSetID: equal.remote.snapshot.syncSetID)
            #expect((baseline?.entries[fixture.id]) == (fixture.entry("identical")))
            #expect((equal.base) == (baseline))
            if localDeletion { try FileManager.default.removeItem(at: fixture.file) }
            else { await fixture.server.remove(fixture.id) }
            let next = try await coordinator.preview()
            #expect((next.changes.first?.action) == (localDeletion ? .deleteRemote : .deleteLocal))
            let commits = await fixture.server.commits
            #expect((commits) == (0))
        }
    }
}

extension SyncRecoveryTests {
    @Test func testEqualPreviewDoesNotAdvanceUnavailableOrUnmanagedItems() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("equal")
        await fixture.server.set(fixture.entry("equal"))
        for unavailable in [true, false] {
            var dependencies = fixture.dependencies()
            let scan = dependencies.scan
            dependencies.scan = {
                var value = try await scan()
                if unavailable { value.unavailableScopes.insert(ItemScope(provider: .codex, kind: .instructions)) }
                else { value.unmanagedItems.insert(fixture.id) }
                return value
            }
            let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
            let plan = try await coordinator.preview()
            #expect((plan.changes.first?.action) == (unavailable ? .unavailable : .unmanage))
            #expect((try BaselineStore(directory: fixture.state).load(repository: plan.remote.repository, syncSetID: plan.remote.snapshot.syncSetID)) == nil)
        }
    }
    @Test func testEqualPreviewRechecksLocalStateAfterRemoteFetchBeforeSavingBaseline() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("equal")
        await fixture.server.set(fixture.entry("equal"))
        var dependencies = fixture.dependencies()
        dependencies.fetch = {
            try fixture.write("external edit during fetch")
            return await fixture.server.fetch()
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        do { _ = try await coordinator.preview(); Issue.record("comparison changed before verification") } catch SyncCoordinator.Failure.stalePlan { }
        let remote = await fixture.server.fetch()
        #expect((try BaselineStore(directory: fixture.state).load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)) == nil)
    }
}

extension SyncRecoveryTests {
    @Test func testEqualPreviewRechecksRawObservationsBeforeSavingBaseline() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("equal"); await fixture.server.set(fixture.entry("equal"))
        let config = fixture.root.appendingPathComponent("raw-config.json")
        try Data("local secret".utf8).write(to: config)
        var dependencies = fixture.dependencies()
        dependencies.observations = { [FileObservation(url: config, fingerprint: try SafeFileStore.fingerprint(of: config))] }
        dependencies.fetch = {
            try Data("changed local secret".utf8).write(to: config)
            return await fixture.server.fetch()
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        do { _ = try await coordinator.preview(); Issue.record("raw configuration changed") } catch SyncCoordinator.Failure.stalePlan { }
        let remote = await fixture.server.fetch()
        #expect((try BaselineStore(directory: fixture.state).load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)) == nil)
    }
    @Test func testEqualPreviewRechecksRemoteBeforeSavingBaseline() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("equal"); await fixture.server.set(fixture.entry("equal"))
        var dependencies = fixture.dependencies()
        dependencies.fetch = {
            await fixture.server.noteAttempt()
            if await fixture.server.attempts == 2 { await fixture.server.set(fixture.entry("remote edit")) }
            return await fixture.server.fetch()
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        do { _ = try await coordinator.preview(); Issue.record("remote changed") } catch SyncCoordinator.Failure.stalePlan { }
        let remote = await fixture.server.fetch()
        #expect((try BaselineStore(directory: fixture.state).load(repository: remote.repository, syncSetID: remote.snapshot.syncSetID)) == nil)
    }
}

extension SyncRecoveryTests {
    @Test func testRemoteRevalidationFailureInvalidatesReviewedPlan() async throws {
        let fixture = try CoordinatorFixture(); defer { fixture.remove() }
        try fixture.write("upload")
        var dependencies = fixture.dependencies()
        dependencies.fetch = {
            await fixture.server.noteAttempt()
            if await fixture.server.attempts == 2 { throw GitHubError.visibilityChanged }
            return await fixture.server.fetch()
        }
        let coordinator = SyncCoordinator(dependencies: dependencies, directory: fixture.state)
        let plan = try await coordinator.preview()
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: true); Issue.record("visibility drift") } catch GitHubError.visibilityChanged { }
        do { _ = try await coordinator.apply(plan, providerIdleConfirmed: true); Issue.record("old review must be invalidated") } catch SyncCoordinator.Failure.stalePlan { }
        let commits = await fixture.server.commits
        #expect((commits) == (0))
    }
}
