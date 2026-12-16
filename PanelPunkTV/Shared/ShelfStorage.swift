import Foundation
import Security

// Prefer the shared container. StreamPunk also supports installs signed with
// shared Keychain access where the App Group container isn't available.
enum ShelfStorage {
    static let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.panelpunk.reader.tv")?
        .appendingPathComponent("Library/Caches/PanelPunkShelf", isDirectory: true)

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "PanelPunk.TV.TopShelf.v1", kSecAttrAccount as String: key]
    }

    static func contains(_ key: String) -> Bool {
        if let folder { return FileManager.default.fileExists(atPath: folder.appendingPathComponent(key).path) }
        return SecItemCopyMatching(query(key) as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ key: String) -> Data? {
        if let folder { return try? Data(contentsOf: folder.appendingPathComponent(key)) }
        var request = query(key)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func write(_ data: Data, to key: String) throws {
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(key), options: .atomic)
            return
        }
        let match = query(key)
        var request = match
        request[kSecValueData as String] = data
        request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(request as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func remove(_ key: String) {
        if let folder { try? FileManager.default.removeItem(at: folder.appendingPathComponent(key)) }
        else { SecItemDelete(query(key) as CFDictionary) }
    }

    static func snapshot() -> ShelfSnapshot? {
        read("snapshot").flatMap { try? JSONDecoder().decode(ShelfSnapshot.self, from: $0) }
    }
}
