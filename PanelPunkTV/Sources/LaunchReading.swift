import Foundation
import Security

// Reuse only public display fields. Neither the reader namespace nor
// private cover locations leave PanelPunk.
enum LaunchReading {
    struct Item: Codable {
        let token, name, detail: String
        let poster: URL?
        let progress: Double
    }

    static func publish(_ snapshot: ShelfSnapshot) throws {
        try write(snapshot.cards.filter { $0.section == .resume }, account: "continue")
    }

    static func write(_ cards: [ShelfCard], account: String) throws {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PunkActivityGroup") as? String,
              group.hasSuffix(".personal.punk.activity.panel"), !group.hasPrefix(".") else { return }
        let items = cards.prefix(10).map {
            Item(token: $0.id, name: String($0.title.prefix(160)), detail: String($0.detail.prefix(160)),
                 poster: $0.publicCover, progress: $0.progress)
        }
        let data = try JSONEncoder().encode(items)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrAccessGroup as String: group,
            kSecAttrService as String: "Punk.Activity.Panel.v1", kSecAttrAccount as String: account
        ]
        let value = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
