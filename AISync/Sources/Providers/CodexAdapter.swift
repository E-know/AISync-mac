import Foundation
import TOMLKit

/// Merges selected user sections into the original TOML tree; serialization loses comments and formatting.
struct CodexAdapter: Sendable {
    let paths: ProviderPaths
    var pluginInventory: [PluginInstallation]? = nil
    var localSources: [String: URL] = [:]
    private var files: ProviderFiles { ProviderFiles(provider: .codex, paths: paths) }
    private var configurationURL: URL { paths.codexRoot.appendingPathComponent("config.toml") }
    func observations() throws -> [FileObservation] {
        var result = [FileObservation(url: configurationURL, fingerprint: try SafeFileStore.fingerprint(of: configurationURL))]
        let overrideURL = paths.codexRoot.appendingPathComponent("AGENTS.override.md")
        do { result.append(FileObservation(url: overrideURL, fingerprint: try SafeFileStore.fingerprint(of: overrideURL))) }
        catch { /* The scan reports unavailable overrides; a failed read is not a known absence. */ }
        return result
    }
    func scan() throws -> ScanResult {
        var result = try files.scan()
        do {
            let config = try configuration()
            let servers = try table(config, key: "mcp_servers")
            let fingerprint = try SafeFileStore.fingerprint(of: configurationURL)
            for (name, value) in servers {
                let id = ItemID(provider: .codex, kind: .mcp, path: name)
                do {
                    guard let server = value.table else { throw ProviderFailure.invalidConfiguration }
                    let fields = try Self.configurationFields(server)
                    let definition = try PortableConfiguration.export(fields, provider: .codex, name: name)
                    result.snapshot.entries[id] = SyncEntry(id: id, relativePath: "codex/mcp/\(ClaudeAdapter.encodedName(name)).json", content: try PortableConfiguration.encode(definition))
                    result.fingerprints[id] = fingerprint
                } catch {
                    result.unmanagedItems.insert(id)
                    result.diagnostics.append(ScanDiagnostic(path: "codex/mcp/\(ClaudeAdapter.encodedName(name))", message: error.localizedDescription))
                }
            }
        } catch {
            result.unavailableScopes.insert(ItemScope(provider: .codex, kind: .mcp))
            result.diagnostics.append(ScanDiagnostic(path: configurationURL.path, message: "Cannot parse user TOML configuration; no deletion inferred."))
        }
        if let pluginInventory {
            do { result.snapshot.entries.merge(try PluginInstaller.entries(provider: .codex, inventory: pluginInventory)) { _, new in new } }
            catch { result.unavailableScopes.insert(ItemScope(provider: .codex, kind: .plugin)); result.diagnostics.append(ScanDiagnostic(path: "codex/plugins", message: error.localizedDescription)) }
        } else { result.unavailableScopes.insert(ItemScope(provider: .codex, kind: .plugin)) }
        if !localSources.isEmpty {
            let local = try LocalPluginSources(provider: .codex, sources: localSources).scan()
            result.snapshot.entries.merge(local.snapshot.entries) { _, new in new }
            result.fingerprints.merge(local.fingerprints) { _, new in new }
            result.diagnostics += local.diagnostics; result.unavailableScopes.formUnion(local.unavailableScopes)
        } else { result.unavailableScopes.insert(ItemScope(provider: .codex, kind: .localPlugin)) }
        return result
    }
    func prepare(desired: Snapshot, bindings: LocalBindings, scopes: Set<ItemScope>? = nil) throws -> [FileMutation] {
        func selected(_ kind: ItemKind) -> Bool { scopes == nil || scopes!.contains(ItemScope(provider: .codex, kind: kind)) }
        var changes = try files.prepare(desired: desired, scopes: scopes)
        if selected(.localPlugin) { changes += try LocalPluginSources(provider: .codex, sources: localSources).prepare(desired: desired) }
        guard selected(.mcp) || selected(.plugin) else { return changes }
        let config = try configuration()
        let original = config.convert(to: .toml)
        if selected(.mcp) {
        let servers = try table(config, key: "mcp_servers")
        let wanted = desired.entries.filter { $0.key.provider == .codex && $0.key.kind == .mcp }
        for name in servers.keys where wanted[ItemID(provider: .codex, kind: .mcp, path: name)] == nil {
            if let existing = servers[name]?.table, let fields = try? Self.configurationFields(existing), (try? PortableConfiguration.export(fields, provider: .codex, name: name)) != nil { servers.remove(at: name) }
        }
        for (id, entry) in wanted {
            guard id == entry.id else { throw ProviderFailure.invalidConfiguration }
            let definition: PortableMCP
            do { definition = try JSONDecoder().decode(PortableMCP.self, from: entry.content) } catch { throw ProviderFailure.invalidConfiguration }
            let existing: [String: ConfigurationValue]
            if let value = servers[id.path] {
                guard let table = value.table else { throw ProviderFailure.invalidConfiguration }
                existing = try Self.configurationFields(table)
                _ = try PortableConfiguration.export(existing, provider: .codex, name: id.path)
            } else { existing = [:] }
            let restored = try PortableConfiguration.restore(definition, existing: existing, provider: .codex, bindings: bindings)
            servers[id.path] = try Self.toml(.object(restored))
        }
        if !servers.isEmpty || config["mcp_servers"] != nil { config["mcp_servers"] = servers }
        }
        let desiredPlugins = desired.entries.filter { $0.key.provider == .codex && $0.key.kind == .plugin }
        if selected(.plugin), !desiredPlugins.isEmpty {
            let plugins = try table(config, key: "plugins")
            for (id, entry) in desiredPlugins {
                let intent = try JSONDecoder().decode(PluginIntent.self, from: entry.content)
                guard intent.id == id.path else { throw ProviderFailure.invalidConfiguration }
                try PluginInstaller.validate(intent)
                let plugin: TOMLTable
                if let old = plugins[id.path] { guard let existing = old.table else { throw ProviderFailure.invalidConfiguration }; plugin = existing }
                else { plugin = TOMLTable() }
                plugin["enabled"] = intent.enabled
                plugins[id.path] = plugin
            }
            config["plugins"] = plugins
        }
        let serialized = config.convert(to: .toml)
        if serialized != original {
            try ProviderFiles.validate(target: configurationURL, root: paths.codexRoot)
            changes.append(FileMutation(target: configurationURL, relativePath: "codex/configuration.toml", expectedFingerprint: try SafeFileStore.fingerprint(of: configurationURL), content: Data(serialized.utf8)))
        }
        return changes
    }
    private func configuration() throws -> TOMLTable {
        guard try SafeFileStore.fingerprint(of: configurationURL) != nil else { return TOMLTable() }
        do { return try TOMLTable(string: String(contentsOf: configurationURL, encoding: .utf8)) }
        catch { throw ProviderFailure.invalidConfiguration }
    }
    private func table(_ config: TOMLTable, key: String) throws -> TOMLTable {
        guard let value = config[key] else { return TOMLTable() }
        guard let table = value.table else { throw ProviderFailure.invalidConfiguration }
        return table
    }
    private static func configurationFields(_ table: TOMLTable) throws -> [String: ConfigurationValue] {
        try Dictionary(uniqueKeysWithValues: table.map { key, value in (key, try configurationValue(value)) })
    }
    private static func configurationValue(_ value: TOMLValueConvertible) throws -> ConfigurationValue {
        switch value.type {
        case .string: return .string(value.string!)
        case .int: return .integer(Int64(value.int!))
        case .double: guard value.double!.isFinite else { throw ProviderFailure.invalidConfiguration }; return .number(value.double!)
        case .bool: return .bool(value.bool!)
        case .array: return .array(try value.array!.map(configurationValue))
        case .table: return .object(try configurationFields(value.table!))
        case .date, .time, .dateTime: throw ProviderFailure.invalidConfiguration
        }
    }
    private static func toml(_ value: ConfigurationValue) throws -> TOMLValueConvertible {
        switch value {
        case .string(let value): return value
        case .integer(let value): return value
        case .unsigned(let value): guard value <= UInt64(Int64.max) else { throw ProviderFailure.invalidConfiguration }; return Int64(value)
        case .number(let value): guard value.isFinite else { throw ProviderFailure.invalidConfiguration }; return value
        case .bool(let value): return value
        case .array(let values): return TOMLArray(try values.map(toml))
        case .object(let values): return TOMLTable(try values.mapValues(toml))
        case .null: throw ProviderFailure.invalidConfiguration
        }
    }
}
