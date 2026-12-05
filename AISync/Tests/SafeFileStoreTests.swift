import Darwin
import Foundation
import Testing
@testable import AISync

final class SafeFileStoreTests {
    private let temporary: URL
    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }
    deinit {
        do { try FileManager.default.removeItem(at: temporary) }
        catch { Issue.record("Failed to remove test directory: \(error)") }
    }
    private func write(_ path: String, _ text: String, executable: Bool = false) throws -> URL {
        let url = temporary.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        return url
    }
    @Test
    func testInstructionsStayProviderSpecific() throws {
        let a = try write("codex/AGENTS.md", "A")
        let b = try write("claude/CLAUDE.md", "B")
        let roots = [ScanRoot(url: a, provider: .codex, kind: .instructions, relativePrefix: "codex/instructions"), ScanRoot(url: b, provider: .claude, kind: .instructions, relativePrefix: "claude/instructions")]
        let snapshot = try SafeFileStore(roots: roots).scan().snapshot
        #expect(snapshot.entries[ItemID(provider: .codex, kind: .instructions, path: "AGENTS.md")]?.content == Data("A".utf8))
        #expect(snapshot.entries[ItemID(provider: .claude, kind: .instructions, path: "CLAUDE.md")]?.content == Data("B".utf8))
    }
    @Test
    func testSkillAssetsAndExecutableBitRoundTrip() throws {
        _ = try write("skills/example/SKILL.md", "instructions")
        _ = try write("skills/example/assets/icon.svg", "<svg/>")
        let script = try write("skills/example/scripts/run.sh", "#!/bin/sh\n", executable: true)
        let root = ScanRoot(url: temporary.appendingPathComponent("skills"), provider: .codex, kind: .skill, relativePrefix: "codex/skills")
        let store = SafeFileStore(roots: [root], stagingDirectory: temporary.appendingPathComponent("stage"))
        let snapshot = try store.scan().snapshot
        #expect(snapshot.entries.count == 3)
        let id = ItemID(provider: .codex, kind: .skill, path: "example/scripts/run.sh")
        let entry = try #require(snapshot.entries[id])
        #expect(entry.isExecutable)
        #expect(try SafeFileStore.fingerprint(of: script) == entry.digest)
        let stage = try store.stage(snapshot.entries.values.map { FileMutation(target: temporary.appendingPathComponent("destination/\($0.id.path)"), relativePath: $0.relativePath, expectedFingerprint: nil, content: $0.content, isExecutable: $0.isExecutable) })
        let staged = stage.appendingPathComponent("codex/skills/example/scripts/run.sh")
        #expect(try Data(contentsOf: staged) == Data("#!/bin/sh\n".utf8))
        #expect(try FileManager.default.attributesOfItem(atPath: staged.path)[.posixPermissions] as? Int == 0o700)
    }
    @Test
    func testSymlinkEscapeIsRejected() throws {
        let outside = try write("outside/secret", "do not read")
        let root = temporary.appendingPathComponent("skills")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: outside)
        let scan = try SafeFileStore(roots: [ScanRoot(url: root, provider: .codex, kind: .skill, relativePrefix: "codex/skills")]).scan()
        #expect(scan.snapshot.entries.isEmpty)
        #expect(!(scan.diagnostics.isEmpty))
        #expect(scan.isUnavailable(ItemID(provider: .codex, kind: .skill, path: "escape")))
    }
    @Test
    func testCaseAndUnicodeCollisionIsReported() throws {
        #expect(throws: (any Error).self) { try SafeFileStore.validateRelativePaths(["codex/skills/Tool/a", "codex/skills/tool/a"]) }
        #expect(throws: (any Error).self) { try SafeFileStore.validateRelativePaths(["codex/skills/caf\u{e9}", "codex/skills/cafe\u{301}"]) }
    }
    @Test
    func testFileDirectoryCollisionWithInterveningNameIsRejected() throws {
        #expect(throws: (any Error).self) { try SafeFileStore.validateRelativePaths(["a", "a-b", "a/file"]) }
    }
    @Test
    func testTraversalAndAbsolutePathsAreRejectedBeforeStaging() throws {
        for path in ["../escape", "/absolute", "a/../../escape", "a//b", "a/./b", "a\\b"] {
            #expect(throws: (any Error).self, "\(path)") { try SafeFileStore.validateRelativePaths([path]) }
        }
    }
    @Test
    func testManagedDirectoriesAreExcluded() throws {
        for path in ["synced/managed/SKILL.md", ".trash/deleted/SKILL.md", ".system/bundled/SKILL.md", "normal/SKILL.md", "package/.claude-plugin/plugin.json", "package/SKILL.md"] { _ = try write("skills/" + path, "x") }
        let root = ScanRoot(url: temporary.appendingPathComponent("skills"), provider: .claude, kind: .skill, relativePrefix: "claude/skills")
        let scan = try SafeFileStore(roots: [root]).scan()
        #expect(Set(scan.snapshot.entries.keys.map(\.path)) == ["normal/SKILL.md"])
        #expect(scan.diagnostics.count >= 4)
    }
    @Test
    func testAbsentRootIsKnownButUnreadableRootIsUnknown() throws {
        let root = temporary.appendingPathComponent("missing")
        let selection = ScanRoot(url: root, provider: .codex, kind: .skill, relativePrefix: "codex/skills")
        #expect(try SafeFileStore(roots: [selection]).scan().unavailableScopes.isEmpty)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        #expect(!(try SafeFileStore(roots: [selection]).scan().unavailableScopes.isEmpty))
    }
    @Test
    func testLegacySkillRootIsDiscoveredAndDuplicatesBlockAmbiguousScope() throws {
        _ = try write(".agents/skills/example/SKILL.md", "official")
        _ = try write(".codex/skills/example/SKILL.md", "legacy")
        let paths = ProviderPaths(home: temporary)
        let scan = try SafeFileStore(roots: paths.fileRoots).scan()
        #expect(scan.unavailableScopes.contains(ItemScope(provider: .codex, kind: .skill)))
        #expect(scan.snapshot.entries.isEmpty)
        #expect(!(scan.diagnostics.isEmpty))
    }
    @Test
    func testFinderMetadataInBothCodexSkillRootsDoesNotBlockSkills() throws {
        for root in [".agents/skills", ".codex/skills"] {
            _ = try write(root + "/.DS_Store", "Finder metadata")
        }
        _ = try write(".agents/skills/official/SKILL.md", "official")
        _ = try write(".codex/skills/legacy/SKILL.md", "legacy")
        _ = try write(".agents/skills/official/.DS_Store", "nested metadata")
        let scan = try SafeFileStore(roots: ProviderPaths(home: temporary).fileRoots).scan()
        #expect(scan.unavailableScopes.isEmpty)
        #expect(Set(scan.snapshot.entries.keys.map(\.path)) == ["official/SKILL.md", "legacy/SKILL.md"])
    }
    @Test
    func testFinderMetadataIsRejectedByPortableSkillAndPluginPolicy() throws {
        for provider in [ProviderID.codex, .claude] {
            for kind in [ItemKind.skill, .localPlugin] {
                for path in [".DS_Store", "example/.DS_Store"] {
                    #expect(throws: (any Error).self, "\(path)") { try PortableFilePolicy.validate(path, provider: provider, kind: kind) }
                }
            }
        }
    }
    @Test
    func testSafeInternalLinkIsReadAndCyclesAreUnknown() throws {
        _ = try write("skills/example/SKILL.md", "instructions")
        let root = temporary.appendingPathComponent("skills")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("copy"), withDestinationURL: root.appendingPathComponent("example"))
        let store = SafeFileStore(roots: [ScanRoot(url: root, provider: .codex, kind: .skill, relativePrefix: "codex/skills")])
        #expect(try store.scan().snapshot.entries.count == 2)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("example/loop"), withDestinationURL: root)
        #expect(try store.scan().isUnavailable(ItemID(provider: .codex, kind: .skill, path: "example/SKILL.md")))
    }
    @Test
    func testExplicitSharedRootFollowsOnlyExistingAliasesAndPreservesNames() throws {
        _ = try write("shared/design/SKILL.md", "shared rules")
        _ = try write("shared/unlinked/SKILL.md", "not a Claude skill")
        _ = try write(".claude/skills/local/SKILL.md", "local rules")
        let alias = temporary.appendingPathComponent(".claude/skills/review")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: temporary.appendingPathComponent("shared/design"))
        #expect(try SafeFileStore(roots: ProviderPaths(home: temporary).fileRoots).scan().isUnavailable(ItemID(provider: .claude, kind: .skill, path: "review/SKILL.md")))
        let paths = ProviderPaths(home: temporary, claudeSharedSkillRoots: [temporary.appendingPathComponent("shared")])
        let scan = try SafeFileStore(roots: paths.fileRoots).scan()
        #expect(scan.unavailableScopes.isEmpty)
        #expect(Set(scan.snapshot.entries.keys.map(\.path)) == ["local/SKILL.md", "review/SKILL.md"])
        let targetPath = try #require(realpath(temporary.appendingPathComponent("shared/design").path, nil))
        defer { free(targetPath) }
        #expect(scan.sourceBindings?.contains { $0.logical == alias && $0.resolved.path == String(cString: targetPath) } == true)
    }
    @Test
    func testSkillAliasesCannotReadProviderInstructionsOrConfiguration() throws {
        for (index, reservedPath) in [".codex/AGENTS.md", ".codex/AGENTS.override.md", ".codex/config.toml", ".claude/CLAUDE.md", ".claude.json", ".codex/agents.md"].enumerated() {
            let home = temporary.appendingPathComponent("reserved-\(index)")
            let reserved = try write("reserved-\(index)/" + reservedPath, "private provider configuration")
            let skill = home.appendingPathComponent(".claude/skills/example")
            try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: skill.appendingPathComponent("linked.txt"), withDestinationURL: reserved)
            let paths = ProviderPaths(home: home, claudeSharedSkillRoots: [reserved.deletingLastPathComponent()])
            let roots = paths.fileRoots.filter { $0.provider == .claude && $0.kind == .skill }
            let scan = try SafeFileStore(roots: roots).scan()
            #expect(scan.isUnavailable(ItemID(provider: .claude, kind: .skill, path: "example/linked.txt")), "\(reservedPath)")
            #expect(scan.snapshot.entries.isEmpty, "Reserved provider files must never become raw skill content")
            #expect(scan.diagnostics.contains { $0.message.contains("provider instructions or configuration") }, "\(reservedPath)")
            #expect(!(scan.diagnostics.map(\.message).joined().contains("private provider configuration")))
        }
    }
    @Test
    func testOrdinarySkillSiblingsWithProviderFilenamesRemainSyncable() throws {
        _ = try write(".codex/AGENTS.md", "provider rules")
        _ = try write(".codex/config.toml", "provider configuration")
        _ = try write(".agents/skills/example/AGENTS.md", "skill reference")
        _ = try write(".agents/skills/example/config.toml", "skill example")
        _ = try write(".claude/skills/example/CLAUDE.md", "Claude skill reference")
        let paths = ProviderPaths(home: temporary)
        let scan = try SafeFileStore(roots: paths.fileRoots.filter { $0.kind == .skill }).scan()
        #expect(scan.unavailableScopes.isEmpty)
        #expect(Set(scan.snapshot.entries.keys.map { "\($0.provider.rawValue)/\($0.path)" }) == ["codex/example/AGENTS.md", "codex/example/config.toml", "claude/example/CLAUDE.md"])
    }
    @Test
    func testLegacyRootAliasToSameSkillFolderDoesNotCreateFalseCollision() throws {
        _ = try write(".agents/skills/example/SKILL.md", "one source")
        try FileManager.default.createDirectory(at: temporary.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: temporary.appendingPathComponent(".codex/skills"), withDestinationURL: temporary.appendingPathComponent(".agents/skills"))
        let scan = try SafeFileStore(roots: ProviderPaths(home: temporary).fileRoots).scan()
        #expect(scan.unavailableScopes.isEmpty)
        #expect(scan.snapshot.entries.count == 1)
    }
    @Test(arguments: [".agents/skills", ".codex/skills"])
    func testCodexSkillAliasesBetweenRootsAreReadOnce(_ originalRoot: String) throws {
        _ = try write(originalRoot + "/example/SKILL.md", "one source")
        _ = try write(originalRoot + "/example/scripts/run.sh", "script", executable: true)
        let aliasRoot = originalRoot == ".agents/skills" ? ".codex/skills" : ".agents/skills"
        let alias = temporary.appendingPathComponent(aliasRoot + "/example")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: "../../" + originalRoot + "/example")

        let scan = try SafeFileStore(roots: ProviderPaths(home: temporary).fileRoots).scan()

        #expect(scan.unavailableScopes.isEmpty)
        #expect(scan.snapshot.entries.count == 2)
        #expect(scan.snapshot.entries[ItemID(provider: .codex, kind: .skill, path: "example/SKILL.md")]?.content == Data("one source".utf8))
        #expect(scan.snapshot.entries[ItemID(provider: .codex, kind: .skill, path: "example/scripts/run.sh")]?.isExecutable == true)
        #expect(scan.sourceBindings?.contains { $0.logical == alias } == true)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: temporary.appendingPathComponent("different"))
        #expect(throws: (any Error).self) { try SourceBinding.validate(scan.sourceBindings) }
    }
    @Test
    func testUnapprovedSkillLinkPreservesOtherSkillsWithoutReadingItsTarget() throws {
        _ = try write(".agents/skills/a-local/SKILL.md", "first")
        _ = try write(".agents/skills/z-local/SKILL.md", "last")
        _ = try write("outside/blocked/SKILL.md", "not approved")
        let alias = temporary.appendingPathComponent(".agents/skills/blocked")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: temporary.appendingPathComponent("outside/blocked"))

        let scan = try SafeFileStore(roots: ProviderPaths(home: temporary).fileRoots).scan()

        #expect(scan.unavailableScopes.isEmpty)
        #expect(Set(scan.snapshot.entries.keys.map(\.path)) == ["a-local/SKILL.md", "z-local/SKILL.md"])
        #expect(scan.diagnostics.contains { $0.path == alias.path && $0.message.contains("outside selected folders") })
        #expect(!scan.snapshot.entries.values.contains { $0.content == Data("not approved".utf8) })
    }
    @Test
    func testFailedSkillDiscardsItsPartialFilesAndKeepsOtherSkills() throws {
        _ = try write(".agents/skills/blocked/SKILL.md", "partial")
        _ = try write(".agents/skills/healthy/SKILL.md", "healthy")
        let alias = temporary.appendingPathComponent(".agents/skills/blocked/z-broken")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: temporary.appendingPathComponent("missing"))

        let scan = try SafeFileStore(roots: ProviderPaths(home: temporary).fileRoots).scan()

        #expect(scan.unavailableScopes.isEmpty)
        #expect(Set(scan.snapshot.entries.keys.map(\.path)) == ["healthy/SKILL.md"])
        #expect(scan.fingerprints.keys.allSatisfy { $0.path == "healthy/SKILL.md" })
        #expect(scan.fileTargets?.keys.allSatisfy { $0.path == "healthy/SKILL.md" } == true)
    }
    @Test
    func testFailedSkillInOneCodexRootCannotHideHealthySkillsInOtherRoot() throws {
        _ = try write(".agents/skills/blocked/SKILL.md", "partial")
        _ = try write(".codex/skills/blocked/SKILL.md", "different original")
        _ = try write(".codex/skills/healthy/SKILL.md", "healthy")
        try FileManager.default.createSymbolicLink(at: temporary.appendingPathComponent(".agents/skills/blocked/z-broken"), withDestinationURL: temporary.appendingPathComponent("missing"))

        let scan = try SafeFileStore(roots: ProviderPaths(home: temporary).fileRoots).scan()

        #expect(scan.unavailableScopes.isEmpty)
        #expect(Set(scan.snapshot.entries.keys.map(\.path)) == ["healthy/SKILL.md"])
        #expect(scan.isUnavailable(ItemID(provider: .codex, kind: .skill, path: "blocked/SKILL.md")))
    }
    @Test
    func testFingerprintIncludesExecutableMode() throws {
        let file = try write("file", "same")
        let before = try SafeFileStore.fingerprint(of: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        #expect(before != nil)
        #expect(try before != SafeFileStore.fingerprint(of: file))
    }
}

extension SafeFileStoreTests {
    @Test
    func testInternalAliasesNeverExportExcludedCredentialOrGitTargets() throws {
        _ = try write("skills/example/.env", "local credential")
        _ = try write("skills/example/.git/config", "local git")
        _ = try write("skills/example/cache/file", "cache")
        let root = temporary.appendingPathComponent("skills")
        for (alias, target) in [("credential-alias", ".env"), ("git-alias", ".git"), ("cache-alias", "cache")] {
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("example/" + alias), withDestinationURL: root.appendingPathComponent("example/" + target))
        }
        let scan = try SafeFileStore(roots: [ScanRoot(url: root, provider: .codex, kind: .skill, relativePrefix: "codex/skills")]).scan()
        #expect(scan.snapshot.entries.isEmpty)
        #expect(scan.unavailableScopes.isEmpty)
    }
}
