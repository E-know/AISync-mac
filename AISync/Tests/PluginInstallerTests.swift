import Foundation
import Testing
@testable import AISync

final class PluginInstallerTests {
    private let executable = URL(fileURLWithPath: "/fixture/claude")
    private var intent: PluginIntent { PluginIntent(id: "tool@market", marketplace: "market", source: "owner/repo", ref: "v1", enabled: false) }
    @Test
    func testPlanRestoresSourcePinInstallAndDisabledUsingArgumentArrays() throws {
        let plan = try PluginInstaller(provider: .claude, executable: executable).plan(desired: [intent], installed: [])
        #expect(plan.commands.map(\.arguments) == [
            ["--setting-sources", "user", "plugin", "marketplace", "add", "owner/repo#v1", "--scope", "user", "--json"],
            ["--setting-sources", "user", "plugin", "install", "tool@market", "--scope", "user", "--json"],
            ["--setting-sources", "user", "plugin", "disable", "tool@market", "--scope", "user", "--json"]])
        #expect(Set(plan.commands.map(\.executable)) == [executable])
        #expect(!(plan.commands.contains { $0.arguments.contains("-y") }))
    }
    @Test
    func testMatchingInventoryDoesNotReinstall() throws {
        let plan = try PluginInstaller(provider: .claude, executable: executable).plan(desired: [intent], installed: [PluginInstallation(intent: intent, scope: "user")])
        #expect(plan.commands.isEmpty)
    }
    @Test
    func testClaudeEnablePlanReadsOnlyUserSettingsWithoutReinstalling() throws {
        let enabled = PluginIntent(id: "tool@market", marketplace: "market", source: "owner/repo", ref: "v1", enabled: true)
        let plan = try PluginInstaller(provider: .claude, executable: executable).plan(desired: [enabled], installed: [PluginInstallation(intent: intent, scope: "user")])
        #expect(plan.commands.map(\.arguments) == [["--setting-sources", "user", "plugin", "enable", "tool@market", "--scope", "user", "--json"]])
    }
    @Test
    func testClaudeActionUsesFinalJSONLine() throws {
        let output = Data("Installing...\n{\"command\":\"install\",\"outcome\":\"ok\",\"message\":\"Installed\"}\n".utf8)
        #expect(throws: Never.self) { try PluginInstaller.validateActionOutput(output, provider: .claude) }
        #expect(throws: (any Error).self) { try PluginInstaller.validateActionOutput(Data(#"{"command":"install","outcome":"failed","message":"credential-secret"}"#.utf8), provider: .claude) }
    }
    @Test
    func testMissingDependencyAndLocalCacheSourceAreActionableFailures() throws {
        let missing = PluginIntent(id: "tool@market", marketplace: "market", source: "owner/repo", enabled: true, dependencies: ["missing@market"])
        #expect(throws: (any Error).self) { try PluginInstaller(provider: .claude, executable: executable).plan(desired: [missing], installed: []) }
        let cache = PluginIntent(id: "tool@market", marketplace: "market", source: "/Users/person/.claude/plugins/cache/package", enabled: true)
        #expect(throws: (any Error).self) { try PluginInstaller(provider: .claude, executable: executable).plan(desired: [cache], installed: []) }
    }
    @Test
    func testExecutionRequiresApprovalAndVerifiesInventory() throws {
        let installer = PluginInstaller(provider: .claude, executable: executable)
        let plan = try installer.plan(desired: [intent], installed: [])
        #expect(throws: (any Error).self) { try installer.execute(plan, approvedPlanID: UUID(), run: { _ in Issue.record("Unapproved command executed"); return Data() }, inventory: { [] }) }
        var calls = 0
        try installer.execute(plan, approvedPlanID: plan.id, run: { command in
            calls += 1
            let arguments = command.arguments.starts(with: ["--setting-sources", "user"]) ? Array(command.arguments.dropFirst(2)) : command.arguments
            let action = arguments[1] == "marketplace" ? "marketplace-add" : arguments[1]
            return try JSONSerialization.data(withJSONObject: ["command": action, "outcome": "ok", "message": "Done"])
        }, inventory: { [PluginInstallation(intent: self.intent, scope: "user")] })
        #expect(calls == 3)
        #expect(throws: (any Error).self) { try installer.execute(plan, approvedPlanID: plan.id, run: { _ in Data(#"{"command":"install","outcome":"ok","message":"Installed"}"#.utf8) }, inventory: { [] }) }
    }
    @Test
    func testExplicitLocalMarketplaceSourceRestoresFilesAndPlansLocalRegistration() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let source = temporary.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source.appendingPathComponent(".claude-plugin"), withIntermediateDirectories: true)
        try Data(#"{"name":"local","plugins":[{"name":"tool","source":"./plugins/tool"}]}"#.utf8).write(to: source.appendingPathComponent(".claude-plugin/marketplace.json"))
        try FileManager.default.createDirectory(at: source.appendingPathComponent("plugins/tool"), withIntermediateDirectories: true)
        try Data("instructions".utf8).write(to: source.appendingPathComponent("plugins/tool/SKILL.md"))
        let selected = LocalPluginSources(provider: .claude, sources: ["chosen": source])
        let snapshot = try selected.scan().snapshot
        #expect(snapshot.entries.count == 2)
        let destination = temporary.appendingPathComponent("destination")
        let changes = try LocalPluginSources(provider: .claude, sources: ["chosen": destination]).prepare(desired: snapshot)
        #expect(changes.count == 2)
        #expect(changes.allSatisfy { $0.target.path.hasPrefix(destination.path + "/") })
        let desired = PluginIntent(id: "tool@local", marketplace: "local", source: "local:chosen", enabled: true)
        let plan = try PluginInstaller(provider: .claude, executable: executable, localSources: ["chosen": destination]).plan(desired: [desired], installed: [])
        #expect(plan.commands.first?.arguments == ["--setting-sources", "user", "plugin", "marketplace", "add", destination.path, "--scope", "user", "--json"])
    }
    @Test
    func testClaudeInventoryJoinsMarketplaceSourceWithoutExportingCachePath() throws {
        let plugins = Data(#"[{"id":"tool@market","scope":"user","enabled":false,"version":"1.2","installPath":"/secret/cache"}]"#.utf8)
        let marketplaces = Data(#"[{"name":"market","source":{"source":"github","repo":"owner/repo","ref":"v1"},"installLocation":"/secret/cache"}]"#.utf8)
        let actual = try PluginInstaller.parseClaudeInventory(plugins: plugins, marketplaces: marketplaces)
        #expect(actual.first?.intent == intent)
        let entries = try PluginInstaller.entries(provider: .claude, inventory: actual)
        #expect(!(entries.values.contains { String(decoding: $0.content, as: UTF8.self).contains("/secret/cache") }))
        #expect(throws: (any Error).self) { try PluginInstaller.parseClaudeInventory(plugins: Data("[]".utf8), marketplaces: Data("broken".utf8)) }
    }

    @Test
    func testCodexInventoryUsesMarketplaceSourceAndReportsManagedItems() throws {
        let bytes = Data(#"{"installed":[{"pluginId":"tool@market","name":"tool","marketplaceName":"market","version":"2.0","installed":true,"enabled":false,"source":{"source":"local","path":"/cache/tool"},"marketplaceSource":{"sourceType":"git","source":"https://github.com/owner/repo.git"},"installPolicy":"AVAILABLE","authPolicy":"ON_INSTALL"},{"pluginId":"managed@account","name":"managed","marketplaceName":"account","installed":true,"enabled":true,"source":{"source":"remote","id":"account-tool"},"installPolicy":"INSTALLED_BY_DEFAULT","authPolicy":"ON_INSTALL"}],"available":[]}"#.utf8)
        let report = try PluginInstaller.parseCodexInventory(bytes)
        #expect(report.installations.count == 1)
        #expect(report.installations.first?.intent.version == nil)
        #expect(report.installations.first?.intent.source == "https://github.com/owner/repo.git")
        #expect(report.unmanagedItems.contains(ItemID(provider: .codex, kind: .plugin, path: "managed@account")))
        #expect(!(String(decoding: try PortableConfiguration.encode(report.installations), as: UTF8.self).contains("/cache")))
    }

    @Test
    func testLocalSourceDeletedFilesBecomeMutationsAndEscapingCatalogIsRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude-plugin"), withIntermediateDirectories: true)
        try Data(#"{"name":"local","plugins":[]}"#.utf8).write(to: root.appendingPathComponent(".claude-plugin/marketplace.json"))
        try Data("old".utf8).write(to: root.appendingPathComponent("removed.txt"))
        let store = LocalPluginSources(provider: .claude, sources: ["chosen": root])
        var desired = try store.scan().snapshot
        desired.entries.removeValue(forKey: ItemID(provider: .claude, kind: .localPlugin, path: "chosen/removed.txt"))
        #expect(try store.prepare(desired: desired).contains { $0.target.lastPathComponent == "removed.txt" && $0.content == nil })
        let id = ItemID(provider: .claude, kind: .localPlugin, path: "chosen/.claude-plugin/marketplace.json")
        desired.entries[id] = SyncEntry(id: id, relativePath: "claude/local-plugins/" + id.path, content: Data(#"{"name":"local","plugins":[{"name":"tool","source":"./../outside"}]}"#.utf8))
        #expect(throws: (any Error).self) { try store.prepare(desired: desired) }
    }

    @Test
    func testExplicitPluginRemovalRequiresApprovalAndVerifiesAbsence() throws {
        let installer = PluginInstaller(provider: .claude, executable: executable)
        let installed = [PluginInstallation(intent: intent, scope: "user")]
        let plan = try installer.plan(desired: [PluginIntent](), installed: installed, removing: [intent.id])
        #expect(plan.removals == [intent.id])
        #expect(plan.commands.map(\.arguments) == [["--setting-sources", "user", "plugin", "uninstall", intent.id, "--scope", "user", "--json"]])
        #expect(throws: (any Error).self) { try installer.execute(plan, approvedPlanID: UUID(), run: { _ in Issue.record("Unapproved removal executed"); return Data() }, inventory: { [] }) }
        #expect(throws: (any Error).self) { try installer.execute(plan, approvedPlanID: plan.id, run: { _ in Data(#"{"command":"uninstall","outcome":"ok","message":"Removed"}"#.utf8) }, inventory: { installed }) }
        #expect(throws: Never.self) { try installer.execute(plan, approvedPlanID: plan.id, run: { _ in Data(#"{"command":"uninstall","outcome":"ok","message":"Removed"}"#.utf8) }, inventory: { [] }) }
        #expect(throws: (any Error).self) { try installer.plan(desired: [PluginIntent](), installed: [], removing: [intent.id]) }
        #expect(throws: (any Error).self) { try installer.plan(desired: [intent], installed: installed, removing: [intent.id]) }
        let codex = try PluginInstaller(provider: .codex, executable: executable).plan(desired: [PluginIntent](), installed: installed, removing: [intent.id])
        #expect(codex.commands.first?.arguments == ["plugin", "remove", intent.id, "--json"])
    }

    @Test
    func testLocalSourceAliasCannotSelectManagedCache() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cached = root.appendingPathComponent("cache/package")
        try FileManager.default.createDirectory(at: cached, withIntermediateDirectories: true)
        let alias = root.appendingPathComponent("authored")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: cached)
        #expect(throws: (any Error).self) { try LocalPluginSources.validateSelection(alias) }
    }

}

extension PluginInstallerTests {
    private func claudeReport(plugins: String, marketplaces: String) throws -> PluginInventoryReport {
        try PluginInstaller(provider: .claude, executable: executable).readInventoryReport { command in
            let arguments = command.arguments.starts(with: ["--setting-sources", "user"]) ? Array(command.arguments.dropFirst(2)) : command.arguments
            if Array(arguments.prefix(3)) == ["plugin", "marketplace", "list"] { return Data(marketplaces.utf8) }
            guard Array(arguments.prefix(2)) == ["plugin", "list"] else {
                Issue.record("Unexpected inventory command")
                throw PluginFailure.invalidInventory
            }
            return Data(plugins.utf8)
        }
    }

    @Test
    func testClaudeFlatMarketplaceInventoryKeepsGitHubAndGitRefs() throws {
        let report = try claudeReport(
            plugins: #"[{"id":"tool@market","scope":"user","enabled":false,"version":"1.2","installPath":"/private/cache/tool"},{"id":"other@git-market","scope":"user","enabled":true}]"#,
            marketplaces: #"[{"name":"market","source":"github","repo":"owner/repo","ref":"v1","installLocation":"/private/cache/market"},{"name":"git-market","source":"git","url":"https://github.com/other/plugins.git","ref":"main"}]"#)
        #expect(report.installations.sorted { $0.intent.id < $1.intent.id } == [
            PluginInstallation(intent: PluginIntent(id: "other@git-market", marketplace: "git-market", source: "https://github.com/other/plugins.git", ref: "main", enabled: true), scope: "user"),
            PluginInstallation(intent: intent, scope: "user")])
        #expect(report.unmanagedItems.isEmpty)
        let entries = try PluginInstaller.entries(provider: .claude, inventory: report.installations)
        #expect(!(entries.values.contains { String(decoding: $0.content, as: UTF8.self).contains("/private/cache") }))
    }

    @Test
    func testClaudeMixedMarketplaceInventoryPreservesHealthyUserPluginsAndReportsUnmanaged() throws {
        let plugins = #"[{"id":"tool@market","scope":"user","enabled":false},{"id":"remote@web","scope":"user","enabled":true},{"id":"authored@local","scope":"user","enabled":true}]"#
        let marketplaces = #"[{"name":"market","source":"github","repo":"owner/repo","ref":"v1"},{"name":"web","source":"url","url":"https://example.com/catalog.json"},{"name":"local","source":"directory","path":"/fixture/unselected-source"}]"#
        let report = try claudeReport(plugins: plugins, marketplaces: marketplaces)
        #expect(report.installations == [PluginInstallation(intent: intent, scope: "user")])
        #expect(report.unmanagedItems == [ItemID(provider: .claude, kind: .plugin, path: "remote@web"), ItemID(provider: .claude, kind: .plugin, path: "authored@local")])
        #expect(report.diagnostics.count == 2)
        #expect(throws: (any Error).self, "The legacy strict wrapper must reject a partial report") { try PluginInstaller.parseClaudeInventory(plugins: Data(plugins.utf8), marketplaces: Data(marketplaces.utf8)) }
    }

    @Test
    func testClaudeUnusedUnsupportedMarketplacesDoNotPoisonUserInventory() throws {
        let report = try claudeReport(
            plugins: #"[{"id":"tool@market","scope":"user","enabled":false}]"#,
            marketplaces: #"[{"name":"market","source":"github","repo":"owner/repo","ref":"v1"},{"name":"unused-web","source":"url","url":"https://example.com/catalog.json"},{"name":"unused-local","source":"directory","path":"/fixture/unselected-source"}]"#)
        #expect(report.installations == [PluginInstallation(intent: intent, scope: "user")])
        #expect(report.unmanagedItems.isEmpty)
        #expect(report.diagnostics.isEmpty)
    }

    @Test
    func testClaudeReservedPseudoMarketplacesStayUnmanagedEvenWithMatchingGitSources() throws {
        let plugins = #"[{"id":"tool@market","scope":"user","enabled":false},{"id":"fixture@skills-dir","scope":"user","enabled":true},{"id":"fixture@inline","scope":"user","enabled":true},{"id":"fixture@synced","scope":"user","enabled":true}]"#
        let marketplaces = #"[{"name":"market","source":"github","repo":"owner/repo","ref":"v1"},{"name":"skills-dir","source":"github","repo":"owner/skills"},{"name":"inline","source":"git","url":"https://github.com/owner/inline.git"},{"name":"synced","source":"github","repo":"owner/synced"}]"#
        let report = try claudeReport(plugins: plugins, marketplaces: marketplaces)
        #expect(report.installations == [PluginInstallation(intent: intent, scope: "user")])
        #expect(report.unmanagedItems == ["fixture@skills-dir", "fixture@inline", "fixture@synced"].reduce(into: Set<ItemID>()) {
            $0.insert(ItemID(provider: .claude, kind: .plugin, path: $1))
        })
    }

    @Test
    func testClaudeMarketplacePathAndSparseSelectionCannotBeSilentlyDiscarded() throws {
        let plugins = #"[{"id":"tool@market","scope":"user","enabled":false},{"id":"other@custom","scope":"user","enabled":true}]"#
        let healthy: [String: Any] = ["name": "market", "source": "github", "repo": "owner/repo", "ref": "v1"]
        let unsupportedMetadata: [[String: Any]] = [
            ["path": "catalog/marketplace.json", "sparsePaths": [String]()],
            ["path": ".claude-plugin/marketplace.json", "sparsePaths": ["plugins/tool"]]]
        for (kind, sourceKey, source) in [("github", "repo", "owner/other"), ("git", "url", "https://github.com/owner/other.git")] {
            let custom: [String: Any] = ["name": "custom", "source": kind, sourceKey: source]
            for metadata in unsupportedMetadata {
                let unsupported = custom.merging(metadata) { _, new in new }
                let marketplaces = try JSONSerialization.data(withJSONObject: [healthy, unsupported])
                let report = try claudeReport(plugins: plugins, marketplaces: String(decoding: marketplaces, as: UTF8.self))
                #expect(report.installations == [PluginInstallation(intent: intent, scope: "user")])
                #expect(report.unmanagedItems == [ItemID(provider: .claude, kind: .plugin, path: "other@custom")])
            }
            let ordinary = custom.merging(["path": ".claude-plugin/marketplace.json", "sparsePaths": [String]()] as [String: Any]) { _, new in new }
            let marketplaces = try JSONSerialization.data(withJSONObject: [healthy, ordinary])
            let report = try claudeReport(plugins: plugins, marketplaces: String(decoding: marketplaces, as: UTF8.self))
            #expect(report.installations.count == 2)
            #expect(report.installations.first { $0.intent.id == "other@custom" }?.intent == PluginIntent(id: "other@custom", marketplace: "custom", source: source, enabled: true))
            #expect(report.unmanagedItems.isEmpty)
        }
    }

    @Test
    func testClaudeNonUserScopesCannotOverrideOrPoisonSameUserID() throws {
        let otherScopes = ["project", "local", "managed", "session", "synced"].map { scope in
            #"{"id":"tool@market","scope":"\#(scope)","enabled":"merged-state","projectEnabled":true}"#
        }
        let user = #"{"id":"tool@market","scope":"user","enabled":false,"projectEnabled":true}"#
        let report = try claudeReport(plugins: "[" + (otherScopes + [user]).joined(separator: ",") + "]", marketplaces: #"[{"name":"market","source":{"source":"github","repo":"owner/repo","ref":"v1"}}]"#)
        #expect(report.installations == [PluginInstallation(intent: intent, scope: "user")])
        #expect(report.unmanagedItems.isEmpty, "Other scopes must not hide the healthy user ID")
    }

    @Test
    func testClaudeDuplicateUserIDsDuplicateMarketplacesAndMissingIDsFailClosed() throws {
        let marketplaces = #"[{"name":"market","source":{"source":"github","repo":"owner/repo","ref":"v1"}}]"#
        for plugins in [
            #"[{"id":"tool@market","scope":"user","enabled":false},{"id":"tool@market","scope":"user","enabled":true}]"#,
            #"[{"scope":"user","enabled":true}]"#,
            #"[{"id":null,"scope":"user","enabled":true}]"#] {
            #expect(throws: (any Error).self) { try claudeReport(plugins: plugins, marketplaces: marketplaces) }
        }
        let duplicateMarketplaces = #"[{"name":"market","source":{"source":"github","repo":"owner/repo"}},{"name":"market","source":{"source":"github","repo":"different/repo"}}]"#
        #expect(throws: (any Error).self, "Ambiguous marketplace identities must fail even when unused") { try claudeReport(plugins: "[]", marketplaces: duplicateMarketplaces) }
    }

    @Test
    func testClaudeInvalidEnabledAndRefRemainUnmanagedAlongsideHealthyPlugins() throws {
        let healthy = #"{"id":"tool@market","scope":"user","enabled":false}"#
        let market = #"{"name":"market","source":"github","repo":"owner/repo","ref":"v1"}"#
        for enabled in [#""true""#, "1", "null"] {
            let broken = #"{"id":"broken@market","scope":"user","enabled":\#(enabled)}"#
            let report = try claudeReport(plugins: "[" + healthy + "," + broken + "]", marketplaces: "[" + market + "]")
            #expect(report.installations == [PluginInstallation(intent: intent, scope: "user")])
            #expect(report.unmanagedItems == [ItemID(provider: .claude, kind: .plugin, path: "broken@market")])
        }
        for ref in ["7", "false", #""""#, #""bad ref""#] {
            let brokenMarket = #"{"name":"broken","source":"github","repo":"owner/other","ref":\#(ref)}"#
            let plugins = "[" + healthy + #",{"id":"tool@broken","scope":"user","enabled":true}]"#
            let report = try claudeReport(plugins: plugins, marketplaces: "[" + market + "," + brokenMarket + "]")
            #expect(report.installations == [PluginInstallation(intent: intent, scope: "user")])
            #expect(report.unmanagedItems == [ItemID(provider: .claude, kind: .plugin, path: "tool@broken")])
        }
    }

    @Test
    func testClaudeInventoryCommandsReadUserSettingsOnly() {
        let installer = PluginInstaller(provider: .claude, executable: executable)
        #expect(installer.inventoryCommands.map(\.arguments) == [
            ["--setting-sources", "user", "plugin", "list", "--json"],
            ["--setting-sources", "user", "plugin", "marketplace", "list", "--json"]])
    }

    @Test
    func testClaudeActionContractRequiresSuccessfulOutcomeAndCompleteFields() throws {
        for command in ["install", "uninstall", "enable", "disable", "marketplace-add"] {
            let output = try JSONSerialization.data(withJSONObject: ["command": command, "outcome": "ok", "message": "Done"])
            #expect(throws: Never.self) { try PluginInstaller.validateActionOutput(output, provider: .claude) }
        }
        for outcome in ["unknown", "error", "blocked", "failed"] {
            let output = try JSONSerialization.data(withJSONObject: ["command": "install", "outcome": outcome, "message": "credential-secret"])
            do { _ = try PluginInstaller.validateActionOutput(output, provider: .claude); Issue.record("Expected an error") } catch {
                #expect(!(error.localizedDescription.contains("credential-secret")))
            }
        }
        for invalid in [
            #"{"success":true}"#,
            #"{"command":"install","message":"Done"}"#,
            #"{"command":"install","outcome":true,"message":"Done"}"#,
            #"{"outcome":"ok","message":"Done"}"#,
            #"{"command":"install","outcome":"ok"}"#,
            #"{"command":"install","outcome":"ok","message":1}"#,
            #"{"command":"install","outcome":"ok","message":"Done","error":"credential-secret"}"#] {
            #expect(throws: (any Error).self) { try PluginInstaller.validateActionOutput(Data(invalid.utf8), provider: .claude) }
        }
    }

    @Test
    func testClaudeExecuteRejectsWrongSuccessfulCommandBeforeContinuing() throws {
        let installer = PluginInstaller(provider: .claude, executable: executable)
        let plan = try installer.plan(desired: [intent], installed: [])
        var executed: [String] = []
        var verifiedInventory = false
        #expect(throws: (any Error).self) { try installer.execute(plan, approvedPlanID: plan.id, run: { command in
            let arguments = command.arguments.starts(with: ["--setting-sources", "user"]) ? Array(command.arguments.dropFirst(2)) : command.arguments
            let action = arguments[1] == "marketplace" ? "marketplace-add" : arguments[1]
            executed.append(action)
            return try JSONSerialization.data(withJSONObject: ["command": action == "install" ? "disable" : action, "outcome": "ok", "message": "Done"])
        }, inventory: {
            verifiedInventory = true
            return [PluginInstallation(intent: self.intent, scope: "user")]
        }) }
        #expect(executed == ["marketplace-add", "install"], "A mismatched install response must prevent the following disable action")
        #expect(!(verifiedInventory), "Even a matching final inventory cannot substitute for the requested action response")
    }

    @Test
    func testIncomingLocalSourcesRejectCredentialsCachesGitAndAliases() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude-plugin"), withIntermediateDirectories: true)
        let manifest = Data(#"{"name":"local","plugins":[]}"#.utf8)
        try manifest.write(to: root.appendingPathComponent(".claude-plugin/marketplace.json"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested/.git"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("nested/alias"), withDestinationURL: root.appendingPathComponent("nested/.git"))
        let store = LocalPluginSources(provider: .claude, sources: ["chosen": root])
        for path in ["nested/.env", "nested/.ENV.local", "nested/auth.json", "nested/.credentials.json", "nested/.git/config", "nested/cache/file", "nested/node_modules/file", "nested/.system/file", "nested/.trash/file", "nested/synced/file", "nested/alias/config"] {
            var snapshot = try store.scan().snapshot
            let id = ItemID(provider: .claude, kind: .localPlugin, path: "chosen/" + path)
            snapshot.entries[id] = SyncEntry(id: id, relativePath: "claude/local-plugins/" + id.path, content: Data("remote".utf8))
            #expect(throws: (any Error).self, "\(path)") { try store.prepare(desired: snapshot) }
        }
    }
}
