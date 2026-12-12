import Foundation
import Security

enum KeychainStore {
    private static let service = "com.miaoxi.app.cookies"

    static func save(_ value: String, forKey key: String) {
        guard let data = value.data(using: .utf8) else { return }
        delete(forKey: key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func read(forKey key: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func delete(forKey key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

struct AccountState: Codable {
    var displayName: String
    var updatedAt: Date
}

@MainActor
final class AccountStore: ObservableObject {
    static let shared = AccountStore()

    @Published private(set) var states: [VideoPlatform: AccountState] = [:]

    private let metaKey = "miaoxi_account_meta_v1"

    private init() {
        loadMeta()
    }

    func cookie(for platform: VideoPlatform) -> String {
        KeychainStore.read(forKey: "cookie_\(platform.rawValue)")
    }

    func isLoggedIn(_ platform: VideoPlatform) -> Bool {
        !cookie(for: platform).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func displayName(for platform: VideoPlatform) -> String? {
        guard isLoggedIn(platform) else { return nil }
        let name = states[platform]?.displayName ?? ""
        return name.isEmpty ? "已登录" : name
    }

    func saveCookie(_ cookie: String, displayName: String, for platform: VideoPlatform) {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        KeychainStore.save(trimmed, forKey: "cookie_\(platform.rawValue)")
        states[platform] = AccountState(displayName: displayName, updatedAt: Date())
        saveMeta()
    }

    func removeCookie(for platform: VideoPlatform) {
        KeychainStore.delete(forKey: "cookie_\(platform.rawValue)")
        states.removeValue(forKey: platform)
        saveMeta()
    }

    private func loadMeta() {
        guard let data = UserDefaults.standard.data(forKey: metaKey),
              let decoded = try? JSONDecoder().decode([String: AccountState].self, from: data) else {
            return
        }
        var mapped: [VideoPlatform: AccountState] = [:]
        for (k, v) in decoded {
            if let platform = VideoPlatform(rawValue: k) {
                mapped[platform] = v
            }
        }
        states = mapped
    }

    private func saveMeta() {
        var raw: [String: AccountState] = [:]
        for (k, v) in states {
            raw[k.rawValue] = v
        }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: metaKey)
        }
    }
}
