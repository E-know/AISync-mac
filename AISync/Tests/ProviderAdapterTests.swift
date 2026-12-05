import Darwin
import Foundation
import Testing
@testable import AISync

final class ProviderAdapterTests {
    @Test
    func testRuntimeScanReportsProviderStagesBeforeReadingSettings() async throws {
        try write(".codex/AGENTS.md", "old Codex rules")
        try write(".claude/CLAUDE.md", "Claude rules")
        try write(".agents/skills/example/SKILL.md", "Codex skill")
        try write(".claude/skills/example/SKILL.md", "Claude skill")
        var preferences = AppPreferences()
        preferences.codexRoot = home.appendingPathComponent(".codex").path
        preferences.codexSkillsRoot = home.appendingPathComponent(".agents/skills").path
        preferences.claudeRoot = home.appendingPathComponent(".claude").path
        preferences.claudeConfiguration = home.appendingPathComponent(".claude.json").path
        let progress = ProviderProgressRecorder()
        let instructionFile = home.appendingPathComponent(".codex/AGENTS.md")
        let runtime = ProviderRuntime(preferences: preferences, bindings: LocalBindings(), progress: { step in
            await progress.record(step)
            if step == .readingSettings(.codex) {
                do { try Data("updated Codex rules".utf8).write(to: instructionFile) }
                catch { Issue.record("Failed to update the test instruction file: \(error)") }
            }
        })

        let scan = try await runtime.scan()

        #expect(await progress.values == [.readingPlugins(.codex), .readingPlugins(.claude), .readingSettings(.codex), .readingSettings(.claude)])
        #expect(scan.snapshot.entries.count == 4)
        for (provider, kind, path, content) in [
            (ProviderID.codex, ItemKind.instructions, "AGENTS.md", "updated Codex rules"),
            (.claude, .instructions, "CLAUDE.md", "Claude rules"),
            (.codex, .skill, "example/SKILL.md", "Codex skill"),
            (.claude, .skill, "example/SKILL.md", "Claude skill")
        ] {
            #expect(scan.snapshot.entries[ItemID(provider: provider, kind: kind, path: path)]?.content == Data(content.utf8))
        }
    }

    private var claudeCodeExamples: [String] {
        [
            "Use ` @example.md` as an example.",
            "Use `` ` @example.md ` `` as an example.",
            "한글 😀 `` @example.md ``",
            "```markdown\n@example.md\n```",
            "  ```markdown\n@example.md\n  ```",
            "~~~\r\n@example.md\r\n~~~\r\n",
            "````\n```\n@example.md\n````",
            "```\n@example.md",
            "Use \\@example.md literally, or ` @example.md`.",
        ]
    }

    @Test
    func testClaudeInstructionScanPreservesCodeExamples() throws {
        let adapter = ClaudeAdapter(paths: ProviderPaths(home: home))
        let id = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        for source in claudeCodeExamples {
            try write(".claude/CLAUDE.md", source)
            let scan = try adapter.scan()
            #expect(!(scan.unavailableScopes.contains(ItemScope(provider: .claude, kind: .instructions))), "\(source)")
            #expect(scan.snapshot.entries[id]?.content == Data(source.utf8), "\(source)")
        }
    }

    @Test
    func testIncomingClaudeCodeExamplesCanBePreparedWithoutChangingTheirBytes() throws {
        let adapter = ClaudeAdapter(paths: ProviderPaths(home: home))
        let id = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        for source in claudeCodeExamples {
            let incoming = SyncEntry(id: id, relativePath: "claude/instructions/CLAUDE.md", content: Data(source.utf8))
            let mutations = try adapter.prepare(desired: Snapshot(entries: [id: incoming]), bindings: LocalBindings(), scopes: [ItemScope(provider: .claude, kind: .instructions)])
            #expect(mutations.count == 1, "\(source)")
            #expect(mutations.first?.content == incoming.content, "\(source)")
            #expect(!(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/CLAUDE.md").path)))
        }
    }

    @Test
    func testRealClaudeImportsRemainBlockedBesideCodeExamples() throws {
        let adapter = ClaudeAdapter(paths: ProviderPaths(home: home))
        let id = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        let sources = claudeCodeExamples.dropLast(2).map { $0 + "\n@./real.md" } + [
            "@./real.md\n```\n@example.md\n```",
            "` @example.md` @./real.md ` @other.md`",
            "\\` @./real.md \\`",
            "~~~\r\n@example.md\r\n~~~\r\n@./real.md",
            "    ```\n    @./real.md\n    ```",
            "> ```\n> @./real.md\n> ```",
            "- example\n\n  ```\n  @./real.md\n  ```",
            "한글 😀 ``first\n@example.md``",
            "``a\n       b`` @real `abcdef`",
            "``a\n       b`` @real `@real `",
        ]
        for source in sources {
            try write(".claude/CLAUDE.md", "clean local instructions")
            let incoming = SyncEntry(id: id, relativePath: "claude/instructions/CLAUDE.md", content: Data(source.utf8))
            #expect(throws: (any Error).self, "\(source)") { try adapter.prepare(desired: Snapshot(entries: [id: incoming]), bindings: LocalBindings(), scopes: [ItemScope(provider: .claude, kind: .instructions)]) }
            try write(".claude/CLAUDE.md", source)
            let scan = try adapter.scan()
            #expect(scan.unavailableScopes.contains(ItemScope(provider: .claude, kind: .instructions)), "\(source)")
            #expect(scan.snapshot.entries[id] == nil, "\(source)")
        }
    }

    @Test
    func testIncomingClaudeImportsAreRejectedWithAbsentOrCleanLocalInstructions() throws {
        let paths = ProviderPaths(home: home)
        let adapter = ClaudeAdapter(paths: paths)
        let id = ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")
        let incoming = SyncEntry(id: id, relativePath: "claude/instructions/CLAUDE.md", content: Data("@./rules.md\n".utf8))
        for existing in [false, true] {
            if existing { try write(".claude/CLAUDE.md", "existing instructions") }
            do { _ = try adapter.prepare(desired: Snapshot(entries: [id: incoming]), bindings: LocalBindings(), scopes: [ItemScope(provider: .claude, kind: .instructions)]); Issue.record("Expected an error") } catch {
                if case ProviderFailure.unavailableScope = error {} else { Issue.record("unexpected preflight error: \(error)") }
            }
            if existing { #expect(try String(contentsOf: paths.instructionFile(for: .claude), encoding: .utf8) == "existing instructions") }
            else { #expect(!(FileManager.default.fileExists(atPath: paths.instructionFile(for: .claude).path))) }
        }
    }

    private let home: URL
    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    deinit {
        do { try FileManager.default.removeItem(at: home) }
        catch { Issue.record("Failed to remove test directory: \(error)") }
    }
    private func write(_ path: String, _ text: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func physicalHome() throws -> URL {
        let path = try #require(realpath(home.path, nil))
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }
    @Test
    func testClaudeExportBindsEveryArgumentAndCredential() throws {
        try write(".claude.json", #"{"mcpServers":{"tool":{"command":"npx","args":["--token","argument-secret"],"env":{"TOKEN":"env-secret"},"headers":{"Authorization":"header-secret"},"url":"https://user:pass@host.test/mcp?token=url-secret"}},"account":"private"}"#)
        let scan = try ClaudeAdapter(paths: ProviderPaths(home: home)).scan()
        let bytes = try #require(scan.snapshot.entries.values.first { $0.id.kind == .mcp }?.content)
        let text = String(decoding: bytes, as: UTF8.self)
        for secret in ["argument-secret", "env-secret", "header-secret", "url-secret", "private"] { #expect(!(text.contains(secret))) }
        #expect(text.contains("$binding"))
    }
    @Test
    func testClaudeRestorePreservesDestinationSecretsAccountTrustAndUnknown() throws {
        let adapter = ClaudeAdapter(paths: ProviderPaths(home: home))
        try write(".claude.json", #"{"mcpServers":{"tool":{"command":"old","env":{"TOKEN":"destination-secret"}}},"account":"destination","projects":{"/p":{"trust":true}},"unknown":{"keep":1}}"#)
        let definition = PortableMCP(fields: ["command": .string("new"), "env": .object(["TOKEN": .binding("token")])])
        let id = ItemID(provider: .claude, kind: .mcp, path: "tool")
        let snapshot = Snapshot(entries: [id: SyncEntry(id: id, relativePath: "claude/mcp/tool.json", content: try PortableConfiguration.encode(definition))])
        let mutations = try adapter.prepare(desired: snapshot, bindings: LocalBindings(values: ["token": .string("should-not-overwrite")]))
        let mutation = try #require(mutations.first)
        #expect(try mutation.expectedFingerprint == SafeFileStore.fingerprint(of: home.appendingPathComponent(".claude.json")))
        let text = String(decoding: try #require(mutation.content), as: UTF8.self)
        #expect(text.contains("destination-secret")); #expect(!(text.contains("should-not-overwrite")))
        #expect(text.contains("destination")); #expect(text.contains("trust")); #expect(text.contains("unknown"))
    }
    @Test
    func testUnknownMCPFieldBlocksIncompleteRestore() throws {
        try write(".claude.json", #"{"mcpServers":{"tool":{"command":"tool","unrecognized":"sensitive"}}}"#)
        let scan = try ClaudeAdapter(paths: ProviderPaths(home: home)).scan()
        #expect(scan.snapshot.entries.isEmpty)
        #expect(scan.unmanagedItems.contains(ItemID(provider: .claude, kind: .mcp, path: "tool")))
        #expect(!(scan.diagnostics.map(\.message).joined().contains("sensitive")))
    }
    @Test
    func testMissingBindingBlocksNewMachineRestore() throws {
        let id = ItemID(provider: .claude, kind: .mcp, path: "tool")
        let entry = SyncEntry(id: id, relativePath: "claude/mcp/tool.json", content: try PortableConfiguration.encode(PortableMCP(fields: ["command": .string("tool"), "args": .array([.binding("token")])])))
        #expect(throws: (any Error).self) { try ClaudeAdapter(paths: ProviderPaths(home: home)).prepare(desired: Snapshot(entries: [id: entry]), bindings: LocalBindings()) }
    }
    @Test
    func testAbsentConfigObservationAndSkillRestoreStayUnderSelectedRoot() throws {
        let adapter = ClaudeAdapter(paths: ProviderPaths(home: home))
        #expect(try adapter.observations().contains { $0.url == home.appendingPathComponent(".claude.json") && $0.fingerprint == nil })
        let id = ItemID(provider: .claude, kind: .skill, path: "example/run.sh")
        let mutation = try #require(adapter.prepare(desired: Snapshot(entries: [id: SyncEntry(id: id, relativePath: "claude/skills/example/run.sh", content: Data("script".utf8), isExecutable: true)]), bindings: LocalBindings()).first)
        #expect(try mutation.target == physicalHome().appendingPathComponent(".claude/skills/example/run.sh")); #expect(mutation.isExecutable)
        let unsafe = ItemID(provider: .claude, kind: .skill, path: "../escape")
        #expect(throws: (any Error).self) { try adapter.prepare(desired: Snapshot(entries: [unsafe: SyncEntry(id: unsafe, relativePath: "claude/skills/../escape", content: Data())]), bindings: LocalBindings()) }
    }
    @Test
    func testSharedSkillDownloadWritesApprovedOriginalAndKeepsAlias() throws {
        try write("shared/design/SKILL.md", "old")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/skills"), withIntermediateDirectories: true)
        let alias = home.appendingPathComponent(".claude/skills/review")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent("shared/design"))
        let files = ProviderFiles(provider: .claude, paths: ProviderPaths(home: home, claudeSharedSkillRoots: [home.appendingPathComponent("shared")]))
        let rule = ItemID(provider: .claude, kind: .skill, path: "review/SKILL.md")
        let asset = ItemID(provider: .claude, kind: .skill, path: "review/assets/new.txt")
        let desired = Snapshot(entries: [rule: SyncEntry(id: rule, relativePath: "claude/skills/review/SKILL.md", content: Data("new".utf8)), asset: SyncEntry(id: asset, relativePath: "claude/skills/review/assets/new.txt", content: Data("asset".utf8))])
        let mutations = try files.prepare(desired: desired, scopes: [ItemScope(provider: .claude, kind: .skill)])
        let expectedHome = try physicalHome()
        #expect(Set(mutations.map(\.target)) == Set([expectedHome.appendingPathComponent("shared/design/SKILL.md"), expectedHome.appendingPathComponent("shared/design/assets/new.txt")]))
        for mutation in mutations { try BackupStore.applyMutation(mutation) }
        #expect(try String(contentsOf: home.appendingPathComponent("shared/design/SKILL.md"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: home.appendingPathComponent("shared/design/assets/new.txt"), encoding: .utf8) == "asset")
        #expect(try FileManager.default.attributesOfItem(atPath: alias.path)[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try files.scan().snapshot.entries == desired.entries)
    }
    @Test
    func testCodexSkillAliasDownloadUpdatesOriginalAndKeepsRelativeLink() throws {
        try write(".agents/skills/example/SKILL.md", "old")
        let alias = home.appendingPathComponent(".codex/skills/example")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: "../../.agents/skills/example")
        let files = ProviderFiles(provider: .codex, paths: ProviderPaths(home: home))
        let rule = ItemID(provider: .codex, kind: .skill, path: "example/SKILL.md")
        let asset = ItemID(provider: .codex, kind: .skill, path: "example/assets/new.txt")
        let desired = Snapshot(entries: [rule: SyncEntry(id: rule, relativePath: "codex/skills/" + rule.path, content: Data("new".utf8)), asset: SyncEntry(id: asset, relativePath: "codex/skills/" + asset.path, content: Data("asset".utf8))])

        let mutations = try files.prepare(desired: desired, scopes: [ItemScope(provider: .codex, kind: .skill)])

        #expect(mutations.count == 2)
        #expect(Set(mutations.map(\.target)) == Set([try physicalHome().appendingPathComponent(".agents/skills/example/SKILL.md"), try physicalHome().appendingPathComponent(".agents/skills/example/assets/new.txt")]))
        for mutation in mutations { try BackupStore.applyMutation(mutation) }
        #expect(try String(contentsOf: home.appendingPathComponent(".agents/skills/example/SKILL.md"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: home.appendingPathComponent(".agents/skills/example/assets/new.txt"), encoding: .utf8) == "asset")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == "../../.agents/skills/example")
        #expect(try files.scan().snapshot.entries == desired.entries)
    }
    @Test
    func testUnapprovedSkillAliasStillBlocksWritesToSharedOriginal() throws {
        try write(".agents/skills/example/SKILL.md", "old")
        let alias = home.appendingPathComponent(".claude/skills/review")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent(".agents/skills/example"))
        let files = ProviderFiles(provider: .codex, paths: ProviderPaths(home: home))
        var desired = try files.scan().snapshot
        let id = ItemID(provider: .codex, kind: .skill, path: "example/SKILL.md")
        desired.entries[id] = SyncEntry(id: id, relativePath: "codex/skills/" + id.path, content: Data("new".utf8))

        do { _ = try files.prepare(desired: desired); Issue.record("An unreadable alias must block writes to its original") }
        catch ProviderFailure.unavailableScope { }
        #expect(try String(contentsOf: home.appendingPathComponent(".agents/skills/example/SKILL.md"), encoding: .utf8) == "old")
    }
    @Test
    func testMultiplyAliasedSkillWritesAndNewAssetsAreBlocked() throws {
        try write("shared/design/SKILL.md", "old")
        for path in [".claude/skills/review", ".agents/skills/design"] {
            let alias = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent("shared/design"))
        }
        let shared = [home.appendingPathComponent("shared")]
        let files = ProviderFiles(provider: .claude, paths: ProviderPaths(home: home, codexSharedSkillRoots: shared, claudeSharedSkillRoots: shared))
        let current = try files.scan().snapshot
        for path in ["review/SKILL.md", "review/assets/new.txt"] {
            var desired = current
            let id = ItemID(provider: .claude, kind: .skill, path: path)
            desired.entries[id] = SyncEntry(id: id, relativePath: "claude/skills/" + path, content: Data("new".utf8))
            do { _ = try files.prepare(desired: desired); Issue.record("Expected an error") } catch {
                #expect(error.localizedDescription.contains("multiple skill aliases"))
            }
        }
        let otherID = ItemID(provider: .codex, kind: .skill, path: "design/SKILL.md")
        #expect(throws: (any Error).self) { try files.prepare(desired: Snapshot(entries: [otherID: SyncEntry(id: otherID, relativePath: "codex/skills/design/SKILL.md", content: Data("old".utf8))])) }
        #expect(try String(contentsOf: home.appendingPathComponent("shared/design/SKILL.md"), encoding: .utf8) == "old")
    }
    private func sharedSkillRuntime() throws -> ProviderRuntime {
        try write("shared/design/SKILL.md", "old")
        for path in [".agents/skills/design", ".claude/skills/review"] {
            let alias = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent("shared/design"))
        }
        var preferences = AppPreferences()
        preferences.codexRoot = home.appendingPathComponent(".codex").path
        preferences.codexSkillsRoot = home.appendingPathComponent(".agents/skills").path
        preferences.claudeRoot = home.appendingPathComponent(".claude").path
        preferences.claudeConfiguration = home.appendingPathComponent(".claude.json").path
        preferences.codexSharedSkillRoots = [home.appendingPathComponent("shared").path]
        preferences.claudeSharedSkillRoots = preferences.codexSharedSkillRoots
        return ProviderRuntime(preferences: preferences, bindings: LocalBindings())
    }
    @Test
    func testMatchingSharedSkillChangesWriteOnceAndPreserveBothAliases() async throws {
        let runtime = try sharedSkillRuntime()
        var desired = try await runtime.scan().snapshot
        for (id, entry) in desired.entries {
            desired.entries[id] = SyncEntry(id: id, relativePath: entry.relativePath, content: Data("new".utf8), isExecutable: true)
        }
        let mutations = try await runtime.prepare(desired)
        let mutation = try #require(mutations.first)
        #expect(mutations.count == 1)
        #expect(Set(mutation.relatedItems ?? []) == Set(desired.entries.keys))
        #expect(try mutation.target == physicalHome().appendingPathComponent("shared/design/SKILL.md"))
        try BackupStore.applyMutation(mutation)
        let restored = try await runtime.scan()
        #expect(restored.snapshot.entries == desired.entries)
        for alias in [".agents/skills/design", ".claude/skills/review"] {
            #expect(try FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(alias).path)[.type] as? FileAttributeType == .typeSymbolicLink)
        }
    }
    @Test
    func testSharedSkillPayloadModeAndDeletionConflictsAreRejected() async throws {
        let runtime = try sharedSkillRuntime()
        let current = try await runtime.scan().snapshot
        let id = ItemID(provider: .claude, kind: .skill, path: "review/SKILL.md")
        let old = try #require(current.entries[id])
        let replacements: [SyncEntry?] = [SyncEntry(id: id, relativePath: old.relativePath, content: Data("different".utf8)), SyncEntry(id: id, relativePath: old.relativePath, content: old.content, isExecutable: true), nil]
        for replacement in replacements {
            var desired = current; desired.entries[id] = replacement
            do { _ = try await runtime.prepare(desired); Issue.record("Disagreeing aliases cannot change their shared file") }
            catch ProviderFailure.sharedSkillWrite { }
        }
        #expect(try String(contentsOf: home.appendingPathComponent("shared/design/SKILL.md"), encoding: .utf8) == "old")
        let deletions = try await runtime.prepare(Snapshot())
        #expect(deletions.count == 1)
        #expect(deletions.first?.relatedItems?.count == 2)
        try BackupStore.applyMutation(try #require(deletions.first))
        let deleted = try await runtime.scan()
        #expect(deleted.snapshot.entries.isEmpty)
    }
    @Test
    func testNewSharedAssetRequiresBothLogicalOutcomesAndCoalesces() async throws {
        let runtime = try sharedSkillRuntime()
        var desired = try await runtime.scan().snapshot
        let codex = ItemID(provider: .codex, kind: .skill, path: "design/assets/new.txt")
        let claude = ItemID(provider: .claude, kind: .skill, path: "review/assets/new.txt")
        desired.entries[codex] = SyncEntry(id: codex, relativePath: "codex/skills/" + codex.path, content: Data("new asset".utf8))
        do { _ = try await runtime.prepare(desired); Issue.record("Absent aliases must also agree") }
        catch ProviderFailure.sharedSkillWrite { }
        desired.entries[claude] = SyncEntry(id: claude, relativePath: "claude/skills/" + claude.path, content: Data("new asset".utf8))
        let mutations = try await runtime.prepare(desired)
        #expect(mutations.count == 1)
        #expect(Set(mutations.first?.relatedItems ?? []) == [codex, claude])
        try BackupStore.applyMutation(try #require(mutations.first))
        let restored = try await runtime.scan()
        #expect(restored.snapshot.entries == desired.entries)
    }
    @Test
    func testDisjointLegacySkillFilesKeepTheirActualDestination() throws {
        try write(".agents/skills/design/SKILL.md", "rules")
        try write(".codex/skills/design/asset.txt", "old")
        let files = ProviderFiles(provider: .codex, paths: ProviderPaths(home: home))
        var desired = try files.scan().snapshot
        let id = ItemID(provider: .codex, kind: .skill, path: "design/asset.txt")
        desired.entries[id] = SyncEntry(id: id, relativePath: "codex/skills/" + id.path, content: Data("new".utf8))
        let mutation = try #require(files.prepare(desired: desired).first)
        #expect(try mutation.target == physicalHome().appendingPathComponent(".codex/skills/design/asset.txt"))
        try BackupStore.applyMutation(mutation)
        #expect(try files.scan().snapshot.entries == desired.entries)
        let newID = ItemID(provider: .codex, kind: .skill, path: "design/new.txt")
        desired.entries[newID] = SyncEntry(id: newID, relativePath: "codex/skills/" + newID.path, content: Data("new".utf8))
        #expect(throws: (any Error).self, "A new file cannot silently choose between distinct skill directories") { try files.prepare(desired: desired) }
    }
    @Test
    func testFinalFileSkillAliasDeletionIsBlockedBeforeMutation() throws {
        try write("shared/SKILL.md", "old")
        let alias = home.appendingPathComponent(".claude/skills/review/SKILL.md")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent("shared/SKILL.md"))
        let files = ProviderFiles(provider: .claude, paths: ProviderPaths(home: home, claudeSharedSkillRoots: [home.appendingPathComponent("shared")]))
        do { _ = try files.prepare(desired: Snapshot()); Issue.record("Expected an error") } catch {
            #expect(error.localizedDescription.contains("file alias"))
        }
        #expect(FileManager.default.fileExists(atPath: alias.path))
    }
    @Test
    func testNewSkillAssetCannotCreateProviderConfigurationThroughDirectoryAlias() throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let alias = home.appendingPathComponent(".claude/skills/review")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent(".codex"))
        let files = ProviderFiles(provider: .claude, paths: ProviderPaths(home: home, claudeSharedSkillRoots: [home.appendingPathComponent(".codex")]))
        let id = ItemID(provider: .claude, kind: .skill, path: "review/config.toml")
        let desired = Snapshot(entries: [id: SyncEntry(id: id, relativePath: "claude/skills/" + id.path, content: Data("config".utf8))])
        do { _ = try files.prepare(desired: desired); Issue.record("Expected an error") } catch {
            if case SafeFileStore.Failure.reservedSkillTarget = error {} else { Issue.record("Unexpected error: \(error)") }
        }
        #expect(!(FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path)))
    }
    @Test
    func testExcludedClaudeAliasDoesNotBecomeAnAffectedSkill() throws {
        try write(".agents/skills/synced/design/SKILL.md", "old")
        let alias = home.appendingPathComponent(".claude/skills/review")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent(".agents/skills/synced/design"))
        let paths = ProviderPaths(home: home, claudeSharedSkillRoots: [home.appendingPathComponent(".agents/skills")])
        let files = ProviderFiles(provider: .codex, paths: paths)
        var desired = try files.scan().snapshot
        let id = ItemID(provider: .codex, kind: .skill, path: "synced/design/SKILL.md")
        desired.entries[id] = SyncEntry(id: id, relativePath: "codex/skills/" + id.path, content: Data("new".utf8))
        let mutations = try files.prepare(desired: desired)
        #expect(mutations.count == 1)
        #expect(mutations.first?.relatedItems == [id])
    }
    @Test
    func testHardLinkedSkillCannotSilentlySplitItsOriginal() throws {
        try write(".agents/skills/design/SKILL.md", "old")
        try FileManager.default.linkItem(at: home.appendingPathComponent(".agents/skills/design/SKILL.md"), to: home.appendingPathComponent("other-name.md"))
        let files = ProviderFiles(provider: .codex, paths: ProviderPaths(home: home))
        var desired = try files.scan().snapshot
        let id = ItemID(provider: .codex, kind: .skill, path: "design/SKILL.md")
        desired.entries[id] = SyncEntry(id: id, relativePath: "codex/skills/" + id.path, content: Data("new".utf8))
        do { _ = try files.prepare(desired: desired); Issue.record("Expected an error") } catch {
            if case ProviderFailure.hardLinkedSkill = error {} else { Issue.record("Unexpected error: \(error)") }
        }
        #expect(try String(contentsOf: home.appendingPathComponent("other-name.md"), encoding: .utf8) == "old")
    }
    @Test
    func testCaseVariantSharedDestinationCannotBypassCoalescing() async throws {
        let runtime = try sharedSkillRuntime()
        let differentCase = home.appendingPathComponent("shared/DESIGN")
        guard FileManager.default.fileExists(atPath: differentCase.path) else { try Test.cancel("Requires a case-insensitive filesystem") }
        let alias = home.appendingPathComponent(".claude/skills/review")
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: differentCase)
        var desired = try await runtime.scan().snapshot
        for (id, entry) in desired.entries { desired.entries[id] = SyncEntry(id: id, relativePath: entry.relativePath, content: Data("new".utf8)) }
        do { _ = try await runtime.prepare(desired); Issue.record("Different canonical spellings must not produce duplicate physical writes") }
        catch ProviderFailure.unsafeDestination { }
        #expect(try String(contentsOf: home.appendingPathComponent("shared/design/SKILL.md"), encoding: .utf8) == "old")
    }
    @Test
    func testMalformedJSONNeverBecomesEmptyConfiguration() throws {
        try write(".claude.json", "{broken")
        let adapter = ClaudeAdapter(paths: ProviderPaths(home: home))
        #expect(try adapter.scan().unavailableScopes.contains(ItemScope(provider: .claude, kind: .mcp)))
        #expect(throws: (any Error).self) { try adapter.prepare(desired: Snapshot(), bindings: LocalBindings()) }
    }
    @Test
    func testPublicURLAndOrdinaryArgumentsChangesRemainPortable() throws {
        let first = try PortableConfiguration.export(["command": .string("npx"), "args": .array([.string("@example/tool"), .string("--port"), .string("8080")]), "url": .string("https://example.test/mcp")], provider: .claude, name: "tool")
        let second = try PortableConfiguration.export(["command": .string("npx"), "args": .array([.string("@example/new-tool")]), "url": .string("https://other.test/mcp")], provider: .claude, name: "tool")
        #expect(first != second)
        #expect(first.fields["url"] == .string("https://example.test/mcp"))
        #expect(first.fields["args"] == .array([.string("@example/tool"), .string("--port"), .string("8080")]))
    }
    @Test
    func testUnknownLargeIntegerSurvivesJSONMergeExactly() throws {
        try write(".claude.json", #"{"unknown":9223372036854775807,"mcpServers":{}}"#)
        let id = ItemID(provider: .claude, kind: .mcp, path: "tool")
        let entry = SyncEntry(id: id, relativePath: "claude/mcp/746f6f6c.json", content: try PortableConfiguration.encode(PortableMCP(fields: ["command": .string("tool")])))
        let changes = try ClaudeAdapter(paths: ProviderPaths(home: home)).prepare(desired: Snapshot(entries: [id: entry]), bindings: LocalBindings())
        #expect(String(decoding: try #require(changes.last?.content), as: UTF8.self).contains("9223372036854775807"))
    }
    @Test
    func testRemovedPublicMCPFieldsAreRemovedWhileCredentialsStayLocal() throws {
        let result = try PortableConfiguration.restore(PortableMCP(fields: ["command": .string("new")]), existing: ["command": .string("old"), "args": .array([.string("obsolete")]), "env": .object(["TOKEN": .string("local-secret")])], provider: .claude, bindings: LocalBindings())
        #expect(result["args"] == nil)
        #expect(result["env"] == .object(["TOKEN": .string("local-secret")]))
    }

    @Test
    func testCodexTomlMCPRoundTripPreservesUnknownRootTypesAndCredentials() throws {
        try write(".codex/config.toml", """
        # formatting is intentionally not preserved
        model = "local-model"
        unknown_integer = 9223372036854775807
        unknown_date = 2026-11-02
        [projects."/local"]
        trust_level = "trusted"
        [mcp_servers."tool.name"]
        command = "uvx"
        args = ["--token", "source-secret"]
        [mcp_servers."tool.name".env]
        TOKEN = "source-env-secret"
        """)
        let adapter = CodexAdapter(paths: ProviderPaths(home: home))
        let desired = try adapter.scan().snapshot
        let entry = try #require(desired.entries.values.first { $0.id.kind == .mcp })
        #expect(!(String(decoding: entry.content, as: UTF8.self).contains("source-secret")))
        try write(".codex/config.toml", """
        model = "destination-model"
        unknown_integer = 9223372036854775807
        unknown_date = 2026-11-02
        [projects."/local"]
        trust_level = "trusted"
        [mcp_servers."tool.name"]
        command = "old"
        args = ["--token", "destination-secret"]
        [mcp_servers."tool.name".env]
        TOKEN = "destination-env-secret"
        """)
        let mutations = try adapter.prepare(desired: desired, bindings: LocalBindings())
        let bytes = try #require(mutations.first { $0.target.lastPathComponent == "config.toml" }?.content)
        let text = String(decoding: bytes, as: UTF8.self)
        for value in ["destination-model", "9223372036854775807", "2026-11-02", "trust_level", "destination-secret", "destination-env-secret", "uvx"] { #expect(text.contains(value), "\(value)") }
        #expect(!(text.contains("source-env-secret")))
    }
    @Test
    func testCodexDisabledPluginPreservesOtherPluginFields() throws {
        try write(".codex/config.toml", """
        [plugins."tool@market"]
        enabled = true
        unknown = "keep"
        """)
        let intent = PluginIntent(id: "tool@market", marketplace: "market", source: "owner/repo", enabled: false)
        let entries = try PluginInstaller.entries(provider: .codex, inventory: [PluginInstallation(intent: intent, scope: "user")])
        let mutations = try CodexAdapter(paths: ProviderPaths(home: home)).prepare(desired: Snapshot(entries: entries), bindings: LocalBindings())
        let text = String(decoding: try #require(mutations.first?.content), as: UTF8.self)
        #expect(text.contains("false")); #expect(text.contains("keep"))
    }

    @Test
    func testReorderedCredentialArgumentsRequireFreshLocalBinding() throws {
        let remote = PortableMCP(fields: ["command": .string("tool"), "args": .array([.string("--token"), .binding("token"), .string("--port"), .string("8080")])])
        let existing: [String: ConfigurationValue] = ["command": .string("tool"), "args": .array([.string("--port"), .string("8080"), .string("--token"), .string("destination-secret")])]
        #expect(throws: (any Error).self) { try PortableConfiguration.restore(remote, existing: existing, provider: .claude, bindings: LocalBindings()) }
        let restored = try PortableConfiguration.restore(remote, existing: existing, provider: .claude, bindings: LocalBindings(values: ["token": .string("explicit-input")]))
        #expect(restored["args"] == .array([.string("--token"), .string("explicit-input"), .string("--port"), .string("8080")]))
    }

    @Test
    func testMalformedCredentialContainersAreNotExportedAsRawValues() throws {
        #expect(throws: (any Error).self) { try PortableConfiguration.export(["command": .string("tool"), "env": .object(["PIN": .integer(123456)])], provider: .claude, name: "tool") }
        #expect(throws: (any Error).self) { try PortableConfiguration.export(["command": .string("tool"), "args": .array([.integer(123456)])], provider: .claude, name: "tool") }
    }

}

private actor ProviderProgressRecorder {
    private(set) var values: [CheckProgress] = []
    func record(_ step: CheckProgress) { values.append(step) }
}

extension ProviderAdapterTests {
    @Test
    func testApplyingHealthyMCPPreservesMalformedUnmanagedServers() throws {
        try write(".claude.json", #"{"mcpServers":{"bad":{"args":123},"healthy":{"command":"old"}}}"#)
        try write(".codex/config.toml", "[mcp_servers.bad]\nargs = 123\n[mcp_servers.date]\ncommand = 2026-11-02\n[mcp_servers.healthy]\ncommand = \"old\"\n")
        for provider in ProviderID.allCases {
            let id = ItemID(provider: provider, kind: .mcp, path: "healthy")
            let entry = SyncEntry(id: id, relativePath: "\(provider.rawValue)/mcp/6865616c746879.json", content: try PortableConfiguration.encode(PortableMCP(fields: ["command": .string("new")])))
            let desired = Snapshot(entries: [id: entry])
            let mutations = try provider == .claude ? ClaudeAdapter(paths: ProviderPaths(home: home)).prepare(desired: desired, bindings: LocalBindings()) : CodexAdapter(paths: ProviderPaths(home: home)).prepare(desired: desired, bindings: LocalBindings())
            let text = String(decoding: try #require(mutations.last?.content), as: UTF8.self)
            #expect(text.contains("bad"), "\(provider.rawValue)")
            #expect(text.contains("123"), "\(provider.rawValue)")
            if provider == .codex { #expect(text.contains("2026-11-02")) }
        }
    }
    @Test
    func testWrongShapeExistingMCPBlocksTargetOverwrite() throws {
        try write(".claude.json", #"{"mcpServers":{"bad":123}}"#)
        try write(".codex/config.toml", "[mcp_servers]\nbad = 123\n")
        for provider in ProviderID.allCases {
            let id = ItemID(provider: provider, kind: .mcp, path: "bad")
            let entry = SyncEntry(id: id, relativePath: "\(provider.rawValue)/mcp/626164.json", content: try PortableConfiguration.encode(PortableMCP(fields: ["command": .string("tool")])))
            let desired = Snapshot(entries: [id: entry])
            if provider == .claude { #expect(throws: (any Error).self) { try ClaudeAdapter(paths: ProviderPaths(home: home)).prepare(desired: desired, bindings: LocalBindings()) } }
            else { #expect(throws: (any Error).self) { try CodexAdapter(paths: ProviderPaths(home: home)).prepare(desired: desired, bindings: LocalBindings()) } }
        }
    }
    @Test
    func testIncomingSkillsRejectExcludedPathsAndInternalAliases() throws {
        for provider in ProviderID.allCases {
            let root = ProviderPaths(home: home).skillsRoot(for: provider)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("example/.git"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("example/alias"), withDestinationURL: root.appendingPathComponent("example/.git"))
            for path in ["example/.env", "example/nested/.ENV.production", "example/auth.json", "example/.credentials.json", "example/.git/config", "example/cache/file", "example/node_modules/file", "example/.system/file", "example/.trash/file", "example/alias/config"] + (provider == .claude ? ["example/synced/file"] : []) {
                let id = ItemID(provider: provider, kind: .skill, path: path)
                let entry = SyncEntry(id: id, relativePath: "\(provider.rawValue)/skills/\(path)", content: Data("remote".utf8))
                #expect(throws: (any Error).self, "\(path)") { try ProviderFiles(provider: provider, paths: ProviderPaths(home: home)).prepare(desired: Snapshot(entries: [id: entry])) }
            }
        }
    }
}
