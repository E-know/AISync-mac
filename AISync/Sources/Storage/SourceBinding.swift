import Foundation

/// Keeps an approved logical source attached to the destination reviewed by the user.
struct SourceBinding: Codable, Hashable, Sendable {
    let logical: URL
    let resolved: URL

    static func resolve(_ url: URL) throws -> URL {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains(".."), !url.path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw SafeFileStore.Failure.invalidPath(url.path) }
        var pending = Array(url.pathComponents.dropFirst())
        var resolved = URL(fileURLWithPath: "/", isDirectory: true)
        var links = 0
        while !pending.isEmpty {
            let component = pending.removeFirst()
            if component == "." { continue }
            if component == ".." { resolved.deleteLastPathComponent(); continue }
            let candidate = resolved.appendingPathComponent(component, isDirectory: false)
            let attributes = try ProtectedFiles.attributes(candidate)
            if attributes?[.type] as? FileAttributeType == .typeSymbolicLink {
                links += 1
                guard links <= 40 else { throw SafeFileStore.Failure.unsafeLink(candidate.path) }
                let destination = try FileManager.default.destinationOfSymbolicLink(atPath: candidate.path)
                if destination.hasPrefix("/") { resolved = URL(fileURLWithPath: "/", isDirectory: true) }
                pending = destination.split(separator: "/").map(String.init) + pending
            } else {
                if !pending.isEmpty, let type = attributes?[.type] as? FileAttributeType, type != .typeDirectory { throw SafeFileStore.Failure.unsupportedFile(candidate.path) }
                resolved = candidate
            }
        }
        // Components and links are already resolved. Foundation standardization can
        // change /private aliases and directory hints when the destination appears.
        return URL(fileURLWithPath: resolved.path, isDirectory: false)
    }

    func validate() throws {
        guard try Self.resolve(logical) == resolved else { throw SyncCoordinator.Failure.stalePlan }
    }

    static func validate(_ bindings: [SourceBinding]?) throws {
        for binding in bindings ?? [] { try binding.validate() }
    }
}
