import Foundation

struct ClaudeAdapter: Sendable {
    let paths: ProviderPaths
    var pluginInventory: [PluginInstallation]? = nil
    var localSources: [String: URL] = [:]
    private var files: ProviderFiles { ProviderFiles(provider: .claude, paths: paths) }
    private static func hasImport(_ content: Data) -> Bool {
        let source = String(decoding: content, as: UTF8.self)
        let candidates = source.matches(of: #/(?m)(?:^|\s)(@[^\s]+)/#).map { $0.output.1.startIndex }
        guard !candidates.isEmpty else { return false }
        guard let markdown = try? AttributedString(markdown: source, options: .init(appliesSourcePositionAttributes: true)) else { return true }
        var codeRanges: [Range<String.Index>] = []
        for run in markdown.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                guard let position = run.markdownSourcePosition, let range = Range<String.Index>(position, in: source) else { return true }
                var literal = String(source[range])
                // Multiline spans can shift Foundation's later source positions. Keep the whole document conservative.
                guard !literal.contains(where: \.isNewline), source[..<range.lowerBound].last == "`", source[range.upperBound...].first == "`" else { return true }
                if literal.first == " ", literal.last == " ", literal.contains(where: { $0 != " " }) { literal.removeFirst(); literal.removeLast() }
                guard literal == String(markdown[run.range].characters) else { return true }
                codeRanges.append(range)
                continue
            }
            let isCodeBlock = run.presentationIntent?.components.contains {
                if case .codeBlock = $0.kind { return true }
                return false
            } == true
            guard isCodeBlock, run.presentationIntent?.components.count == 1,
                  let position = run.markdownSourcePosition, let range = Range<String.Index>(position, in: source),
                  source[range].hasPrefix("```") || source[range].hasPrefix("~~~") else { continue }
            let lineStart = source[..<range.lowerBound].lastIndex(where: \.isNewline).map { source.index(after: $0) } ?? source.startIndex
            let prefix = source[lineStart..<range.lowerBound]
            // Only top-level fences are established here; nested or indented code stays conservative.
            guard prefix.count <= 3, prefix.allSatisfy({ $0 == " " }) else { continue }
            codeRanges.append(range)
        }
        return candidates.contains { candidate in !codeRanges.contains { $0.contains(candidate) } }
    }
    func observations() throws -> [FileObservation] {
        [FileObservation(url: paths.claudeConfiguration, fingerprint: try SafeFileStore.fingerprint(of: paths.claudeConfiguration))]
    }
    private func configuration() throws -> [String: ConfigurationValue] {
        guard try SafeFileStore.fingerprint(of: paths.claudeConfiguration) != nil else { return [:] }
        return try PortableConfiguration.object(Data(contentsOf: paths.claudeConfiguration))
    }
    func scan() throws -> ScanResult {
        var result = try files.scan()
        do {
            let config = try configuration()
            let servers: [String: ConfigurationValue]
            if case .object(let object) = config["mcpServers"] { servers = object }
            else if config["mcpServers"] == nil { servers = [:] }
            else { throw ProviderFailure.invalidConfiguration }
            let fingerprint = try SafeFileStore.fingerprint(of: paths.claudeConfiguration)
            for (name, value) in servers {
                let id = ItemID(provider: .claude, kind: .mcp, path: name)
                do {
                    guard case .object(let fields) = value else { throw ProviderFailure.invalidConfiguration }
                    let definition = try PortableConfiguration.export(fields, provider: .claude, name: name)
                    let entry = SyncEntry(id: id, relativePath: "claude/mcp/\(Self.encodedName(name)).json", content: try PortableConfiguration.encode(definition))
                    result.snapshot.entries[id] = entry
                    result.fingerprints[id] = fingerprint
                } catch {
                    result.unmanagedItems.insert(id)
                    result.diagnostics.append(ScanDiagnostic(path: "claude/mcp/\(Self.encodedName(name))", message: error.localizedDescription))
                }
            }
        } catch {
            result.unavailableScopes.insert(ItemScope(provider: .claude, kind: .mcp))
            result.diagnostics.append(ScanDiagnostic(path: paths.claudeConfiguration.path, message: "Cannot read user MCP configuration; no deletion inferred."))
        }
        if let pluginInventory {
            do { result.snapshot.entries.merge(try PluginInstaller.entries(provider: .claude, inventory: pluginInventory)) { _, new in new } }
            catch { result.unavailableScopes.insert(ItemScope(provider: .claude, kind: .plugin)); result.diagnostics.append(ScanDiagnostic(path: "claude/plugins", message: error.localizedDescription)) }
        } else { result.unavailableScopes.insert(ItemScope(provider: .claude, kind: .plugin)) }
        if !localSources.isEmpty {
            let local = try LocalPluginSources(provider: .claude, sources: localSources).scan()
            result.snapshot.entries.merge(local.snapshot.entries) { _, new in new }
            result.fingerprints.merge(local.fingerprints) { _, new in new }
            result.diagnostics += local.diagnostics; result.unavailableScopes.formUnion(local.unavailableScopes)
        } else { result.unavailableScopes.insert(ItemScope(provider: .claude, kind: .localPlugin)) }
        if let instruction = result.snapshot.entries.first(where: { $0.key.kind == .instructions }), Self.hasImport(instruction.value.content) {
            result.unavailableScopes.insert(ItemScope(provider: .claude, kind: .instructions))
            result.snapshot.entries.removeValue(forKey: instruction.key); result.fingerprints.removeValue(forKey: instruction.key)
            result.diagnostics.append(ScanDiagnostic(path: "claude/instructions/CLAUDE.md", message: "Instruction imports require explicit dependency selection before portable restoration."))
        }
        return result
    }
    func prepare(desired: Snapshot, bindings: LocalBindings, scopes: Set<ItemScope>? = nil) throws -> [FileMutation] {
        func selected(_ kind: ItemKind) -> Bool { scopes == nil || scopes!.contains(ItemScope(provider: .claude, kind: kind)) }
        if selected(.instructions) {
            guard !desired.entries.values.contains(where: { $0.id.provider == .claude && $0.id.kind == .instructions && Self.hasImport($0.content) }) else { throw ProviderFailure.unavailableScope }
            let instructionScan = try scan()
            if instructionScan.unavailableScopes.contains(ItemScope(provider: .claude, kind: .instructions)) { throw ProviderFailure.unavailableScope }
        }
        var mutations = try files.prepare(desired: desired, scopes: scopes)
        if selected(.localPlugin) { mutations += try LocalPluginSources(provider: .claude, sources: localSources).prepare(desired: desired) }
        guard selected(.mcp) else { return mutations }
        var config = try configuration()
        let oldServers: [String: ConfigurationValue]
        if case .object(let servers) = config["mcpServers"] { oldServers = servers }
        else if config["mcpServers"] == nil { oldServers = [:] }
        else { throw ProviderFailure.invalidConfiguration }
        var merged = oldServers
        let wanted = desired.entries.filter { $0.key.provider == .claude && $0.key.kind == .mcp }
        for (name, value) in oldServers where wanted[ItemID(provider: .claude, kind: .mcp, path: name)] == nil {
            // Unsupported local servers remain unmanaged instead of being deleted by an incomplete scan.
            if case .object(let fields) = value, (try? PortableConfiguration.export(fields, provider: .claude, name: name)) != nil { merged.removeValue(forKey: name) }
        }
        for (id, entry) in wanted {
            guard entry.id == id else { throw ProviderFailure.invalidConfiguration }
            let definition: PortableMCP
            do { definition = try JSONDecoder().decode(PortableMCP.self, from: entry.content) }
            catch { throw ProviderFailure.invalidConfiguration }
            let existing: [String: ConfigurationValue]
            if let value = oldServers[id.path] {
                guard case .object(let values) = value else { throw ProviderFailure.invalidConfiguration }
                _ = try PortableConfiguration.export(values, provider: .claude, name: id.path)
                existing = values
            } else { existing = [:] }
            merged[id.path] = .object(try PortableConfiguration.restore(definition, existing: existing, provider: .claude, bindings: bindings))
        }
        if merged != oldServers {
            config["mcpServers"] = .object(merged)
            try ProviderFiles.validate(target: paths.claudeConfiguration, root: paths.claudeConfiguration.deletingLastPathComponent())
            mutations.append(FileMutation(target: paths.claudeConfiguration, relativePath: "claude/configuration.json", expectedFingerprint: try SafeFileStore.fingerprint(of: paths.claudeConfiguration), content: try PortableConfiguration.encode(config)))
        }
        return mutations
    }
    static func encodedName(_ name: String) -> String { name.utf8.map { String(format: "%02x", $0) }.joined() }
}
