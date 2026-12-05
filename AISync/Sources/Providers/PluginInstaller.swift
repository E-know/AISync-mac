import Foundation

struct PluginIntent: Codable, Equatable, Sendable {
    let id: String
    let marketplace: String
    let source: String
    var ref: String? = nil
    var enabled: Bool = true
    var version: String? = nil
    var dependencies: [String] = []
}
struct PluginInstallation: Codable, Equatable, Sendable {
    let intent: PluginIntent
    let scope: String
}
struct PluginCommand: Codable, Equatable, Sendable {
    let executable: URL
    let arguments: [String]
    var environment: [String: String] = [:]
}
struct PluginInstallPlan: Codable, Equatable, Sendable {
    var id = UUID()
    let provider: ProviderID
    let desired: [PluginIntent]
    let commands: [PluginCommand]
    var removals: [String] = []
}

struct PluginInventoryReport: Sendable {
    var installations: [PluginInstallation] = []
    var unmanagedItems: Set<ItemID> = []
    var diagnostics: [ScanDiagnostic] = []
}

enum PluginFailure: Error, LocalizedError {
    case approvalRequired, invalidInventory, unsupportedSource, unsupportedPin, dependency(String), actionFailed, verificationFailed
    var errorDescription: String? {
        switch self {
        case .approvalRequired: "Approve the displayed plugin source and exact commands before installation."
        case .invalidInventory: "Plugin inventory is unavailable or incomplete; do not infer deletion."
        case .unsupportedSource: "Select a Git marketplace source. Local packages need an explicitly selected source and a verified local-marketplace workflow; cache paths are not supported."
        case .unsupportedPin: "This CLI cannot prove an exact plugin version installation; select a supported marketplace ref and verify its resolved revision."
        case .dependency(let id): "Plugin dependency must be installed and enabled first: \(id)"
        case .actionFailed: "Plugin action failed; authentication, dependency or marketplace setup may be required. Provider output is withheld because it may contain credentials."
        case .verificationFailed: "Installed plugin source, scope, pin, or enabled state does not match the approved plan."
        }
    }
}

struct PluginInstaller: Sendable {
    let provider: ProviderID
    let executable: URL
    var environment: [String: String] = [:]
    var localSources: [String: URL] = [:]
    private var commandPrefix: [String] { provider == .claude ? ["--setting-sources", "user"] : [] }
    func plan(desired: [PluginIntent], installed: [PluginInstallation], removing: [String] = []) throws -> PluginInstallPlan {
        guard Set(desired.map(\.id)).count == desired.count, Set(removing).count == removing.count, Set(desired.map(\.id)).isDisjoint(with: removing) else { throw PluginFailure.invalidInventory }
        for id in removing {
            guard let item = installed.first(where: { $0.scope == "user" && $0.intent.id == id }) else { throw PluginFailure.invalidInventory }
            try Self.validate(item.intent)
        }
        var commands: [PluginCommand] = []
        var marketplaces: [String: (String, String?)] = [:]
        let desiredByID = Dictionary(uniqueKeysWithValues: desired.map { ($0.id, $0) })
        var visited = Set<String>(); var active = Set<String>(); var ordered: [PluginIntent] = []
        func visit(_ intent: PluginIntent) throws {
            guard !active.contains(intent.id) else { throw PluginFailure.dependency(intent.id) }
            if visited.contains(intent.id) { return }
            active.insert(intent.id)
            for dependency in intent.dependencies {
                if let next = desiredByID[dependency], next.enabled { try visit(next) }
                else if removing.contains(dependency) || !installed.contains(where: { $0.intent.id == dependency && $0.intent.enabled && $0.scope == "user" }) { throw PluginFailure.dependency(dependency) }
            }
            active.remove(intent.id); visited.insert(intent.id); ordered.append(intent)
        }
        for intent in desired.sorted(by: { $0.id < $1.id }) { try visit(intent) }
        func command(_ arguments: [String]) { commands.append(PluginCommand(executable: executable, arguments: commandPrefix + arguments, environment: environment)) }
        for intent in ordered {
            try Self.validate(intent)
            let current = installed.first { $0.intent.id == intent.id && $0.scope == "user" }
            if current?.intent == intent { continue }
            if intent.version != nil { throw PluginFailure.unsupportedPin }
            if let previous = marketplaces[intent.marketplace], previous.0 != intent.source || previous.1 != intent.ref { throw PluginFailure.invalidInventory }
            let sourceMatches = current?.intent.source == intent.source && current?.intent.ref == intent.ref
            if !sourceMatches {
                if marketplaces[intent.marketplace] == nil {
                    if provider == .claude {
                        let source = try resolvedSource(intent) + (intent.ref.map { "#" + $0 } ?? "")
                        command(["plugin", "marketplace", "add", source, "--scope", "user", "--json"])
                    } else {
                        command(["plugin", "marketplace", "add", try resolvedSource(intent)] + (intent.ref.map { ["--ref", $0] } ?? []) + ["--json"])
                    }
                    marketplaces[intent.marketplace] = (intent.source, intent.ref)
                }
                command(provider == .claude ? ["plugin", "install", intent.id, "--scope", "user", "--json"] : ["plugin", "add", intent.id, "--json"])
            }
            if provider == .claude {
                if !intent.enabled || current?.intent.enabled == false { command(["plugin", intent.enabled ? "enable" : "disable", intent.id, "--scope", "user", "--json"]) }
            } // Codex enabled state is a separate user-TOML mutation prepared by CodexAdapter.
        }
        for id in removing.sorted() {
            command(provider == .claude ? ["plugin", "uninstall", id, "--scope", "user", "--json"] : ["plugin", "remove", id, "--json"])
        }
        return PluginInstallPlan(provider: provider, desired: desired, commands: commands, removals: removing.sorted())
    }
    func plan(desired: Snapshot, installed: [PluginInstallation], removing: [String] = []) throws -> PluginInstallPlan {
        let intents = try desired.entries.values.filter { $0.id.provider == provider && $0.id.kind == .plugin }.map {
            let intent = try JSONDecoder().decode(PluginIntent.self, from: $0.content)
            guard intent.id == $0.id.path else { throw PluginFailure.invalidInventory }
            return intent
        }
        if desired.entries.keys.contains(where: { $0.provider == provider && $0.kind == .localPlugin }) { throw PluginFailure.unsupportedSource }
        return try plan(desired: intents, installed: installed, removing: removing)
    }
    func execute(_ plan: PluginInstallPlan, approvedPlanID: UUID, run: (PluginCommand) throws -> Data, inventory: () throws -> [PluginInstallation]) throws {
        guard approvedPlanID == plan.id, plan.provider == provider else { throw PluginFailure.approvalRequired }
        // Verify the displayed commands still equal this installer's computed plan through caller-owned preview state.
        for command in plan.commands {
            guard command.executable == executable, command.environment == environment else { throw PluginFailure.approvalRequired }
            var expectedCommand: String?
            if provider == .claude {
                let arguments = Array(command.arguments.dropFirst(commandPrefix.count))
                guard command.arguments.starts(with: commandPrefix), arguments.count >= 2, arguments[0] == "plugin" else { throw PluginFailure.approvalRequired }
                if arguments[1] == "marketplace" {
                    guard arguments.count >= 3 else { throw PluginFailure.approvalRequired }
                    expectedCommand = "marketplace-" + arguments[2]
                } else { expectedCommand = arguments[1] }
            }
            try Self.validateActionOutput(run(command), provider: provider, expectedCommand: expectedCommand)
        }
        let actual = try inventory()
        guard plan.desired.allSatisfy({ desired in actual.contains { $0.scope == "user" && $0.intent == desired } }), plan.removals.allSatisfy({ id in !actual.contains { $0.scope == "user" && $0.intent.id == id } }) else { throw PluginFailure.verificationFailed }
    }
    static func validateActionOutput(_ output: Data, provider: ProviderID, expectedCommand: String? = nil) throws {
        let bytes: Data
        if provider == .claude {
            guard let last = String(data: output, encoding: .utf8)?.split(whereSeparator: \.isNewline).last else { throw PluginFailure.actionFailed }
            bytes = Data(last.utf8)
        } else { bytes = output }
        guard let object = try? PortableConfiguration.object(bytes), object["success"] != .bool(false), object["error"] == nil, !object.isEmpty else { throw PluginFailure.actionFailed }
        if provider == .claude {
            guard case .string(let command) = object["command"], !command.isEmpty, expectedCommand == nil || expectedCommand == command, object["outcome"] == .string("ok"), case .string = object["message"] else { throw PluginFailure.actionFailed }
        }
    }
    static func validate(_ intent: PluginIntent) throws {
        guard !intent.id.hasPrefix("-"), !intent.marketplace.isEmpty, intent.id.hasSuffix("@" + intent.marketplace), !intent.source.hasPrefix("-"), !intent.source.contains(where: \.isWhitespace), !intent.source.contains("#"), !intent.source.contains("?"), !intent.source.contains("${") else { throw PluginFailure.unsupportedSource }
        if let ref = intent.ref, ref.isEmpty || ref.contains(where: \.isWhitespace) || ref.contains("#") || ref.hasPrefix("-") { throw PluginFailure.unsupportedPin }
        // Machine paths are represented by explicitly selected local source IDs, never portable absolute paths.
        if intent.source.hasPrefix("/") || intent.source.hasPrefix(".") || intent.source.hasPrefix("~") { throw PluginFailure.unsupportedSource }
        if intent.source.hasPrefix("local:") {
            let name = String(intent.source.dropFirst(6))
            guard intent.ref == nil, !name.isEmpty, !name.contains("/") else { throw PluginFailure.unsupportedSource }
            try SafeFileStore.validateRelativePaths([name])
            return
        }
        if intent.source.contains("://") {
            guard let url = URLComponents(string: intent.source), ["https", "ssh"].contains(url.scheme), url.host != nil, (url.user == nil || (url.scheme == "ssh" && url.user == "git")), url.password == nil else { throw PluginFailure.unsupportedSource }
        } else {
            guard intent.source.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else { throw PluginFailure.unsupportedSource }
        }
    }
    var inventoryCommands: [PluginCommand] {
        let arguments = provider == .claude ? [["plugin", "list", "--json"], ["plugin", "marketplace", "list", "--json"]] : [["plugin", "list", "--json"]]
        return arguments.map { PluginCommand(executable: executable, arguments: commandPrefix + $0, environment: environment) }
    }
    func readInventory(run: (PluginCommand) throws -> Data) throws -> [PluginInstallation] {
        let report = try readInventoryReport(run: run)
        guard report.unmanagedItems.isEmpty else { throw PluginFailure.invalidInventory }
        return report.installations
    }
    func readInventoryReport(run: (PluginCommand) throws -> Data) throws -> PluginInventoryReport {
        let commands = inventoryCommands
        if provider == .codex { return try Self.parseCodexInventory(run(commands[0]), localSources: localSources) }
        return try Self.parseClaudeInventoryReport(plugins: run(commands[0]), marketplaces: run(commands[1]), localSources: localSources)
    }
    static func parseCodexInventory(_ bytes: Data, localSources: [String: URL] = [:]) throws -> PluginInventoryReport {
        let root = try PortableConfiguration.object(bytes)
        guard case .array(let installed) = root["installed"], case .array = root["available"] else { throw PluginFailure.invalidInventory }
        var report = PluginInventoryReport()
        for value in installed {
            guard case .object(let item) = value, case .string(let id) = item["pluginId"] else { throw PluginFailure.invalidInventory }
            do {
                guard case .string(let marketplace) = item["marketplaceName"], case .bool(true) = item["installed"], case .bool(let enabled) = item["enabled"], case .object(let metadata) = item["marketplaceSource"], case .string(let kind) = metadata["sourceType"], case .string(let rawSource) = metadata["source"] else { throw PluginFailure.unsupportedSource }
                // Account/managed defaults are discovered, but do not become user-authored install intents.
                if case .string(let policy) = item["installPolicy"], !["AVAILABLE", "available", "Available"].contains(policy) { throw PluginFailure.unsupportedSource }
                let source: String; let ref: String?
                if ["local", "path", "directory"].contains(kind) {
                    guard let selected = localSources.first(where: { $0.value.standardizedFileURL.path == URL(fileURLWithPath: rawSource).standardizedFileURL.path }) else { throw PluginFailure.unsupportedSource }
                    source = "local:" + selected.key; ref = nil
                } else if ["git", "github"].contains(kind) {
                    let components = rawSource.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    source = components[0]; ref = components.count == 2 ? components[1] : nil
                } else { throw PluginFailure.unsupportedSource }
                let intent = PluginIntent(id: id, marketplace: marketplace, source: source, ref: ref, enabled: enabled)
                try validate(intent)
                report.installations.append(PluginInstallation(intent: intent, scope: "user"))
            } catch {
                report.unmanagedItems.insert(ItemID(provider: .codex, kind: .plugin, path: id))
                report.diagnostics.append(ScanDiagnostic(path: "codex/plugins/" + ClaudeAdapter.encodedName(id), message: "Plugin has no replayable selected user marketplace source or is account/managed. Select its authored marketplace or restore it through the provider."))
            }
        }
        return report
    }
    private func resolvedSource(_ intent: PluginIntent) throws -> String {
        guard intent.source.hasPrefix("local:") else { return intent.source }
        guard let root = localSources[String(intent.source.dropFirst(6))] else { throw PluginFailure.unsupportedSource }
        try LocalPluginSources.validateSelection(root)
        return root.path
    }
    /// Callers requiring a complete inventory must not treat unrecognized entries as absent.
    static func parseClaudeInventory(plugins: Data, marketplaces: Data, localSources: [String: URL] = [:]) throws -> [PluginInstallation] {
        let report = try parseClaudeInventoryReport(plugins: plugins, marketplaces: marketplaces, localSources: localSources)
        guard report.unmanagedItems.isEmpty else { throw PluginFailure.invalidInventory }
        return report.installations
    }
    static func parseClaudeInventoryReport(plugins: Data, marketplaces: Data, localSources: [String: URL] = [:]) throws -> PluginInventoryReport {
        guard let pluginArray = try? JSONDecoder().decode([[String: ConfigurationValue]].self, from: plugins),
              let marketplaceArray = try? JSONDecoder().decode([[String: ConfigurationValue]].self, from: marketplaces) else { throw PluginFailure.invalidInventory }
        var sources: [String: [String: ConfigurationValue]] = [:]
        for marketplace in marketplaceArray {
            guard case .string(let name) = marketplace["name"], !name.isEmpty, sources[name] == nil else { throw PluginFailure.invalidInventory }
            // Current CLI output is flat. Retain the previously accepted nested source form.
            if case .object(let info) = marketplace["source"] { sources[name] = info }
            else { sources[name] = marketplace }
        }
        var report = PluginInventoryReport()
        var userIDs = Set<String>()
        for plugin in pluginArray {
            guard case .string(let id) = plugin["id"], !id.isEmpty, case .string(let scope) = plugin["scope"], ["user", "project", "local", "managed", "session", "synced"].contains(scope) else { throw PluginFailure.invalidInventory }
            guard scope == "user" else { continue }
            guard userIDs.insert(id).inserted else { throw PluginFailure.invalidInventory }
            do {
                let parts = id.split(separator: "@", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, !["skills-dir", "inline", "synced"].contains(parts[1]), case .bool(let enabled) = plugin["enabled"], let info = sources[parts[1]], case .string(let kind) = info["source"] else { throw PluginFailure.unsupportedSource }
                if ["github", "git"].contains(kind) {
                    guard info["path"] == nil || info["path"] == .string(".claude-plugin/marketplace.json"), info["sparsePaths"] == nil || info["sparsePaths"] == .array([]) else { throw PluginFailure.unsupportedSource }
                }
                let source: String
                switch kind {
                case "github": guard case .string(let repo) = info["repo"] else { throw PluginFailure.unsupportedSource }; source = repo
                case "git": guard case .string(let url) = info["url"] else { throw PluginFailure.unsupportedSource }; source = url
                case "directory":
                    guard case .string(let path) = info["path"], let selected = localSources.first(where: { $0.value.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path }) else { throw PluginFailure.unsupportedSource }
                    try LocalPluginSources.validateSelection(selected.value)
                    source = "local:" + selected.key
                default: throw PluginFailure.unsupportedSource
                }
                let ref: String?
                if let value = info["ref"] {
                    guard case .string(let text) = value else { throw PluginFailure.unsupportedPin }
                    ref = text
                } else { ref = nil }
                let intent = PluginIntent(id: id, marketplace: parts[1], source: source, ref: ref, enabled: enabled)
                try validate(intent)
                report.installations.append(PluginInstallation(intent: intent, scope: "user"))
            } catch {
                report.unmanagedItems.insert(ItemID(provider: .claude, kind: .plugin, path: id))
                report.diagnostics.append(ScanDiagnostic(path: "claude/plugins/" + ClaudeAdapter.encodedName(id), message: "Plugin has no replayable user marketplace source or state. Select its authored marketplace or restore it through Claude Code; this item is preserved without inferring deletion."))
            }
        }
        return report
    }
    static func entries(provider: ProviderID, inventory: [PluginInstallation]) throws -> [ItemID: SyncEntry] {
        var entries: [ItemID: SyncEntry] = [:]
        for installation in inventory where installation.scope == "user" {
            try validate(installation.intent)
            let id = ItemID(provider: provider, kind: .plugin, path: installation.intent.id)
            guard entries[id] == nil else { throw PluginFailure.invalidInventory }
            entries[id] = SyncEntry(id: id, relativePath: "\(provider.rawValue)/plugins/\(ClaudeAdapter.encodedName(id.path)).json", content: try PortableConfiguration.encode(installation.intent))
        }
        return entries
    }
}


/// Only explicitly selected authored marketplace roots are scanned. Installation caches are never sources.
struct LocalPluginSources: Sendable {
    let provider: ProviderID
    let sources: [String: URL]
    static func validateSelection(_ root: URL) throws {
        for parts in [root.standardizedFileURL.pathComponents, root.resolvingSymlinksInPath().standardizedFileURL.pathComponents] {
            let marketplaceCache = zip(parts, parts.dropFirst()).contains { $0 == "plugins" && $1 == "marketplaces" }
            guard !parts.contains("cache"), !parts.contains(".trash"), !parts.contains("synced"), !marketplaceCache else { throw PluginFailure.unsupportedSource }
        }
    }
    private var manifestPath: String { provider == .claude ? ".claude-plugin/marketplace.json" : ".agents/plugins/marketplace.json" }
    private func validateCatalog(_ catalog: [String: ConfigurationValue]) throws {
        guard case .string = catalog["name"], case .array(let plugins) = catalog["plugins"] else { throw PluginFailure.unsupportedSource }
        for plugin in plugins {
            guard case .object(let item) = plugin, case .string = item["name"] else { throw PluginFailure.unsupportedSource }
            let path: String
            if provider == .claude, case .string(let value) = item["source"] { path = value }
            else if provider == .codex, case .object(let source) = item["source"], case .string(let value) = source["path"] { path = value }
            else { throw PluginFailure.unsupportedSource }
            guard path.hasPrefix("./") else { throw PluginFailure.unsupportedSource }
            let relative = String(path.dropFirst(2))
            if !relative.isEmpty { try SafeFileStore.validateRelativePaths([relative]) }
        }
    }
    func scan() throws -> ScanResult {
        var result = ScanResult(snapshot: Snapshot())
        try SafeFileStore.validateRelativePaths(Array(sources.keys))
        for (name, root) in sources {
            do {
                try Self.validateSelection(root)
                try SafeFileStore.validateRelativePaths([name])
                guard !name.contains("/") else { throw PluginFailure.unsupportedSource }
                let manifest = root.appendingPathComponent(manifestPath)
                // A selected absent/empty destination is known-empty and can receive a remote authored source.
                if !FileManager.default.fileExists(atPath: root.path), (try? FileManager.default.attributesOfItem(atPath: root.path)) == nil { continue }
                if !FileManager.default.fileExists(atPath: manifest.path) {
                    if try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty { continue }
                    throw PluginFailure.unsupportedSource
                }
                try ProviderFiles.validate(target: manifest, root: root)
                let catalog = try PortableConfiguration.object(Data(contentsOf: manifest))
                try validateCatalog(catalog)
                let scanRoot = ScanRoot(url: root, provider: provider, kind: .localPlugin, relativePrefix: "\(provider.rawValue)/local-plugins/\(name)")
                let scan = try SafeFileStore(roots: [scanRoot]).scan()
                result.diagnostics += scan.diagnostics; result.unavailableScopes.formUnion(scan.unavailableScopes)
                for entry in scan.snapshot.entries.values {
                    let id = ItemID(provider: provider, kind: .localPlugin, path: name + "/" + entry.id.path)
                    let transformed = SyncEntry(id: id, relativePath: entry.relativePath, content: entry.content, isExecutable: entry.isExecutable)
                    result.snapshot.entries[id] = transformed; result.fingerprints[id] = scan.fingerprints[entry.id]
                }
            } catch {
                result.unavailableScopes.insert(ItemScope(provider: provider, kind: .localPlugin))
                result.diagnostics.append(ScanDiagnostic(path: "\(provider.rawValue)/local-plugins/\(name)", message: "Selected local source needs a readable authored marketplace catalog; choose its marketplace root or an empty restoration destination."))
            }
        }
        if !result.unavailableScopes.isEmpty { result.snapshot.entries = [:]; result.fingerprints = [:] }
        return result
    }
    func prepare(desired: Snapshot) throws -> [FileMutation] {
        let selected = desired.entries.filter { $0.key.provider == provider && $0.key.kind == .localPlugin }
        try SafeFileStore.validateRelativePaths(selected.values.map(\.relativePath))
        var current: [ItemID: SyncEntry] = [:]
        for (name, root) in sources {
            try Self.validateSelection(root)
            try SafeFileStore.validateRelativePaths([name])
            guard !name.contains("/") else { throw PluginFailure.unsupportedSource }
            let rootSelection = ScanRoot(url: root, provider: provider, kind: .localPlugin, relativePrefix: "\(provider.rawValue)/local-plugins/\(name)")
            let scan = try SafeFileStore(roots: [rootSelection]).scan()
            guard scan.unavailableScopes.isEmpty else { throw ProviderFailure.unavailableScope }
            for entry in scan.snapshot.entries.values {
                let id = ItemID(provider: provider, kind: .localPlugin, path: name + "/" + entry.id.path)
                current[id] = SyncEntry(id: id, relativePath: entry.relativePath, content: entry.content, isExecutable: entry.isExecutable)
            }
            let desiredSource = selected.filter { $0.key.path.hasPrefix(name + "/") }
            if !desiredSource.isEmpty {
                let manifestID = ItemID(provider: provider, kind: .localPlugin, path: name + "/" + manifestPath)
                guard let manifest = desiredSource[manifestID] else { throw PluginFailure.unsupportedSource }
                try validateCatalog(PortableConfiguration.object(manifest.content))
            }
        }
        var changes: [FileMutation] = []
        for id in Set(current.keys).union(selected.keys) {
            let entry = selected[id]
            try PortableFilePolicy.validate(id.path, provider: provider, kind: .localPlugin)
            let components = id.path.split(separator: "/", maxSplits: 1).map(String.init)
            guard components.count == 2, let root = sources[components[0]], entry == nil || (entry?.id == id && entry?.relativePath == "\(provider.rawValue)/local-plugins/\(id.path)") else { throw PluginFailure.unsupportedSource }
            let target = root.appendingPathComponent(components[1])
            try PortableFilePolicy.validate(target: target, root: root, provider: provider, kind: .localPlugin)
            let oldFingerprint = try SafeFileStore.fingerprint(of: target)
            if oldFingerprint != entry?.digest { changes.append(FileMutation(target: target, relativePath: "\(provider.rawValue)/local-plugins/\(id.path)", expectedFingerprint: oldFingerprint, content: entry?.content, isExecutable: entry?.isExecutable ?? false)) }
        }
        return changes
    }
}
