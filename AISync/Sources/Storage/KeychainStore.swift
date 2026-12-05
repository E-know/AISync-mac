import Foundation
import Security

protocol TokenStore: Sendable {
    func load() throws -> GitHubTokenPair?
    func replace(_ pair: GitHubTokenPair) throws
    func delete() throws
}

final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var pair: GitHubTokenPair?
    init(_ pair: GitHubTokenPair? = nil) { self.pair = pair }
    func load() throws -> GitHubTokenPair? { lock.withLock { pair } }
    func replace(_ pair: GitHubTokenPair) throws { lock.withLock { self.pair = pair } }
    func delete() throws { lock.withLock { pair = nil } }
}

struct KeychainStore: TokenStore {
    var service = "com.aisync.github-oauth"
    var account = "token-pair"
    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] }
    func load() throws -> GitHubTokenPair? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(GitHubTokenPair.self, from: data)
    }
    func replace(_ pair: GitHubTokenPair) throws {
        let data = try JSONEncoder().encode(pair)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
struct KeychainError: Error { let status: OSStatus }
