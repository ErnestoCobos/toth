import Foundation
import UserNotifications

actor NotificationManager {
    enum Channel: String, Sendable, CaseIterable {
        case telegram
        case discord
    }

    enum EventType: String, Sendable {
        case tradeExecuted
        case exitTriggered
        case circuitBreaker
        case dailySummary
        case signalConflict
        case accountSync
        case error
    }

    struct NotificationEvent: Sendable {
        let type: EventType
        let title: String
        let message: String
        let severity: Severity

        enum Severity: String, Sendable {
            case info = "ℹ️"
            case warning = "⚠️"
            case critical = "🚨"
            case success = "✅"
        }
    }

    private static let requestTimeoutSeconds: TimeInterval = 10
    private static let discordColorInfo = 0x3498DB
    private static let discordColorWarning = 0xFFFF00
    private static let discordColorCritical = 0xE74C3C
    private static let discordColorSuccess = 0x2ECC71

    private let telegramBotToken: String?
    private let telegramChatId: String?
    private let discordWebhookURL: String?
    private var isEnabled: Bool

    init(
        telegramBotToken: String? = nil,
        telegramChatId: String? = nil,
        discordWebhookURL: String? = nil
    ) {
        self.telegramBotToken = telegramBotToken
        self.telegramChatId = telegramChatId
        self.discordWebhookURL = discordWebhookURL
        self.isEnabled = (telegramBotToken != nil && telegramChatId != nil) || discordWebhookURL != nil
    }

    func send(_ event: NotificationEvent) async {
        guard isEnabled else { return }

        let text = "\(event.severity.rawValue) **\(event.title)**\n\(event.message)"

        if let token = telegramBotToken, let chatId = telegramChatId {
            await sendTelegram(token: token, chatId: chatId, text: text)
        }

        if let webhookURL = discordWebhookURL {
            await sendDiscord(webhookURL: webhookURL, text: text, event: event)
        }

        sendLocalNotification(title: event.title, body: event.message)
    }

    private func sendTelegram(token: String, chatId: String, text: String) async {
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = Self.requestTimeoutSeconds

        let body: [String: Any] = [
            "chat_id": chatId,
            "text": text,
            "parse_mode": "Markdown",
            "disable_web_page_preview": true
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
                AppLogger.warn("Telegram notification failed: HTTP \(httpResponse.statusCode)")
            }
        } catch {
            AppLogger.warn("Telegram notification error: \(error.localizedDescription)")
        }
    }

    private func sendDiscord(webhookURL: String, text: String, event: NotificationEvent) async {
        guard let url = URL(string: webhookURL) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = Self.requestTimeoutSeconds

        let color: Int
        switch event.severity {
        case .info:     color = Self.discordColorInfo
        case .warning:  color = Self.discordColorWarning
        case .critical: color = Self.discordColorCritical
        case .success:  color = Self.discordColorSuccess
        }

        let embed: [String: Any] = [
            "title": event.title,
            "description": event.message,
            "color": color,
            "footer": ["text": "Toth Trading Terminal"]
        ]
        let body: [String: Any] = [
            "username": "Toth Bot",
            "embeds": [embed]
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode >= 300 {
                AppLogger.warn("Discord notification failed: HTTP \(httpResponse.statusCode)")
            }
        } catch {
            AppLogger.warn("Discord notification error: \(error.localizedDescription)")
        }
    }

    private nonisolated func sendLocalNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
