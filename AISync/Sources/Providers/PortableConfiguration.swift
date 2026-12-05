import Foundation

struct FileObservation: Codable, Equatable, Sendable {
    let url: URL
    let fingerprint: String?
}

/// Values are local inputs written to the provider's own configuration, never uploaded.
struct LocalBindings: Sendable {
    var values: [String: ConfigurationValue] = [:]
}

indirect enum ConfigurationValue: Codable, Equatable, Sendable {
    case string(String), integer(Int64), unsigned(UInt64), number(Double), bool(Bool), array([ConfigurationValue]), object([String: ConfigurationValue]), null
    static func binding(_ name: String) -> Self { .object(["$binding": .string(name)]) }
    var bindingName: String? {
        guard case .object(let object) = self, object.count == 1, case .string(let name) = object["$binding"] else { return nil }
        return name
    }
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let item = try? value.decode(Bool.self) { self = .bool(item) }
        else if let item = try? value.decode(String.self) { self = .string(item) }
        else if let item = try? value.decode(Int64.self) { self = .integer(item) }
        else if let item = try? value.decode(UInt64.self) { self = .unsigned(item) }
        else if let item = try? value.decode(Double.self) { self = .number(item) }
        else if let item = try? value.decode([String: Self].self) { self = .object(item) }
        else { self = .array(try value.decode([Self].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .string(let item): try value.encode(item)
        case .integer(let item): try value.encode(item)
        case .unsigned(let item): try value.encode(item)
        case .number(let item): try value.encode(item)
        case .bool(let item): try value.encode(item)
        case .array(let item): try value.encode(item)
        case .object(let item): try value.encode(item)
        case .null: try value.encodeNil()
        }
    }
}

struct PortableMCP: Codable, Equatable, Sendable {
    var fields: [String: ConfigurationValue]
    var bindingNames: [String] {
        func names(_ value: ConfigurationValue) -> [String] {
            if let name = value.bindingName { return [name] }
            switch value {
            case .object(let object): return object.values.flatMap(names)
            case .array(let array): return array.flatMap(names)
            default: return []
            }
        }
        return fields.values.flatMap(names).sorted()
    }
}

enum ProviderFailure: Error, LocalizedError {
    case invalidConfiguration, unknownMCPFields([String]), missingBinding(String), unsafeDestination, unavailableScope, sharedSkillWrite(String), aliasedSkillDeletion(String), ambiguousSkillDestination(String), hardLinkedSkill(String)
    var errorDescription: String? {
        switch self {
        case .invalidConfiguration: "Provider configuration is malformed or contains unsupported value types."
        case .unknownMCPFields(let fields): "Unsupported MCP fields block complete restoration: \(fields.sorted().joined(separator: ", "))"
        case .missingBinding(let name): "Local input required for binding: \(name)"
        case .unsafeDestination: "Destination escapes the selected root or uses a symbolic link."
        case .unavailableScope: "A provider scope is unavailable; restoration is blocked."
        case .sharedSkillWrite(let items): "These multiple skill aliases share one original but have different final contents or permissions: \(items). Select matching outcomes for every affected item, or defer all of them."
        case .aliasedSkillDeletion(let path): "Cannot delete \(path) through a file alias. Remove the alias manually before reviewing the deletion again."
        case .ambiguousSkillDestination(let path): "More than one local skill folder can receive \(path). Choose a single source folder before adding this file."
        case .hardLinkedSkill(let path): "Cannot replace hard-linked skill file \(path). Use independent files or symbolic links before reviewing again."
        }
    }
}

enum PortableConfiguration {
    static let claudeFields: Set<String> = ["type", "command", "args", "env", "url", "headers", "oauth"]
    static let codexFields: Set<String> = ["command", "args", "env", "env_vars", "cwd", "url", "http_headers", "env_http_headers", "bearer_token_env_var", "oauth", "enabled", "required", "startup_timeout_sec", "startup_timeout_ms", "tool_timeout_sec", "enabled_tools", "disabled_tools", "scopes"]
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    static func object(_ bytes: Data) throws -> [String: ConfigurationValue] {
        do { return try JSONDecoder().decode([String: ConfigurationValue].self, from: bytes) }
        catch { throw ProviderFailure.invalidConfiguration }
    }
    static func allowed(_ provider: ProviderID) -> Set<String> { provider == .claude ? claudeFields : codexFields }
    static func export(_ fields: [String: ConfigurationValue], provider: ProviderID, name: String) throws -> PortableMCP {
        let unknown = Set(fields.keys).subtracting(allowed(provider))
        guard unknown.isEmpty else { throw ProviderFailure.unknownMCPFields(Array(unknown)) }
        try validateFieldShapes(fields, allowBindings: false)
        // This conservative pattern filter is a preview aid, not a proof that arbitrary strings contain no secrets.
        func sensitive(_ text: String) -> Bool {
            text.range(of: #"(?i)(token|secret|password|passwd|authorization|api[_-]?key|credential|bearer|\$\{[^}]*:-|/Users/|/home/)"#, options: .regularExpression) != nil
        }
        func portable(_ value: ConfigurationValue, path: [String], forceBinding: Bool = false) -> ConfigurationValue {
            if forceBinding { return .binding(bindingName(provider: provider, server: name, path: path)) }
            if path.first == "oauth" {
                switch value {
                case .object, .array: break
                default: return .binding(bindingName(provider: provider, server: name, path: path))
                }
            }
            switch value {
            case .object(let object): return .object(object.mapValuesWithKeys { key, item in portable(item, path: path + [key]) })
            case .array(let values):
                return .array(values.enumerated().map { index, item in
                    var previousIsSensitiveFlag = false
                    if path == ["args"], index > 0, case .string(let previous) = values[index - 1] { previousIsSensitiveFlag = previous.hasPrefix("-") && sensitive(previous) }
                    return portable(item, path: path + [String(index)], forceBinding: previousIsSensitiveFlag)
                })
            case .string(let text):
                let field = path.first ?? ""
                if field == "args", text.range(of: #"^--?(token|api[-_]?key|password|secret|authorization|bearer)$"#, options: [.regularExpression, .caseInsensitive]) != nil { return value }
                if ["env", "headers", "http_headers", "oauth", "cwd"].contains(field) { return .binding(bindingName(provider: provider, server: name, path: path)) }
                if field == "url" {
                    guard !sensitive(text), let url = URLComponents(string: text), ["https", "http", "ws", "wss"].contains(url.scheme), url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return .binding(bindingName(provider: provider, server: name, path: path)) }
                    return value
                }
                if sensitive(text) || text.hasPrefix("/") || text.hasPrefix("~") { return .binding(bindingName(provider: provider, server: name, path: path)) }
                return value
            default: return value
            }
        }
        return PortableMCP(fields: fields.mapValuesWithKeys { key, value in portable(value, path: [key]) })
    }
    private static func validateFieldShapes(_ fields: [String: ConfigurationValue], allowBindings: Bool) throws {
        func string(_ value: ConfigurationValue) -> Bool {
            if allowBindings && value.bindingName != nil { return true }
            if case .string = value { return true }
            return false
        }
        for (key, value) in fields {
            if allowBindings && value.bindingName != nil { continue }
            switch key {
            case "command", "cwd", "url", "bearer_token_env_var", "type":
                guard string(value) else { throw ProviderFailure.invalidConfiguration }
            case "args", "env_vars", "enabled_tools", "disabled_tools", "scopes":
                guard case .array(let values) = value, values.allSatisfy(string) else { throw ProviderFailure.invalidConfiguration }
            case "env", "headers", "http_headers", "env_http_headers":
                guard case .object(let values) = value, values.values.allSatisfy(string) else { throw ProviderFailure.invalidConfiguration }
            case "oauth":
                guard case .object = value else { throw ProviderFailure.invalidConfiguration }
            case "enabled", "required":
                guard case .bool = value else { throw ProviderFailure.invalidConfiguration }
            default: break
            }
        }
    }
    static func bindingName(provider: ProviderID, server: String, path: [String]) -> String {
        // Length-prefix components avoid collisions between literal dots/slashes and nested paths.
        ([provider.rawValue, server] + path).map { "\($0.utf8.count):\($0)" }.joined(separator: "/")
    }
    static func restore(_ definition: PortableMCP, existing: [String: ConfigurationValue], provider: ProviderID, bindings: LocalBindings) throws -> [String: ConfigurationValue] {
        let unknown = Set(definition.fields.keys).subtracting(allowed(provider))
        guard unknown.isEmpty else { throw ProviderFailure.unknownMCPFields(Array(unknown)) }
        try validateFieldShapes(definition.fields, allowBindings: true)
        let localUnknown = Set(existing.keys).subtracting(allowed(provider))
        guard localUnknown.isEmpty else { throw ProviderFailure.unknownMCPFields(Array(localUnknown)) }
        if let previousType = existing["type"], let nextType = definition.fields["type"], previousType != nextType { throw ProviderFailure.invalidConfiguration }
        if !existing.isEmpty, (existing["command"] != nil) != (definition.fields["command"] != nil), existing["url"] != nil || definition.fields["url"] != nil { throw ProviderFailure.invalidConfiguration }
        func resolve(_ value: ConfigurationValue, local: ConfigurationValue?) throws -> ConfigurationValue {
            if let name = value.bindingName {
                if let local { return local }
                guard let input = bindings.values[name], input.bindingName == nil else { throw ProviderFailure.missingBinding(name) }
                return input
            }
            switch value {
            case .object(let values):
                let old: [String: ConfigurationValue]; if case .object(let object) = local { old = object } else { old = [:] }
                var merged = old
                for (key, item) in values { merged[key] = try resolve(item, local: old[key]) }
                return .object(merged)
            case .array(let values):
                let old: [ConfigurationValue]; if case .array(let array) = local { old = array } else { old = [] }
                // A changed/reordered public argument layout invalidates positional credential reuse.
                let sameLayout = old.count == values.count && values.enumerated().allSatisfy { index, item in item.bindingName != nil || item == old[index] }
                return .array(try values.enumerated().map { try resolve($0.element, local: sameLayout ? old[$0.offset] : nil) })
            default: return value
            }
        }
        // Removed public fields disappear; local credential containers remain available on this machine.
        let localCredentialFields: Set<String> = ["env", "headers", "http_headers", "oauth", "env_vars", "env_http_headers", "bearer_token_env_var"]
        var result = existing.filter { localCredentialFields.contains($0.key) }
        for (key, value) in definition.fields { result[key] = try resolve(value, local: existing[key]) }
        return result
    }
}

private extension Dictionary where Key == String {
    func mapValuesWithKeys<T>(_ transform: (String, Value) throws -> T) rethrows -> [String: T] {
        try Dictionary<String, T>(uniqueKeysWithValues: map { (key, value) in (key, try transform(key, value)) })
    }
}

/// Maps only instruction and skill entries. MCP/plugin manifests are interpreted by adapters.
struct ProviderFiles {
    let provider: ProviderID
    let paths: ProviderPaths
    var roots: [ScanRoot] { paths.fileRoots.filter { $0.provider == provider } }
    func scan() throws -> ScanResult {
        do { try validateInstructionFiles(in: roots) }
        catch {
            var result = try SafeFileStore(roots: roots.filter { $0.kind != .instructions }).scan()
            result.unavailableScopes.insert(ItemScope(provider: provider, kind: .instructions))
            result.diagnostics.append(ScanDiagnostic(path: "\(provider.rawValue)/instructions", message: error.localizedDescription))
            return result
        }
        return try SafeFileStore(roots: roots).scan()
    }
    private func validateInstructionFiles(in roots: [ScanRoot]) throws {
        let root = paths.instructionFile(for: provider).deletingLastPathComponent()
        for source in roots where source.kind == .instructions {
            try Self.validate(target: source.url, root: root)
            if let attributes = try ProtectedFiles.attributes(source.url), attributes[.type] as? FileAttributeType != .typeRegular { throw SafeFileStore.Failure.unsupportedFile(source.url.path) }
        }
    }
    func prepare(desired: Snapshot, scopes: Set<ItemScope>? = nil) throws -> [FileMutation] {
        let selectedRoots = roots.filter { scopes == nil || scopes!.contains(ItemScope(provider: provider, kind: $0.kind)) }
        try validateInstructionFiles(in: selectedRoots)
        let current = try SafeFileStore(roots: selectedRoots).scan()
        guard !current.hasUnavailableItems else { throw ProviderFailure.unavailableScope }
        let selected = desired.entries.filter { $0.key.provider == provider && [.instructions, .skill].contains($0.key.kind) && (scopes == nil || scopes!.contains(ItemScope(provider: provider, kind: $0.key.kind))) }
        try SafeFileStore.validateRelativePaths(selected.values.map(\.relativePath))
        var mutations: [FileMutation] = []
        let ids = Set(current.snapshot.entries.keys).union(selected.keys)
        for id in ids.sorted(by: { $0.path < $1.path }) {
            let entry = selected[id]
            if entry == current.snapshot.entries[id] { continue }
            try PortableFilePolicy.validate(id.path, provider: provider, kind: id.kind)
            let target: URL; let root: URL
            var bindings: [SourceBinding]?
            if id.kind == .instructions {
                guard let file = paths.instructionFiles(for: provider).first(where: { $0.lastPathComponent == id.path }) else { throw ProviderFailure.unsafeDestination }
                target = file; root = target.deletingLastPathComponent()
            } else {
                // Existing files retain their scanned destination; new assets require one skill directory.
                let skillName = String(id.path.split(separator: "/")[0])
                let candidates = try roots.filter {
                    guard $0.kind == .skill else { return false }
                    if let existing = current.fileTargets?[id] { return try SourceBinding.resolve($0.url.appendingPathComponent(id.path)) == existing }
                    return FileManager.default.fileExists(atPath: $0.url.appendingPathComponent(skillName).path)
                }
                if current.fileTargets?[id] == nil {
                    let destinations = try Set(candidates.map { try SourceBinding.resolve($0.url.appendingPathComponent(skillName)) })
                    guard destinations.count <= 1 else { throw ProviderFailure.ambiguousSkillDestination(id.path) }
                }
                root = candidates.first?.url ?? paths.skillsRoot(for: provider)
                let logical = root.appendingPathComponent(id.path)
                if entry == nil, try ProtectedFiles.attributes(logical)?[.type] as? FileAttributeType == .typeSymbolicLink { throw ProviderFailure.aliasedSkillDeletion(id.path) }
                target = try SourceBinding.resolve(logical)
                let reserved = try paths.reservedSkillTargets.map { try SourceBinding.resolve($0).path.precomposedStringWithCanonicalMapping.lowercased() }
                guard !reserved.contains(target.path.precomposedStringWithCanonicalMapping.lowercased()) else { throw SafeFileStore.Failure.reservedSkillTarget(logical.path) }
                let allowed = try (paths.skillRoots(for: provider) + paths.sharedSkillRoots(for: provider)).map { try SourceBinding.resolve($0) }
                guard let containing = allowed.filter({ target.path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else { throw ProviderFailure.unsafeDestination }
                try PortableFilePolicy.validate(target: target, root: containing, provider: provider, kind: id.kind)
                bindings = (current.sourceBindings ?? []) + [SourceBinding(logical: logical, resolved: target)]
            }
            if id.kind == .instructions { try PortableFilePolicy.validate(target: target, root: root, provider: provider, kind: id.kind) }
            let relative = "\(provider.rawValue)/\(id.kind == .instructions ? "instructions" : "skills")/\(id.path)"
            guard entry == nil || entry?.relativePath == relative else { throw ProviderFailure.unsafeDestination }
            mutations.append(FileMutation(target: target, relativePath: relative, expectedFingerprint: try SafeFileStore.fingerprint(of: target), content: entry?.content, isExecutable: entry?.isExecutable ?? false, sourceBindings: bindings, relatedItems: id.kind == .skill ? [id] : nil))
        }
        return try Self.coalesceSkillMutations(mutations, desired: desired, paths: paths, scopes: scopes)
    }
    static func coalesceSkillMutations(_ mutations: [FileMutation], desired: Snapshot, paths: ProviderPaths, scopes: Set<ItemScope>? = nil) throws -> [FileMutation] {
        let skills = mutations.filter { $0.relatedItems?.contains(where: { $0.kind == .skill }) == true }
        guard !skills.isEmpty else { return mutations }
        let roots = paths.fileRoots.filter { $0.kind == .skill }
        let scan = try SafeFileStore(roots: roots).scan()
        guard !scan.hasUnavailableItems else { throw ProviderFailure.unavailableScope }
        var result = mutations.filter { $0.relatedItems?.contains(where: { $0.kind == .skill }) != true }
        let knownTargets = Set((scan.fileTargets ?? [:]).values).union(skills.map(\.target))
        func folded(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
        let reservedBindings = try paths.reservedSkillTargets.map { SourceBinding(logical: $0, resolved: try SourceBinding.resolve($0)) }
        let reserved = Set(reservedBindings.map { folded($0.resolved.path) })
        for group in Dictionary(grouping: skills, by: \.target).values {
            let mutation = group.sorted { $0.relativePath < $1.relativePath }[0]
            guard !reserved.contains(folded(mutation.target.path)) else { throw SafeFileStore.Failure.reservedSkillTarget(mutation.relativePath) }
            // Ambiguous filesystem spellings and hard links cannot be represented by one atomic replacement.
            guard !knownTargets.contains(where: { $0 != mutation.target && folded($0.path) == folded(mutation.target.path) }) else { throw ProviderFailure.unsafeDestination }
            guard ((try ProtectedFiles.attributes(mutation.target)?[.referenceCount] as? NSNumber)?.intValue ?? 1) <= 1 else { throw ProviderFailure.hardLinkedSkill(mutation.relativePath) }
            guard group.allSatisfy({ $0.content == mutation.content && ($0.content == nil || $0.isExecutable == mutation.isExecutable) && $0.expectedFingerprint == mutation.expectedFingerprint }) else { throw ProviderFailure.sharedSkillWrite(group.map(\.relativePath).sorted().joined(separator: ", ")) }
            var ids = Set((scan.fileTargets ?? [:]).filter { $0.value == mutation.target }.map(\.key))
            ids.formUnion(group.flatMap { $0.relatedItems ?? [] })
            var bindings = Set((scan.sourceBindings ?? []) + group.flatMap { $0.sourceBindings ?? [] } + reservedBindings)
            // Include absent assets reached through directory aliases, not just files already scanned.
            for root in roots {
                for binding in scan.sourceBindings ?? [] where binding.logical.path == root.url.path || binding.logical.path.hasPrefix(root.url.path + "/") {
                    guard try ProtectedFiles.attributes(binding.resolved)?[.type] as? FileAttributeType == .typeDirectory else { continue }
                    if folded(mutation.target.path).hasPrefix(folded(binding.resolved.path) + "/"), !mutation.target.path.hasPrefix(binding.resolved.path + "/") { throw ProviderFailure.unsafeDestination }
                    guard mutation.target.path.hasPrefix(binding.resolved.path + "/") else { continue }
                    let suffix = String(mutation.target.path.dropFirst(binding.resolved.path.count + 1))
                    let logical = binding.logical.appendingPathComponent(suffix)
                    let relative = String(logical.path.dropFirst(root.url.path.count + 1))
                    guard !PortableFilePolicy.excludes(relative, provider: root.provider, kind: .skill), try SourceBinding.resolve(logical) == mutation.target else { continue }
                    let allowed = try ([root.url] + root.additionalAllowedRoots).map { try SourceBinding.resolve($0) }
                    guard let containing = allowed.filter({ mutation.target.path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }),
                          !PortableFilePolicy.excludes(String(mutation.target.path.dropFirst(containing.path.count + 1)), provider: root.provider, kind: .skill) else { continue }
                    ids.insert(ItemID(provider: root.provider, kind: .skill, path: relative))
                    bindings.insert(SourceBinding(logical: logical, resolved: mutation.target))
                }
            }
            let orderedIDs = ids.sorted { ($0.provider.rawValue, $0.path) < ($1.provider.rawValue, $1.path) }
            for id in orderedIDs {
                let entry = scopes == nil || scopes!.contains(ItemScope(provider: id.provider, kind: .skill)) ? desired.entries[id] : scan.snapshot.entries[id]
                guard entry?.content == mutation.content, entry == nil || entry?.isExecutable == mutation.isExecutable else {
                    throw ProviderFailure.sharedSkillWrite(orderedIDs.map { "\($0.provider.rawValue)/skills/\($0.path)" }.joined(separator: ", "))
                }
            }
            try SourceBinding.validate(Array(bindings))
            result.append(FileMutation(target: mutation.target, relativePath: mutation.relativePath, expectedFingerprint: mutation.expectedFingerprint, content: mutation.content, isExecutable: mutation.isExecutable, sourceBindings: bindings.sorted { ($0.logical.absoluteString, $0.resolved.absoluteString) < ($1.logical.absoluteString, $1.resolved.absoluteString) }, relatedItems: orderedIDs))
        }
        return result.sorted { $0.relativePath < $1.relativePath }
    }
    static func validate(target: URL, root: URL) throws {
        let canonicalRoot = try SourceBinding.resolve(root).path
        let canonical = try SourceBinding.resolve(target).path
        guard canonical.hasPrefix(canonicalRoot + "/") else { throw ProviderFailure.unsafeDestination }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: target.path), attributes[.type] as? FileAttributeType == .typeSymbolicLink { throw ProviderFailure.unsafeDestination }
    }
}
