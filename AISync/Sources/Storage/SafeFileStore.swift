import Foundation

struct SafeFileStore {
    enum Failure: Error, LocalizedError {
        case invalidPath(String), collision(String), unsafeLink(String), unapprovedSkillLink(String), reservedSkillTarget(String), unsupportedFile(String)
        var errorDescription: String? {
            switch self {
            case .invalidPath(let path): "Unsafe relative path: \(path)"
            case .collision(let path): "Case, Unicode, or file/directory path collision: \(path)"
            case .unsafeLink(let path): "Symbolic link escapes the selected root or forms a cycle: \(path)"
            case .unapprovedSkillLink(let path): "Skill link points outside selected folders: \(path). Review and allow its shared folder in Settings."
            case .reservedSkillTarget(let path): "Skill path points to provider instructions or configuration: \(path). Remove this skill link or choose a dedicated skill folder; use the provider settings category for this file."
            case .unsupportedFile(let path): "Only readable regular files and directories are supported: \(path)"
            }
        }
    }
    let roots: [ScanRoot]
    let stagingDirectory: URL
    init(roots: [ScanRoot] = [], stagingDirectory: URL? = nil) {
        self.roots = roots
        self.stagingDirectory = stagingDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("AISync-Staging", isDirectory: true)
    }
    func scan() throws -> ScanResult { try scan(roots: roots.map(\.url)) }

    func scan(roots urls: [URL]) throws -> ScanResult {
        var result = ScanResult(snapshot: Snapshot())
        var portablePaths: [String] = []
        var seenRoots: [String: Set<URL>] = [:]
        let manager = FileManager.default
        for url in urls {
            let selection = roots.first { $0.url.standardizedFileURL == url.standardizedFileURL }
                ?? ScanRoot(url: url, provider: .codex, kind: .skill, relativePrefix: "codex/skills/\(url.lastPathComponent)")
            let scope = ItemScope(provider: selection.provider, kind: selection.kind)
            do {
                try Self.validateRelativePaths([selection.relativePrefix])
                let root = try SourceBinding.resolve(url)
                let extraRoots = selection.kind == .skill ? selection.additionalAllowedRoots : []
                let allowedRoots = try ([url] + extraRoots).map { try SourceBinding.resolve($0) }
                let reservedTargets = try Set(selection.reservedTargets.map { try SourceBinding.resolve($0).path.precomposedStringWithCanonicalMapping.lowercased() })
                if selection.kind == .skill {
                    for (logical, resolved) in zip([url] + extraRoots, allowedRoots) {
                        result.sourceBindings = (result.sourceBindings ?? []) + [SourceBinding(logical: logical, resolved: resolved)]
                    }
                    for extra in extraRoots {
                        let target = try SourceBinding.resolve(extra)
                        guard try ProtectedFiles.attributes(target)?[.type] as? FileAttributeType == .typeDirectory, manager.isReadableFile(atPath: target.path) else { throw Failure.unsupportedFile(extra.path) }
                    }
                }
                // lstat-style attributes distinguish a broken link from an absent selected path.
                do { _ = try manager.attributesOfItem(atPath: url.path) }
                catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) { continue }
                guard seenRoots[selection.relativePrefix, default: []].insert(root).inserted else { continue }
                func visit(_ current: URL, relative: String, ancestors: Set<String>) throws {
                    if PortableFilePolicy.excludes(relative.isEmpty ? current.lastPathComponent : relative, provider: selection.provider, kind: selection.kind) {
                        result.diagnostics.append(ScanDiagnostic(path: current.path, message: "Excluded local-only path")); return
                    }
                    let canonical = try SourceBinding.resolve(current)
                    if selection.kind == .skill, reservedTargets.contains(canonical.path.precomposedStringWithCanonicalMapping.lowercased()) {
                        throw Failure.reservedSkillTarget(current.path)
                    }
                    guard !ancestors.contains(canonical.path) else { throw Failure.unsafeLink(current.path) }
                    if selection.kind == .skill, try ProtectedFiles.attributes(current)?[.type] as? FileAttributeType == .typeSymbolicLink {
                        result.sourceBindings = (result.sourceBindings ?? []) + [SourceBinding(logical: current, resolved: canonical)]
                    }
                    guard let containingRoot = allowedRoots.filter({ canonical.path == $0.path || canonical.path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else {
                        throw selection.kind == .skill ? Failure.unapprovedSkillLink(current.path) : Failure.unsafeLink(current.path)
                    }
                    let canonicalRelative = canonical.path == containingRoot.path ? canonical.lastPathComponent : String(canonical.path.dropFirst(containingRoot.path.count + 1))
                    let attributes = try manager.attributesOfItem(atPath: canonical.path)
                    let type = attributes[.type] as? FileAttributeType
                    if type == .typeDirectory {
                        guard manager.isReadableFile(atPath: canonical.path) else { throw Failure.unsupportedFile(current.path) }
                        if PortableFilePolicy.excludes(canonicalRelative, provider: selection.provider, kind: selection.kind) {
                            result.diagnostics.append(ScanDiagnostic(path: current.path, message: "Managed, cached, or excluded directory")); return
                        }
                        if selection.kind == .skill && manager.fileExists(atPath: canonical.appendingPathComponent(".claude-plugin/plugin.json").path) {
                            result.diagnostics.append(ScanDiagnostic(path: current.path, message: "Plugin package; select its source as a plugin")); return
                        }
                        var nextAncestors = ancestors; nextAncestors.insert(canonical.path)
                        let children = try manager.contentsOfDirectory(at: canonical, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
                        for child in children {
                            let childRelative = relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent
                            if selection.kind == .skill, result.isUnavailable(ItemID(provider: selection.provider, kind: .skill, path: childRelative)) { continue }
                            do { try visit(current.appendingPathComponent(child.lastPathComponent), relative: childRelative, ancestors: nextAncestors) }
                            catch {
                                guard selection.kind == .skill, relative.isEmpty else { throw error }
                                if case Failure.collision = error { throw error }
                                let id = ItemID(provider: selection.provider, kind: .skill, path: childRelative)
                                result.unavailableSkills = (result.unavailableSkills ?? []).union([id])
                                result.diagnostics.append(ScanDiagnostic(path: current.appendingPathComponent(child.lastPathComponent).path, message: error.localizedDescription))
                            }
                        }
                    } else if type == .typeRegular {
                        if PortableFilePolicy.excludes(canonicalRelative, provider: selection.provider, kind: selection.kind) {
                            result.diagnostics.append(ScanDiagnostic(path: current.path, message: "Excluded local-only file")); return
                        }
                        guard manager.isReadableFile(atPath: canonical.path) else { throw Failure.unsupportedFile(current.path) }
                        let itemPath = relative.isEmpty ? current.lastPathComponent : relative
                        let portablePath = selection.relativePrefix + "/" + itemPath
                        let id = ItemID(provider: selection.provider, kind: selection.kind, path: itemPath)
                        let content = try Data(contentsOf: canonical)
                        let executable = ((attributes[.posixPermissions] as? Int ?? 0) & 0o111) != 0
                        let entry = SyncEntry(id: id, relativePath: portablePath, content: content, isExecutable: executable)
                        if let existing = result.snapshot.entries[id] {
                            guard selection.kind == .skill, result.fileTargets?[id] == canonical, existing == entry else { throw Failure.collision(portablePath) }
                            return
                        }
                        try Self.validateRelativePaths(portablePaths + [portablePath])
                        result.snapshot.entries[id] = entry; result.fingerprints[id] = entry.digest
                        if selection.kind == .skill {
                            if result.fileTargets == nil { result.fileTargets = [:] }
                            result.fileTargets?[id] = canonical
                        }
                        portablePaths.append(portablePath)
                    } else { throw Failure.unsupportedFile(current.path) }
                }
                try visit(url, relative: "", ancestors: [])
            } catch {
                result.unavailableScopes.insert(scope)
                result.diagnostics.append(ScanDiagnostic(path: url.path, message: error.localizedDescription))
            }
        }
        // A partial scan must never look like a deletion of the unreadable items.
        result.snapshot.entries = result.snapshot.entries.filter { !result.isUnavailable($0.key) }
        result.fingerprints = result.fingerprints.filter { result.snapshot.entries[$0.key] != nil }
        result.fileTargets = result.fileTargets?.filter { result.snapshot.entries[$0.key] != nil }
        return result
    }

    func stage(_ changes: [FileMutation]) throws -> URL {
        try Self.validateRelativePaths(changes.map(\.relativePath))
        let manager = FileManager.default
        try manager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            for change in changes {
                guard let content = change.content else { continue }
                let target = stage.appendingPathComponent(change.relativePath)
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try content.write(to: target, options: .atomic)
                try manager.setAttributes([.posixPermissions: change.isExecutable ? 0o700 : 0o600], ofItemAtPath: target.path)
            }
            return stage
        } catch { try? manager.removeItem(at: stage); throw error }
    }

    static func validateRelativePaths(_ paths: [String]) throws {
        var normalized: Set<String> = []
        for path in paths {
            let components = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }), components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw Failure.invalidPath(path) }
            let key = path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            guard normalized.insert(key).inserted else { throw Failure.collision(path) }
        }
        for path in normalized {
            var components = path.split(separator: "/")
            while components.count > 1 {
                components.removeLast()
                if normalized.contains(components.joined(separator: "/")) { throw Failure.collision(path) }
            }
        }
    }

    static func fingerprint(of url: URL) throws -> String? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Failure.unsupportedFile(url.path) }
        let mode = (attributes[.posixPermissions] as? Int ?? 0) & 0o111 != 0
        return SyncEntry.fingerprint(content: try Data(contentsOf: url), isExecutable: mode)
    }
}

/// Shared by outgoing scans, manifests, and incoming destinations, including resolved aliases.
enum PortableFilePolicy {
    static func excludes(_ path: String, provider: ProviderID, kind: ItemKind) -> Bool {
        guard kind == .skill || kind == .localPlugin else { return false }
        return path.split(separator: "/").contains { component in
            let name = String(component).precomposedStringWithCanonicalMapping.lowercased()
            return [".git", ".trash", ".system", ".ds_store", "cache", "node_modules", "auth.json", ".credentials.json", ".env"].contains(name)
                || name.hasPrefix(".env.") || (provider == .claude && name == "synced")
                || (kind == .skill && name == ".claude-plugin")
        }
    }
    static func validate(_ path: String, provider: ProviderID, kind: ItemKind) throws {
        try SafeFileStore.validateRelativePaths([path])
        guard !excludes(path, provider: provider, kind: kind) else { throw SafeFileStore.Failure.invalidPath(path) }
    }
    static func validate(target: URL, root: URL, provider: ProviderID, kind: ItemKind) throws {
        try ProviderFiles.validate(target: target, root: root)
        let canonicalRoot = resolvedDestination(root).path
        let canonical = resolvedDestination(target).path
        guard canonical.hasPrefix(canonicalRoot + "/") else { throw ProviderFailure.unsafeDestination }
        try validate(String(canonical.dropFirst(canonicalRoot.count + 1)), provider: provider, kind: kind)
    }
    private static func resolvedDestination(_ url: URL) -> URL {
        // Foundation may leave ancestor links unresolved when the final file does not exist.
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while (try? FileManager.default.attributesOfItem(atPath: existing.path)) == nil, existing.path != "/" {
            missing.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
        return missing.reversed().reduce(existing.resolvingSymlinksInPath().standardizedFileURL) { $0.appendingPathComponent($1) }
    }
}
