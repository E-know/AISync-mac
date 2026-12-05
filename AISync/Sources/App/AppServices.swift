import AppKit
import AuthenticationServices
import Foundation

struct AppPreferences: Codable, Equatable, Sendable {
    var clientID = ""
    var codexRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
    var codexSkillsRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agents/skills").path
    var claudeRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
    var claudeConfiguration = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json").path
    var codexSharedSkillRoots: [String]? = nil
    var claudeSharedSkillRoots: [String]? = nil
    var codexExecutable = ""
    var claudeExecutable = ""
    var codexSources: [String: String] = [:]
    var claudeSources: [String: String] = [:]
    var repository: RepositoryIdentity?
    var paths: ProviderPaths {
        ProviderPaths(home: FileManager.default.homeDirectoryForCurrentUser, codexRoot: URL(fileURLWithPath: codexRoot), codexSkillsRoot: URL(fileURLWithPath: codexSkillsRoot), claudeRoot: URL(fileURLWithPath: claudeRoot), claudeConfiguration: URL(fileURLWithPath: claudeConfiguration), codexSharedSkillRoots: sharedSkillRoots(.codex), claudeSharedSkillRoots: sharedSkillRoots(.claude))
    }
    func sharedSkillRoots(_ provider: ProviderID) -> [URL] {
        ((provider == .codex ? codexSharedSkillRoots : claudeSharedSkillRoots) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    func installer(_ provider: ProviderID) -> PluginInstaller? {
        let path = provider == .codex ? codexExecutable : claudeExecutable
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return PluginInstaller(provider: provider, executable: URL(fileURLWithPath: path), environment: provider == .codex ? ["CODEX_HOME": codexRoot] : ["CLAUDE_CONFIG_DIR": claudeRoot], localSources: sources(provider))
    }
    func sources(_ provider: ProviderID) -> [String: URL] {
        (provider == .codex ? codexSources : claudeSources).mapValues { URL(fileURLWithPath: $0) }
    }
}

/// Provider commands are argument arrays, never shell text. Output is consumed by strict parsers and never displayed or logged.
enum ProviderProcess {
    static func run(_ command: PluginCommand) throws -> Data {
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = ProcessInfo.processInfo.environment.merging(command.environment) { _, next in next }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw PluginFailure.actionFailed }
        let timer = DispatchSource.makeTimerSource()
        timer.schedule(deadline: .now() + 60)
        timer.setEventHandler { if process.isRunning { process.terminate() } }
        timer.resume()
        defer { timer.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PluginFailure.actionFailed }
        return data
    }
}

actor ProviderRuntime {
    let preferences: AppPreferences
    let bindings: LocalBindings
    private let progress: CheckProgressHandler
    private var approved: [ProviderID: PluginInstallPlan] = [:]
    init(preferences: AppPreferences, bindings: LocalBindings, progress: @escaping CheckProgressHandler = { _ in }) {
        self.preferences = preferences; self.bindings = bindings; self.progress = progress
    }
    private func inventoryReport(_ provider: ProviderID) throws -> PluginInventoryReport? {
        guard let installer = preferences.installer(provider) else { return nil }
        return try installer.readInventoryReport(run: ProviderProcess.run)
    }
    private func inventory(_ provider: ProviderID, requiring ids: Set<String>) throws -> [PluginInstallation]? {
        guard let report = try inventoryReport(provider) else { return nil }
        return try Self.checkedInstallations(report, provider: provider, requiring: ids)
    }
    private static func checkedInstallations(_ report: PluginInventoryReport, provider: ProviderID, requiring ids: Set<String>) throws -> [PluginInstallation] {
        guard !report.unmanagedItems.contains(where: { $0.provider == provider && $0.kind == .plugin && ids.contains($0.path) }) else { throw PluginFailure.invalidInventory }
        return report.installations
    }
    private func checkedInventory(_ installer: PluginInstaller, requiring ids: Set<String>) throws -> [PluginInstallation] {
        try Self.checkedInstallations(installer.readInventoryReport(run: ProviderProcess.run), provider: installer.provider, requiring: ids)
    }
    private func adapters() async -> (CodexAdapter, ClaudeAdapter, [ScanDiagnostic], Set<ItemID>) {
        var diagnostics: [ScanDiagnostic] = []
        var unmanaged: Set<ItemID> = []
        func read(_ provider: ProviderID) -> [PluginInstallation]? {
            do {
                guard let report = try inventoryReport(provider) else {
                    diagnostics.append(ScanDiagnostic(path: "\(provider.rawValue)/plugins", message: "Plugin inventory was not checked. Choose an existing, executable CLI file in Settings, save, and check again."))
                    return nil
                }
                diagnostics += report.diagnostics; unmanaged.formUnion(report.unmanagedItems)
                return report.installations
            } catch { diagnostics.append(ScanDiagnostic(path: "\(provider.rawValue)/plugins", message: error.localizedDescription)); return nil }
        }
        await progress(.readingPlugins(.codex))
        let codex = CodexAdapter(paths: preferences.paths, pluginInventory: read(.codex), localSources: preferences.sources(.codex))
        await progress(.readingPlugins(.claude))
        let claude = ClaudeAdapter(paths: preferences.paths, pluginInventory: read(.claude), localSources: preferences.sources(.claude))
        return (codex, claude, diagnostics, unmanaged)
    }
    func scan() async throws -> ScanResult {
        let (codex, claude, diagnostics, unmanaged) = await adapters()
        await progress(.readingSettings(.codex))
        let first = try codex.scan()
        await progress(.readingSettings(.claude))
        let second = try claude.scan()
        return ScanResult(snapshot: Snapshot(entries: first.snapshot.entries.merging(second.snapshot.entries) { _, new in new }), diagnostics: first.diagnostics + second.diagnostics + diagnostics, fingerprints: first.fingerprints.merging(second.fingerprints) { _, new in new }, unavailableScopes: first.unavailableScopes.union(second.unavailableScopes), unmanagedItems: first.unmanagedItems.union(second.unmanagedItems).union(unmanaged), sourceBindings: (first.sourceBindings ?? []) + (second.sourceBindings ?? []), fileTargets: (first.fileTargets ?? [:]).merging(second.fileTargets ?? [:]) { _, new in new }, unavailableSkills: (first.unavailableSkills ?? []).union(second.unavailableSkills ?? []))
    }
    func observations() throws -> [FileObservation] {
        try CodexAdapter(paths: preferences.paths).observations() + ClaudeAdapter(paths: preferences.paths).observations()
    }
    func prepare(_ desired: Snapshot, scopes: Set<ItemScope>? = nil) async throws -> [FileMutation] {
        let (codex, claude, _, _) = await adapters()
        let mutations = try codex.prepare(desired: desired, bindings: bindings, scopes: scopes) + claude.prepare(desired: desired, bindings: bindings, scopes: scopes)
        return try ProviderFiles.coalesceSkillMutations(mutations, desired: desired, paths: preferences.paths, scopes: scopes)
    }
    func pluginPlans(_ entries: [SyncEntry], removing: Set<ItemID> = []) throws -> [PluginInstallPlan] {
        var plans: [PluginInstallPlan] = []
        for provider in ProviderID.allCases {
            let selected = entries.filter { $0.id.provider == provider }
            let removals = removing.filter { $0.provider == provider }.map(\.path)
            guard !selected.isEmpty || !removals.isEmpty else { continue }
            guard let installer = preferences.installer(provider), let current = try inventory(provider, requiring: Set(selected.map(\.id.path) + removals)) else { throw PluginFailure.invalidInventory }
            let desired = Snapshot(entries: Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) }))
            plans.append(try installer.plan(desired: desired, installed: current, removing: removals))
        }
        return plans
    }
    func approve(_ plans: [PluginInstallPlan]) { approved = Dictionary(uniqueKeysWithValues: plans.map { ($0.provider, $0) }) }
    func install(_ entries: [SyncEntry]) throws {
        for provider in ProviderID.allCases {
            let entries = entries.filter { $0.id.provider == provider }
            guard !entries.isEmpty else { continue }
            guard let plan = approved[provider], let installer = preferences.installer(provider), Set(entries.map(\.id.path)).isSubset(of: Set(plan.desired.map(\.id))) else { throw PluginFailure.approvalRequired }
            let expected = try entries.map { try JSONDecoder().decode(PluginIntent.self, from: $0.content) }
            guard expected.allSatisfy({ plan.desired.contains($0) }) else { throw PluginFailure.approvalRequired }
            let targetIDs = Set(expected.map(\.id) + expected.flatMap(\.dependencies))
            let subset = try installer.plan(desired: expected, installed: try checkedInventory(installer, requiring: targetIDs))
            guard subset.commands.allSatisfy({ plan.commands.contains($0) }) else { throw PluginFailure.approvalRequired }
            try installer.execute(subset, approvedPlanID: subset.id, run: ProviderProcess.run, inventory: { try self.checkedInventory(installer, requiring: targetIDs) })
        }
    }
    func remove(_ ids: [ItemID]) throws {
        for provider in ProviderID.allCases {
            let requested = ids.filter { $0.provider == provider }.map(\.path)
            guard !requested.isEmpty else { continue }
            guard let plan = approved[provider], let installer = preferences.installer(provider), Set(requested).isSubset(of: Set(plan.removals)) else { throw PluginFailure.approvalRequired }
            let targetIDs = Set(requested)
            let actual = try checkedInventory(installer, requiring: targetIDs)
            let pending = requested.filter { id in actual.contains { $0.scope == "user" && $0.intent.id == id } }
            if pending.isEmpty { continue }
            let subset = try installer.plan(desired: [PluginIntent](), installed: actual, removing: pending)
            guard subset.commands.allSatisfy({ plan.commands.contains($0) }) else { throw PluginFailure.approvalRequired }
            try installer.execute(subset, approvedPlanID: subset.id, run: ProviderProcess.run, inventory: { try self.checkedInventory(installer, requiring: targetIDs) })
        }
    }
    func verify(_ entries: [SyncEntry]) throws -> Set<ItemID> {
        var verified: Set<ItemID> = []
        for provider in ProviderID.allCases {
            let wanted = entries.filter { $0.id.provider == provider }
            if wanted.isEmpty { continue }
            guard let actual = try inventory(provider, requiring: Set(wanted.map(\.id.path))) else { continue }
            for entry in wanted {
                let intent = try JSONDecoder().decode(PluginIntent.self, from: entry.content)
                if actual.contains(where: { $0.scope == "user" && $0.intent == intent }) { verified.insert(entry.id) }
            }
        }
        return verified
    }
}

#if DEBUG
actor FixtureRemote {
    var value: RemoteSnapshot
    init(_ value: RemoteSnapshot) { self.value = value }
    func fetch(progress: CheckProgressHandler = { _ in }) async -> RemoteSnapshot {
        let snapshot = value
        await progress(.fetchingManifest)
        let entries = snapshot.snapshot.entries.values.sorted { $0.relativePath < $1.relativePath }
        for (index, entry) in entries.enumerated() {
            await progress(.fetchingFile(path: entry.relativePath, index: index + 1, total: entries.count))
        }
        await progress(.verifyingRepository)
        return snapshot
    }
    func commit(_ desired: Snapshot, _ previous: RemoteSnapshot) throws -> RemoteSnapshot {
        guard previous == value else { throw GitHubError.remoteAdvanced }
        value = RemoteSnapshot(snapshot: desired, repository: value.repository, branch: value.branch, commitSHA: UUID().uuidString)
        return value
    }
}

#endif

protocol GitHubLoginHandling: Sendable {
    func beginDeviceLogin() async throws -> DeviceChallenge
    func completeDeviceLogin(_ challenge: DeviceChallenge) async throws -> GitHubAccount
}
extension GitHubAuth: GitHubLoginHandling {}

#if DEBUG
/// Explicit UI-test authorization; no browser, network, or credential storage is involved.
actor FixtureGitHubLogin: GitHubLoginHandling {
    private var decision: Bool?
    func beginDeviceLogin() -> DeviceChallenge {
        decision = nil
        return DeviceChallenge(deviceCode: "synthetic-device", userCode: "PREVIEW-1234", verificationURI: URL(string: "https://github.com/login/device")!, expiresAt: Date().addingTimeInterval(900), interval: 1)
    }
    func completeDeviceLogin(_ challenge: DeviceChallenge) async throws -> GitHubAccount {
        while decision == nil { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        guard decision == true else { throw GitHubError.authorizationDenied }
        return GitHubAccount(id: 1, login: "synthetic-preview")
    }
    func decide(approved: Bool) { decision = approved }
}
#endif

@MainActor
protocol GitHubAuthorizationPresenting: AnyObject {
    func open(_ url: URL, userClosed: @escaping @MainActor () -> Void) -> Bool
    func cancel()
}

/// GitHub Device Flow has no redirect callback. The token poll is the only success signal;
/// this system web session is dismissed explicitly after that poll succeeds.
@MainActor
final class GitHubAuthorizationWindow: NSObject, GitHubAuthorizationPresenting, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var activeID: UUID?
    private var anchor: NSWindow?
    func open(_ url: URL, userClosed: @escaping @MainActor () -> Void) -> Bool {
        cancel()
        guard url.scheme == "https", url.host == "github.com", let window = NSApplication.shared.mainWindow ?? NSApplication.shared.keyWindow else { return false }
        anchor = window
        let id = UUID()
        activeID = id
        // GitHub never redirects Device Flow to this scheme. Callback URLs are not consumed as credentials.
        // The system can call back on its XPC queue. Do not inherit MainActor before the explicit hop.
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("aisync-device-flow-unused")) { @Sendable [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeID == id else { return }
                self.activeID = nil; self.session = nil; self.anchor = nil
                userClosed()
            }
        }
        session.presentationContextProvider = self
        self.session = session
        guard session.start() else { cancel(); return false }
        return true
    }
    func cancel() {
        activeID = nil
        let previous = session
        session = nil; anchor = nil
        previous?.cancel()
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor ?? NSWindow() }
}
