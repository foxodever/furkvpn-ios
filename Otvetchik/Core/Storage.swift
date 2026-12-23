import Foundation
import Security

/// Ключ сообщества — в связке ключей. Если подпись сборки не даёт доступа к связке
/// (бывает у переподписанных IPA), ключ остаётся в настройках приложения.
enum Keychain {
    private static let service = "com.furryllc.otvetchik"

    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        UserDefaults.standard.removeObject(forKey: "fallback." + account)
        guard let value else { return true }
        var item = base
        item[kSecValueData as String] = Data(value.utf8)
        // Доступен после первой разблокировки: фоновая проверка и ответы из уведомлений.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return true }
        UserDefaults.standard.set(value, forKey: "fallback." + account)
        return false
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data {
            return String(data: data, encoding: .utf8)
        }
        return UserDefaults.standard.string(forKey: "fallback." + account)
    }
}

/// Настройки. Экраны читают и меняют их через @AppStorage с теми же ключами и значениями по умолчанию.
enum Prefs {
    static let keepAliveKey = "keepAlive"
    static let notificationsKey = "notifications"
    static let showTextKey = "notifyShowText"
    static let autoReadKey = "autoRead"
    static let templateSendsKey = "templateSendsImmediately"

    static var keepAlive: Bool { bool(keepAliveKey, true) }
    static var notifications: Bool { bool(notificationsKey, true) }
    static var showText: Bool { bool(showTextKey, true) }
    static var autoRead: Bool { bool(autoReadKey, true) }
    static var templateSendsImmediately: Bool { bool(templateSendsKey, false) }

    private static func bool(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }
}
