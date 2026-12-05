import Foundation
import Testing
@testable import AISync

@MainActor
@Suite(.serialized)
final class AppModelTests {
    @Test
    func testRepositoryInspectionStartsImmediatelyAndFinishesAfterDuplicateRequest() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        model.creationConfirmed = true; model.initializationConfirmed = true

        model.inspectRepository()
        #expect(model.busy)
        #expect(model.isInspectingRepository)
        #expect(!(model.creationConfirmed))
        #expect(!(model.initializationConfirmed))
        model.inspectRepository()
        await waitUntil { !model.busy }

        #expect(!(model.isInspectingRepository))
        #expect(model.repositoryState == .missingOrInaccessible)
        #expect(model.error == nil)
    }

    @Test
    func testRepositoryInspectionFailureClearsProgressAndAllowsRetry() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, clientID: "test-client")

        for _ in 0..<2 {
            model.inspectRepository()
            #expect(model.busy)
            #expect(model.isInspectingRepository)
            #expect(model.error == nil)
            await waitUntil { !model.busy }
            #expect(!(model.isInspectingRepository))
            #expect(model.error == GitHubError.loginRequired.localizedDescription)
        }
    }

    @Test
    func testRepositoryInspectionIsIgnoredWhileAnotherOperationIsBusy() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        model.creationConfirmed = true; model.initializationConfirmed = true
        model.perform { await Task.yield() }

        model.inspectRepository()

        #expect(!(model.isInspectingRepository))
        #expect(model.creationConfirmed)
        #expect(model.initializationConfirmed)
        await waitUntil { !model.busy }
        #expect(model.repositoryState == nil)
    }

    @Test
    func testCheckingForChangesStartsImmediatelyAndFinishesAfterDuplicateRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let previousPlan = try #require(model.plan)
        #expect(!(model.isCheckingForChanges))

        model.checkForChanges()
        #expect(model.busy)
        #expect(model.isCheckingForChanges)
        #expect(model.checkProgress == .inspectingLocalFiles)
        model.checkForChanges()
        #expect(model.busy)
        #expect(model.isCheckingForChanges)
        #expect(model.plan?.id == previousPlan.id)
        await waitUntil { !model.busy }

        #expect(!(model.isCheckingForChanges))
        #expect(model.checkProgress == nil)
        #expect(model.error == nil)
        #expect(try #require(model.plan).id != previousPlan.id)
        #expect(!(model.visibleChanges.isEmpty))
    }

    @Test
    func testCheckingForChangesFailureClearsProgressAndAllowsRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let account = try #require(model.account)
        model.account = nil

        model.checkForChanges()
        #expect(model.busy)
        #expect(model.isCheckingForChanges)
        await waitUntil { !model.busy }

        #expect(!(model.isCheckingForChanges))
        #expect(model.error == GitHubError.loginRequired.localizedDescription)
        #expect(model.checkProgress == nil)
        model.account = account
        model.checkForChanges()
        #expect(model.isCheckingForChanges)
        #expect(model.error == nil)
        await waitUntil { !model.busy }
        #expect(!(model.isCheckingForChanges))
        #expect(model.error == nil)
        #expect(model.plan != nil)
    }

    @Test
    func testCheckingForChangesIsIgnoredWhileAnotherOperationIsBusy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let previousPlan = try #require(model.plan)
        model.applySheet = true
        model.privateReviewConfirmed = true
        model.perform { await Task.yield() }
        #expect(model.busy)

        model.checkForChanges()

        #expect(!(model.isCheckingForChanges))
        #expect(model.plan?.id == previousPlan.id)
        #expect(model.applySheet)
        #expect(model.privateReviewConfirmed)
        await waitUntil { !model.busy }
        #expect(!(model.isCheckingForChanges))
        #expect(model.error == nil)
    }

    @Test
    func testUploadReviewAllowsApplyWithoutIdleConfirmation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let upload = try #require(model.visibleChanges.first { $0.action == .upload })
        model.selected = [upload.id]
        model.reviewApply(); await waitUntil { !model.busy }
        #expect(model.applySheet); #expect(!(model.requiresProviderIdleConfirmation))
        #expect(!(model.providerIdleConfirmed))
        model.privateReviewConfirmed = true
        model.apply(); await waitUntil { !model.busy }
        #expect(model.error == nil)
        #expect(try #require(model.outcome).verified.contains(upload.id))
    }

    @Test
    func testIdleRequirementIncludesInstructionWritesAndResetsWhenSelectionChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let upload = try #require(model.visibleChanges.first { $0.action == .upload })
        let conflict = try #require(model.visibleChanges.first { $0.action == .conflict })
        model.selected = [upload.id]
        model.reviewApply(); await waitUntil { !model.busy }
        #expect(!(model.requiresProviderIdleConfirmation))
        model.selected = [conflict.id]
        #expect(model.requiresProviderIdleConfirmation); #expect(!(model.applySheet))
        model.resolutions[conflict.id] = .remote
        model.reviewApply(); await waitUntil { !model.busy }
        #expect(model.applySheet); #expect(model.requiresProviderIdleConfirmation)
        #expect(model.sharedFileChanges.isEmpty, "Instruction writes still require idle even without skill rows")
        model.privateReviewConfirmed = true
        model.apply()
        #expect(model.applySheet); #expect(model.outcome == nil)
    }

    @Test
    func testRuntimeBlocksTargetedUnknownPluginButAllowsUnrelatedUnknown() async throws {
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("fake-codex")
        let inventory = root.appendingPathComponent("inventory.json")
        let actions = root.appendingPathComponent("actions.log")
        let script = "#!/bin/sh\nif [ \"$2\" = list ]; then cat '\(inventory.path)'; else echo action >> '\(actions.path)'; printf '{\"success\":true}'; fi\n"
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        func row(_ id: String, unknown: Bool) -> [String: Any] {
            ["pluginId": id, "marketplaceName": "market", "installed": true, "enabled": true, "installPolicy": "AVAILABLE", "marketplaceSource": ["sourceType": unknown ? "unknown" : "git", "source": "https://github.com/example/plugins.git"]]
        }
        func writeInventory(targetUnknown: Bool) throws {
            try JSONSerialization.data(withJSONObject: ["installed": [row("tool@market", unknown: targetUnknown), row("other@market", unknown: true)], "available": []]).write(to: inventory)
        }
        var preferences = AppPreferences(); preferences.codexExecutable = executable.path
        let runtime = ProviderRuntime(preferences: preferences, bindings: LocalBindings())
        let id = ItemID(provider: .codex, kind: .plugin, path: "tool@market")
        let intent = PluginIntent(id: id.path, marketplace: "market", source: "https://github.com/example/plugins.git")
        let entry = SyncEntry(id: id, relativePath: "codex/plugins/tool.json", content: try JSONEncoder().encode(intent))
        try writeInventory(targetUnknown: false)
        let plans = try await runtime.pluginPlans([entry]); await runtime.approve(plans)
        let verified = try await runtime.verify([entry]); #expect(verified == [id])
        try await runtime.install([entry])
        let removalPlans = try await runtime.pluginPlans([], removing: [id])
        try JSONSerialization.data(withJSONObject: ["installed": [row("other@market", unknown: true)], "available": []]).write(to: inventory)
        await runtime.approve(try await runtime.pluginPlans([entry]))
        try writeInventory(targetUnknown: true)
        do { _ = try await runtime.pluginPlans([entry]); Issue.record("unknown target must block planning") } catch { }
        do { try await runtime.install([entry]); Issue.record("unknown target must block install") } catch { }
        await runtime.approve(removalPlans)
        do { try await runtime.remove([id]); Issue.record("unknown target must block remove") } catch { }
        do { _ = try await runtime.verify([entry]); Issue.record("unknown target must block verification") } catch { }
        #expect(!(FileManager.default.fileExists(atPath: actions.path)))
    }

    @Test
    func testStartsSignedOutWithoutInspectingCredentialsOrProviders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(directory: root, fixture: true)
        #expect(model.account == nil)
        #expect(model.plan == nil)
        #expect(!(model.busy))
        #expect(!(FileManager.default.fileExists(atPath: root.path)))
        #expect(!(model.repositoryPrivate))
    }

    @Test
    func testConflictAndDeletionRequireExplicitResolution() {
        let conflict = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        let deletion = ItemID(provider: .codex, kind: .skill, path: "old/SKILL.md")
        let entry = SyncEntry(id: conflict, relativePath: "claude/instructions/CLAUDE.md", content: Data("rules".utf8))
        let changes = [PlannedChange(id: conflict, base: nil, local: entry, remote: entry, action: .conflict), PlannedChange(id: deletion, base: nil, local: nil, remote: nil, action: .deleteRemote)]
        #expect(!(AppModel.canApply(changes: changes, selected: [conflict, deletion], resolutions: [:])))
        #expect(!(AppModel.canApply(changes: changes, selected: [conflict, deletion], resolutions: [conflict: .local])))
        #expect(AppModel.canApply(changes: changes, selected: [conflict, deletion], resolutions: [conflict: .local, deletion: .delete]))
        #expect(AppModel.canApply(changes: changes, selected: [conflict], resolutions: [conflict: .deferItem]))
    }

    @Test
    func testBulkSelectionIncludesOnlySelectableVisibleChangesAndPreservesOtherChoices() {
        let model = makeBulkSelectionModel()
        let upload = ItemID(provider: .codex, kind: .instructions, path: "AGENTS.md")
        let conflict = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        let outside = ItemID(provider: .codex, kind: .skill, path: "outside/SKILL.md")
        model.selected = [outside]
        model.resolutions[conflict] = .local
        model.selectedItem = conflict
        #expect(model.selectableChangeIDs == [upload, conflict])
        #expect(model.canChangeSelection)

        model.selectAllVisibleChanges()
        #expect(model.selected == [outside, upload, conflict])
        #expect(model.resolutions == [conflict: .local])
        #expect(model.selectedItem == conflict)

        model.deselectAllVisibleChanges()
        #expect(model.selected == [outside])
        #expect(model.resolutions == [conflict: .local])
        #expect(model.selectedItem == conflict)
    }

    @Test
    func testBulkSelectionIsNoOpWhileBusyOrRecovering() throws {
        let model = makeBulkSelectionModel()
        let upload = ItemID(provider: .codex, kind: .instructions, path: "AGENTS.md")
        model.selected = [upload]
        model.busy = true
        #expect(!(model.canChangeSelection))
        model.selectAllVisibleChanges()
        #expect(model.selected == [upload])
        model.deselectAllVisibleChanges()
        #expect(model.selected == [upload])

        model.busy = false
        let plan = try #require(model.plan)
        model.recovery = SyncJournal.Record(plan: plan, resolutions: [:], desiredRemote: plan.remote.snapshot, desiredLocal: plan.local.snapshot, observations: [], mutations: [], deferred: [], plugins: [], removedPlugins: [], remoteOutcome: .prepared)
        #expect(!(model.canChangeSelection))
        model.selectAllVisibleChanges()
        #expect(model.selected == [upload])
        model.deselectAllVisibleChanges()
        #expect(model.selected == [upload])
    }

    @Test
    func testBulkSelectionInvalidatesPreparedApplyReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let conflict = try #require(model.visibleChanges.first { $0.action == .conflict })
        let deletion = try #require(model.visibleChanges.first { $0.action == .deleteRemote })
        model.resolutions[conflict.id] = .local
        model.resolutions[deletion.id] = .delete
        model.reviewApply()
        await waitUntil { !model.busy }
        #expect(model.error == nil)
        #expect(model.applySheet)
        #expect(!(model.sharedFileChanges.isEmpty))
        model.privateReviewConfirmed = true; model.providerIdleConfirmed = true; model.pluginApprovalConfirmed = true

        model.deselectAllVisibleChanges()

        #expect(model.selected.isEmpty)
        #expect(!(model.applySheet))
        #expect(model.sharedFileChanges.isEmpty)
        #expect(!(model.privateReviewConfirmed))
        #expect(!(model.providerIdleConfirmed))
        #expect(!(model.pluginApprovalConfirmed))
    }

    @Test
    func testUnresolvedConflictCountIncludesOnlySelectedUnresolvedConflicts() {
        let model = makeBulkSelectionModel()
        let upload = ItemID(provider: .codex, kind: .instructions, path: "AGENTS.md")
        let conflict = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        model.selected = [upload]
        #expect(model.selectedUnresolvedConflictCount == 0)
        model.selected.insert(conflict)
        #expect(model.selectedUnresolvedConflictCount == 1)
        model.resolutions[conflict] = .local
        #expect(model.selectedUnresolvedConflictCount == 0)
        model.resolutions[conflict] = .deferItem
        #expect(model.selectedUnresolvedConflictCount == 0)
        model.resolutions = [:]
        model.selected.remove(conflict)
        #expect(model.selectedUnresolvedConflictCount == 0)
    }

    @Test
    func testCodexOverrideIsInitiallyUncheckedButCanBeExplicitlySelected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let overrideFile = model.directory.appendingPathComponent("fixture-home/.codex/AGENTS.override.md")
        try Data("override rules".utf8).write(to: overrideFile)

        model.checkForChanges()
        await waitUntil { !model.busy }

        #expect(model.error == nil)
        let id = ItemID(provider: .codex, kind: .instructions, path: "AGENTS.override.md")
        #expect(model.plan?.local.snapshot.entries[id]?.relativePath == "codex/instructions/AGENTS.override.md")
        #expect(model.activeCodexInstructionFile == "AGENTS.override.md")
        #expect(!(model.selected.contains(id)), "An override requires explicit selection for each new comparison")
        model.selectAllVisibleChanges()
        #expect(model.selected.contains(id))
        model.selectedItem = id
        #expect(model.currentChange?.id == id)
        model.selected.remove(id)
        #expect(model.effectiveResolutions()[id] == .deferItem)
    }

    @Test
    func testCodexUserInstructionPriorityUsesFirstNonemptyFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let folder = model.directory.appendingPathComponent("fixture-home/.codex")
        for (content, expected) in [("", "AGENTS.md"), (" \n\t", "AGENTS.md"), ("override rules", "AGENTS.override.md")] {
            try Data(content.utf8).write(to: folder.appendingPathComponent("AGENTS.override.md"))
            model.checkForChanges()
            await waitUntil { !model.busy }
            #expect(model.error == nil)
            #expect(model.activeCodexInstructionFile == expected)
        }
        try Data().write(to: folder.appendingPathComponent("AGENTS.override.md"))
        try Data().write(to: folder.appendingPathComponent("AGENTS.md"))
        model.checkForChanges()
        await waitUntil { !model.busy }
        #expect(model.activeCodexInstructionFile == nil)
    }
    @Test
    func testDifferentAccountCannotReuseSavedRepositoryBinding() throws {
        let model = AppModel(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), fixture: true)
        model.preferences.repository = AppModel.fixtureIdentity()
        model.account = GitHubAccount(id: 2, login: "other-account")
        #expect(throws: (any Error).self) { try model.validateAccountBinding() }
        #expect(model.repository == nil)
        #expect(model.plan == nil)
    }

    @Test
    func testRecoveryLocationGuardAllowsBindingsButRejectsRootAndSourceChanges() {
        let original = AppPreferences()
        var changed = original
        changed.codexRoot = "/isolated/other-root"
        #expect(!(AppModel.recoveryLocationsMatch(original, changed)))
        changed = original
        changed.claudeSources = ["authored": "/isolated/source"]
        #expect(!(AppModel.recoveryLocationsMatch(original, changed)))
        changed = original
        changed.claudeExecutable = "/isolated/claude"
        #expect(AppModel.recoveryLocationsMatch(original, changed))
    }

    @Test
    func testMissingOrInvalidPluginExecutablesExplainUnavailableInventories() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var preferences = AppPreferences()
        preferences.codexRoot = root.appendingPathComponent(".codex").path
        preferences.codexSkillsRoot = root.appendingPathComponent(".agents/skills").path
        preferences.claudeRoot = root.appendingPathComponent(".claude").path
        preferences.claudeConfiguration = root.appendingPathComponent(".claude.json").path
        for executable in ["", root.appendingPathComponent("missing-cli").path, "relative-cli"] {
            preferences.codexExecutable = executable
            preferences.claudeExecutable = executable
            let scan = try await ProviderRuntime(preferences: preferences, bindings: LocalBindings()).scan()
            for provider in ProviderID.allCases {
                #expect(scan.unavailableScopes.contains(ItemScope(provider: provider, kind: .plugin)))
                let diagnostic = try #require(scan.diagnostics.first { $0.path == "\(provider.rawValue)/plugins" })
                #expect(diagnostic.message.contains("Settings"), "An unread inventory needs an actionable setup message")
            }
            #expect(scan.snapshot.entries.isEmpty)
        }
        #expect(!(FileManager.default.fileExists(atPath: root.path)))
    }

    @Test
    func testFixtureApplyUsesCoordinatorAndVerifiesTemporaryFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let conflict = try #require(model.visibleChanges.first { $0.action == .conflict })
        let deletion = try #require(model.visibleChanges.first { $0.action == .deleteRemote })
        model.resolutions[conflict.id] = .local
        model.resolutions[deletion.id] = .delete
        #expect(model.readyToApply)
        model.privateReviewConfirmed = true; model.providerIdleConfirmed = true
        model.apply()
        let deadline = Date().addingTimeInterval(5)
        while model.busy, Date() < deadline { await Task.yield() }
        #expect(model.error == nil)
        #expect(!(try #require(model.outcome).needsRecovery))
        #expect(model.recovery == nil)
        let downloaded = root.appendingPathComponent("fixture-home/.agents/skills/design/SKILL.md")
        #expect(try String(contentsOf: downloaded, encoding: .utf8).contains("native controls"))
    }

    @Test
    func testApplyUsesConfirmedChoicesWhenSelectionChangesBeforeTaskRuns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let conflict = try #require(model.visibleChanges.first { $0.action == .conflict })
        let deletion = try #require(model.visibleChanges.first { $0.action == .deleteRemote })
        let download = try #require(model.visibleChanges.first { $0.action == .download })
        model.resolutions[conflict.id] = .local
        model.resolutions[deletion.id] = .delete
        let claudeFile = model.directory.appendingPathComponent("fixture-home/.claude/CLAUDE.md")
        let confirmedClaude = try String(contentsOf: claudeFile, encoding: .utf8)
        model.privateReviewConfirmed = true; model.providerIdleConfirmed = true

        model.apply()
        model.selected.remove(download.id)
        model.resolutions[conflict.id] = .remote
        await waitUntil { !model.busy }

        #expect(model.error == nil)
        let outcome = try #require(model.outcome)
        #expect(!(outcome.needsRecovery))
        #expect(outcome.verified.contains(download.id), "The download selected at confirmation must still apply")
        #expect(try String(contentsOf: claudeFile, encoding: .utf8) == confirmedClaude, "Later resolution edits must not replace the confirmed local choice")
        let downloaded = model.directory.appendingPathComponent("fixture-home/.agents/skills/design/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: downloaded.path))
    }

    @Test
    func testSavingNewClientIDRequiresNewLoginAndCancelsChallenge() {
        let model = AppModel(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), fixture: true)
        model.account = GitHubAccount(id: 1, login: "synthetic-preview")
        model.challenge = DeviceChallenge(deviceCode: "synthetic-device", userCode: "SYNTHETIC", verificationURI: URL(string: "https://github.com/login/device")!, expiresAt: Date().addingTimeInterval(60), interval: 5)
        model.preferences.clientID = "different-public-client-id"
        model.saveSettings()
        #expect(model.account == nil)
        #expect(model.challenge == nil)
        #expect(model.page == .connection)
    }

    @Test
    func testFailedMutationReviewKeepsConfirmationClosed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        model.privateReviewConfirmed = true; model.providerIdleConfirmed = true

        model.reviewApply()
        await waitUntil { !model.busy }

        #expect(model.error != nil, "Unresolved preparation must fail before opening confirmation")
        #expect(!(model.applySheet))
        #expect(model.sharedFileChanges.isEmpty)
        #expect(!(model.privateReviewConfirmed))
        #expect(!(model.providerIdleConfirmed))
        #expect(!(FileManager.default.fileExists(atPath: model.directory.appendingPathComponent("sync/journal.json").path)))
    }

    @Test
    func testRecoverySkillReviewShowsPhysicalTargetAndInvalidatesWhenChoicesChange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let plan = try #require(model.plan)
        let ids = [ItemID(provider: .codex, kind: .skill, path: "design/SKILL.md"), ItemID(provider: .claude, kind: .skill, path: "review/SKILL.md")]
        let target = model.directory.appendingPathComponent("shared-original/SKILL.md")
        let mutation = FileMutation(target: target, expectedFingerprint: nil, content: Data("remote".utf8), relatedItems: ids)
        let instruction = FileMutation(target: model.directory.appendingPathComponent("AGENTS.md"), expectedFingerprint: nil, content: Data("rules".utf8))
        model.recovery = SyncJournal.Record(plan: plan, resolutions: [:], desiredRemote: plan.remote.snapshot, desiredLocal: plan.local.snapshot, observations: [], mutations: [instruction, mutation], deferred: [], plugins: [], removedPlugins: [], remoteOutcome: .committed)

        model.reviewApply()
        await waitUntil { !model.busy }
        #expect(model.error == nil)
        #expect(model.applySheet)
        #expect(model.sharedFileChanges.map(\.target) == [target])
        #expect(model.sharedFileChanges.first?.relatedItems == ids)

        model.selected = []
        #expect(model.sharedFileChanges.isEmpty)
        #expect(!(model.applySheet))
        model.reviewApply()
        await waitUntil { !model.busy }
        #expect(!(model.sharedFileChanges.isEmpty))
        model.resolutions[ids[0]] = .remote
        #expect(model.sharedFileChanges.isEmpty)
        #expect(!(model.applySheet))
        model.reviewApply()
        await waitUntil { !model.busy }
        model.plan = nil
        #expect(model.sharedFileChanges.isEmpty)
        #expect(!(model.applySheet))
    }

    @Test
    func testSkillReviewPreparesDownloadWithoutWritingAndFreshCheckClearsRows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let conflict = try #require(model.visibleChanges.first { $0.action == .conflict })
        let deletion = try #require(model.visibleChanges.first { $0.action == .deleteRemote })
        model.resolutions[conflict.id] = .local
        model.resolutions[deletion.id] = .delete

        model.reviewApply()
        await waitUntil { !model.busy }

        #expect(model.error == nil)
        #expect(model.applySheet)
        let download = try #require(model.sharedFileChanges.first)
        #expect(download.relatedItems == [ItemID(provider: .codex, kind: .skill, path: "design/SKILL.md")])
        #expect(download.target.path.hasPrefix(model.directory.path + "/fixture-home/"))
        #expect(!(FileManager.default.fileExists(atPath: download.target.path)))

        model.checkForChanges()
        #expect(model.sharedFileChanges.isEmpty)
        #expect(!(model.applySheet))
        await waitUntil { !model.busy }
        #expect(model.error == nil)
    }

    @Test
    func testSavingLocalSettingsKeepsConnectionAndInvalidatesReviewedPlan() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        #expect(model.connectionReady)
        #expect(model.plan != nil)
        let account = try #require(model.account)
        let repository = try #require(model.repository)
        let rules = model.directory.appendingPathComponent("fixture-home/.codex/AGENTS.md")
        try Data("fixture edit survives settings save\n".utf8).write(to: rules)
        model.preferences.codexRoot = root.appendingPathComponent("changed-codex").path
        model.preferences.codexExecutable = root.appendingPathComponent("changed-cli").path
        model.bindingInputs["LOCAL_TOKEN"] = "temporary-binding"

        model.saveSettings()
        #expect(model.busy)
        await waitUntil { !model.busy }

        #expect(model.error == nil)
        #expect(model.account == account)
        #expect(model.repository == repository)
        #expect(model.connectionReady, "Saving local settings must rebuild the connection without signing in again")
        #expect(model.plan == nil)
        #expect(model.selected.isEmpty)
        #expect(model.bindingInputs.isEmpty)

        model.checkForChanges()
        await waitUntil { !model.busy }
        #expect(model.error == nil)
        #expect(model.plan?.remote.commitSHA == "fixture-head")
        let conflict = try #require(model.visibleChanges.first { $0.action == .conflict })
        let deletion = try #require(model.visibleChanges.first { $0.action == .deleteRemote })
        model.resolutions[conflict.id] = .local
        model.resolutions[deletion.id] = .delete
        model.privateReviewConfirmed = true; model.providerIdleConfirmed = true
        model.apply()
        await waitUntil { !model.busy }

        #expect(model.error == nil)
        #expect(!(try #require(model.outcome).needsRecovery))
        #expect(try String(contentsOf: rules, encoding: .utf8) == "fixture edit survives settings save\n")
        let downloaded = model.directory.appendingPathComponent("fixture-home/.agents/skills/design/SKILL.md")
        #expect(try String(contentsOf: downloaded, encoding: .utf8).contains("native controls"))

        model.saveSettings()
        await waitUntil { !model.busy }
        model.checkForChanges()
        await waitUntil { !model.busy }
        #expect(model.error == nil)
        #expect(model.visibleChanges.isEmpty, "A settings save must preserve the fixture remote and baseline")
    }

    @Test
    func testFailedSettingsReconnectLeavesAccountButDisablesConnectionUntilRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(directory: root, fixture: true)
        try await model.prepareFixture()
        let journal = model.directory.appendingPathComponent("sync/journal.json")
        try Data("invalid journal".utf8).write(to: journal)

        model.saveSettings()
        #expect(model.busy)
        await waitUntil { !model.busy }

        #expect(model.error != nil, "Failure to rebuild must be visible instead of reporting saved-and-connected")
        #expect(model.account != nil)
        #expect(!(model.connectionReady))
        #expect(model.plan == nil)
        try FileManager.default.removeItem(at: journal)

        model.saveSettings()
        await waitUntil { !model.busy }

        #expect(model.error == nil)
        #expect(model.connectionReady)
    }

    @Test
    func testMissingDeveloperClientIDShowsActionableAuthenticationSheet() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(directory: root, clientID: "")
        model.beginLogin()
        #expect(model.authenticationSheet)
        #expect(model.authenticationError?.contains("app developer") == true)
        #expect(model.challenge == nil)
        #expect(model.account == nil)
        #expect(!(FileManager.default.fileExists(atPath: root.path)))
    }

    @Test
    func testLoginPreparesCodeBeforeCopyingAndOpeningAndWaitsForApproval() async {
        let service = ControlledLogin()
        let effects = AuthorizationEffects()
        let model = makeLoginModel(service: service, effects: effects)
        model.beginLogin()
        await waitUntil { model.challenge != nil }
        #expect(model.challenge?.userCode == "TEST-CODE-1")
        #expect(model.authenticationSheet)
        #expect(!(model.authorizationOpened))
        #expect(effects.events.isEmpty)
        #expect(model.account == nil)
        #expect(!(model.repositorySheet))

        model.copyAuthorizationCodeAndOpenGitHub()
        #expect(effects.events == ["copy:TEST-CODE-1", "window:https://github.com/login/device"])
        #expect(model.authorizationOpened)
        #expect(model.account == nil, "Opening GitHub is not proof that the token service approved login")
        #expect(!(model.repositorySheet))

        await service.decide(deviceCode: "test-device-1", approved: true)
        await waitUntil { model.repositorySheet }
        #expect(model.account?.login == "synthetic-preview")
        #expect(model.challenge == nil)
        #expect(!(model.authenticationSheet))
        #expect(model.repositorySheet)
    }

    @Test
    func testCopyFailurePreventsOpeningAndCanBeRetried() async {
        let service = ControlledLogin()
        let effects = AuthorizationEffects()
        effects.copySucceeds = false
        let model = makeLoginModel(service: service, effects: effects)
        model.beginLogin()
        await waitUntil { model.challenge != nil }
        model.copyAuthorizationCodeAndOpenGitHub()
        #expect(effects.events == ["copy:TEST-CODE-1"])
        #expect(model.authorizationActionError != nil)
        #expect(!(model.authorizationOpened))
        #expect(model.account == nil)

        effects.copySucceeds = true
        model.copyAuthorizationCodeAndOpenGitHub()
        #expect(effects.events == ["copy:TEST-CODE-1", "copy:TEST-CODE-1", "window:https://github.com/login/device"])
        #expect(model.authorizationActionError == nil)
        #expect(model.authorizationOpened)
        model.cancelLogin()
        await service.decide(deviceCode: "test-device-1", approved: true)
    }

    @Test
    func testFailedWindowAndBrowserLaunchKeepCodeAvailableForRetry() async {
        let service = ControlledLogin()
        let effects = AuthorizationEffects()
        effects.windowSucceeds = false
        effects.browserSucceeds = false
        let model = makeLoginModel(service: service, effects: effects)
        model.beginLogin()
        await waitUntil { model.challenge != nil }
        model.copyAuthorizationCodeAndOpenGitHub()
        #expect(model.browserFallbackAvailable)
        #expect(!(model.authorizationOpened))
        #expect(effects.events == ["copy:TEST-CODE-1", "window:https://github.com/login/device"])

        model.copyAuthorizationCodeAndOpenGitHub()
        #expect(Array(effects.events.suffix(2)) == ["copy:TEST-CODE-1", "browser:https://github.com/login/device"])
        #expect(model.authorizationActionError != nil)
        #expect(!(model.authorizationOpened))
        #expect(model.challenge?.userCode == "TEST-CODE-1")
        #expect(model.authenticationSheet)
        #expect(model.account == nil)

        effects.browserSucceeds = true
        model.copyAuthorizationCodeAndOpenGitHub()
        #expect(Array(effects.events.suffix(2)) == ["copy:TEST-CODE-1", "browser:https://github.com/login/device"])
        #expect(model.authorizationActionError == nil)
        #expect(model.authorizationOpened)
        #expect(model.account == nil)
        model.cancelLogin()
        await service.decide(deviceCode: "test-device-1", approved: true)
    }

    @Test
    func testDeniedAuthenticationCanRequestAnotherCode() async {
        let service = ControlledLogin()
        let model = makeLoginModel(service: service, effects: AuthorizationEffects())
        model.beginLogin()
        await waitUntil { model.challenge != nil }
        await service.decide(deviceCode: "test-device-1", approved: false)
        await waitUntil { model.authenticationError != nil }
        #expect(model.authenticationSheet)
        #expect(model.authenticationError == GitHubError.authorizationDenied.localizedDescription)
        #expect(model.account == nil)
        #expect(model.challenge == nil)
        #expect(!(model.repositorySheet))

        model.beginLogin()
        await waitUntil { model.challenge?.userCode == "TEST-CODE-2" }
        #expect(model.authenticationError == nil)
        #expect(model.authenticationSheet)
        model.cancelLogin()
        await service.decide(deviceCode: "test-device-2", approved: true)
    }

    @Test
    func testExpiredCodeDoesNotCopyOrOpenAndCanRequestAnotherCode() async {
        let service = ControlledLogin(expiresAt: .distantPast)
        let effects = AuthorizationEffects()
        let model = makeLoginModel(service: service, effects: effects)
        model.beginLogin()
        await waitUntil { model.challenge != nil }
        model.copyAuthorizationCodeAndOpenGitHub()
        #expect(model.authenticationError == GitHubError.deviceCodeExpired.localizedDescription)
        #expect(model.authenticationSheet)
        #expect(model.challenge == nil)
        #expect(!(model.authorizationOpened))
        #expect(effects.events.isEmpty)

        await service.setExpiration(.distantFuture)
        model.beginLogin()
        await waitUntil { model.challenge?.userCode == "TEST-CODE-2" }
        await service.decide(deviceCode: "test-device-1", approved: true)
        await service.decide(deviceCode: "test-device-2", approved: false)
        await waitUntil { model.authenticationError != nil }
        #expect(model.authenticationError == GitHubError.authorizationDenied.localizedDescription)
        #expect(model.account == nil)
        #expect(!(model.repositorySheet))
    }

    @Test
    func testClosingAuthorizationWindowCancelsPendingLoginAndAllowsRetry() async throws {
        let service = ControlledLogin()
        let effects = AuthorizationEffects()
        let model = makeLoginModel(service: service, effects: effects)
        model.beginLogin()
        await waitUntil { model.challenge != nil }
        model.copyAuthorizationCodeAndOpenGitHub()
        let userClosed = try #require(effects.userClosed)

        userClosed()
        #expect(model.account == nil)
        #expect(model.challenge == nil)
        #expect(!(model.requestingChallenge))
        #expect(!(model.authenticationSheet))
        #expect(!(model.authorizationOpened))
        #expect(!(model.browserFallbackAvailable))
        #expect(model.authenticationError == nil)
        #expect(model.authorizationActionError == nil)
        #expect(effects.userClosed == nil)
        #expect(model.message == "GitHub sign-in was cancelled.")

        model.beginLogin()
        await waitUntil { model.challenge?.userCode == "TEST-CODE-2" }
        #expect(model.authenticationSheet)
        #expect(model.message == nil)
        await service.decide(deviceCode: "test-device-1", approved: true)
        await service.decide(deviceCode: "test-device-2", approved: false)
        await waitUntil { model.authenticationError != nil }
        #expect(model.authenticationError == GitHubError.authorizationDenied.localizedDescription)
        #expect(model.authenticationSheet)
        #expect(model.account == nil)
        #expect(!(model.repositorySheet))
    }

    @Test
    func testCancelledLoginIgnoresOldApprovalAndWindowCallbackDuringRetry() async throws {
        let service = ControlledLogin()
        let effects = AuthorizationEffects()
        let model = makeLoginModel(service: service, effects: effects)
        model.beginLogin()
        await waitUntil { model.challenge != nil }
        model.copyAuthorizationCodeAndOpenGitHub()
        let staleWindowCallback = try #require(effects.userClosed)
        model.cancelLogin()
        #expect(model.account == nil)
        #expect(model.challenge == nil)
        #expect(!(model.authenticationSheet))
        #expect(!(model.authorizationOpened))

        model.beginLogin()
        await waitUntil { model.challenge?.userCode == "TEST-CODE-2" }
        staleWindowCallback()
        #expect(model.challenge?.userCode == "TEST-CODE-2")
        #expect(model.authenticationSheet)
        await service.decide(deviceCode: "test-device-1", approved: true)
        await service.decide(deviceCode: "test-device-2", approved: false)
        await waitUntil { model.authenticationError != nil }
        #expect(model.authenticationError == GitHubError.authorizationDenied.localizedDescription)
        #expect(model.account == nil)
        #expect(!(model.repositorySheet))
    }

    private func makeBulkSelectionModel() -> AppModel {
        let model = AppModel(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), fixture: true)
        let actions: [(ProviderID, ItemKind, String, SyncAction)] = [
            (.codex, .instructions, "AGENTS.md", .upload),
            (.claude, .instructions, "CLAUDE.md", .conflict),
            (.codex, .skill, "blocked/SKILL.md", .unavailable),
            (.claude, .plugin, "managed@market", .unmanage),
            (.codex, .skill, "same/SKILL.md", .unchanged)]
        let changes = actions.map { PlannedChange(id: ItemID(provider: $0.0, kind: $0.1, path: $0.2), base: nil, local: nil, remote: nil, action: $0.3) }
        let snapshot = Snapshot()
        let remote = RemoteSnapshot(snapshot: snapshot, repository: AppModel.fixtureIdentity(), branch: "main", commitSHA: "selection-fixture")
        model.plan = SyncPlan(base: nil, local: ScanResult(snapshot: snapshot), remote: remote, changes: changes)
        return model
    }

    private func makeLoginModel(service: ControlledLogin, effects: AuthorizationEffects) -> AppModel {
        AppModel(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), fixture: true, loginService: service, authorizationWindow: effects, copyCode: { effects.copy($0) }, openBrowser: { effects.openBrowser($0) })
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline { await Task.yield() }
        #expect(condition(), "Timed out waiting for authentication state")
    }
}

@MainActor
private final class AuthorizationEffects: GitHubAuthorizationPresenting {
    var events: [String] = []
    var copySucceeds = true
    var windowSucceeds = true
    var browserSucceeds = true
    var userClosed: (@MainActor () -> Void)?

    func copy(_ code: String) -> Bool {
        events.append("copy:\(code)")
        return copySucceeds
    }
    func open(_ url: URL, userClosed: @escaping @MainActor () -> Void) -> Bool {
        events.append("window:\(url.absoluteString)")
        self.userClosed = userClosed
        return windowSucceeds
    }
    func openBrowser(_ url: URL) -> Bool {
        events.append("browser:\(url.absoluteString)")
        return browserSucceeds
    }
    func cancel() { userClosed = nil }
}

private actor ControlledLogin: GitHubLoginHandling {
    private var expiresAt: Date
    private var count = 0
    private var decisions: [String: Bool] = [:]
    private var waiters: [String: CheckedContinuation<Bool, Never>] = [:]

    init(expiresAt: Date = .distantFuture) { self.expiresAt = expiresAt }
    func beginDeviceLogin() -> DeviceChallenge {
        count += 1
        return DeviceChallenge(deviceCode: "test-device-\(count)", userCode: "TEST-CODE-\(count)", verificationURI: URL(string: "https://github.com/login/device")!, expiresAt: expiresAt, interval: 1)
    }
    func completeDeviceLogin(_ challenge: DeviceChallenge) async throws -> GitHubAccount {
        // Deliberately allow a late service response after cancellation so the model must reject it.
        let approved: Bool
        if let decision = decisions.removeValue(forKey: challenge.deviceCode) { approved = decision }
        else { approved = await withCheckedContinuation { waiters[challenge.deviceCode] = $0 } }
        guard approved else { throw GitHubError.authorizationDenied }
        return GitHubAccount(id: 1, login: "synthetic-preview")
    }
    func decide(deviceCode: String, approved: Bool) {
        if let waiter = waiters.removeValue(forKey: deviceCode) { waiter.resume(returning: approved) }
        else { decisions[deviceCode] = approved }
    }
    func setExpiration(_ date: Date) { expiresAt = date }
}
