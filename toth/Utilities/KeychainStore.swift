import Foundation
import Security

struct KeychainStore {
    static let binanceApiKey = "BINANCE_API_KEY"
    static let binanceApiSecret = "BINANCE_API_SECRET"
    static let lunarCrushApiKey = "LUNARCRUSH_API_KEY"
    static let deepSeekApiKey = "DEEPSEEK_API_KEY"
    static let telegramBotToken = "TELEGRAM_BOT_TOKEN"
    static let discordWebhookURL = "DISCORD_WEBHOOK_URL"

    func save(key: String, value: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecValueData as String: value
        ]
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "KeychainStore", code: Int(status), userInfo: nil)
        }
    }

    func read(key: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw NSError(domain: "KeychainStore", code: Int(status), userInfo: nil)
        }
        return item as? Data
    }
}
