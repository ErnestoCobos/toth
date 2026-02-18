import Foundation
import Security

struct KeychainStore {
    private static let defaultService = "voltaflow.toth"
    static let binanceApiKey = "BINANCE_API_KEY"
    static let binanceApiSecret = "BINANCE_API_SECRET"
    static let lunarCrushApiKey = "LUNARCRUSH_API_KEY"
    static let deepSeekApiKey = "DEEPSEEK_API_KEY"
    static let telegramBotToken = "TELEGRAM_BOT_TOKEN"
    static let discordWebhookURL = "DISCORD_WEBHOOK_URL"

    private var serviceIdentifier: String {
        Bundle.main.bundleIdentifier ?? Self.defaultService
    }

    func save(key: String, value: Data) throws {
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(legacyQuery as CFDictionary)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceIdentifier,
            kSecAttrAccount as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: value
        ]
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "KeychainStore", code: Int(status), userInfo: nil)
        }
    }

    func read(key: String) throws -> Data? {
        let namespacedQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceIdentifier,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: AnyObject?
        var status = SecItemCopyMatching(namespacedQuery as CFDictionary, &item)
        if status == errSecSuccess {
            return item as? Data
        }

        // Backward compatibility: fall back to legacy non-namespaced entries.
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        status = SecItemCopyMatching(legacyQuery as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw NSError(domain: "KeychainStore", code: Int(status), userInfo: nil)
        }
        return item as? Data
    }
}
