import Foundation
import Darwin

/// Private on-disk state can include original local configuration secrets.
struct BackupStore: Sendable {
    struct Original: Codable, Equatable, Sendable {
        let target: URL
        let content: Data?
        let mode: Int?
    }
    let directory: URL
    func capture(_ mutations: [FileMutation], id: UUID) throws {
        let originals = try mutations.map { mutation in
            try SourceBinding.validate(mutation.sourceBindings)
            try ProtectedFiles.validate(mutation.target)
            let attributes = try ProtectedFiles.attributes(mutation.target)
            return Original(target: mutation.target, content: attributes == nil ? nil : try Data(contentsOf: mutation.target), mode: attributes?[.posixPermissions] as? Int)
        }
        try ProtectedFiles.save(originals, to: directory.appendingPathComponent(id.uuidString).appendingPathComponent("originals.json"))
    }
    static func applyMutation(_ mutation: FileMutation) throws {
        try SourceBinding.validate(mutation.sourceBindings)
        try ProtectedFiles.validate(mutation.target)
        guard try SafeFileStore.fingerprint(of: mutation.target) == mutation.expectedFingerprint else { throw SyncCoordinator.Failure.stalePlan }
        if let data = mutation.content {
            try ProtectedFiles.write(data, to: mutation.target, mode: mutation.isExecutable ? 0o700 : 0o600, privateParent: false)
        } else if try ProtectedFiles.attributes(mutation.target) != nil { try FileManager.default.removeItem(at: mutation.target) }
    }
    func load(id: UUID) throws -> [Original] {
        try ProtectedFiles.load([Original].self, from: directory.appendingPathComponent(id.uuidString).appendingPathComponent("originals.json")) ?? []
    }
}

/// Rechecks path components immediately before I/O; this does not claim immunity to a malicious concurrent rename.
enum ProtectedFiles {
    static func attributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { return nil }
    }
    static func validate(_ url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else { throw SafeFileStore.Failure.invalidPath(url.path) }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for component in url.pathComponents.dropFirst() {
            current.appendPathComponent(component)
            if let attributes = try attributes(current) {
                let type = attributes[.type] as? FileAttributeType
                guard type != .typeSymbolicLink, current.path == url.path ? type == .typeRegular || type == .typeDirectory : type == .typeDirectory else { throw SafeFileStore.Failure.unsafeLink(current.path) }
            }
        }
    }
    static func directory(_ url: URL, restrictExisting: Bool = true) throws {
        let existed = try attributes(url) != nil
        try validate(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if restrictExisting || !existed { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
    }
    static func write(_ data: Data, to url: URL, mode: Int = 0o600, privateParent: Bool = true) throws {
        try validate(url)
        try directory(url.deletingLastPathComponent(), restrictExisting: privateParent)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".aisync-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: mode]) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        do { try handle.write(contentsOf: data); try handle.synchronize(); try handle.close() }
        catch { try? handle.close(); throw error }
        try validate(url)
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    static func save<T: Encodable>(_ value: T, to url: URL) throws { try write(JSONEncoder().encode(value), to: url) }
    static func load<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        try validate(url)
        guard try attributes(url) != nil else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}
