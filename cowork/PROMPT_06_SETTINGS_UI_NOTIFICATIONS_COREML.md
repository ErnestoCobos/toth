# PROMPT 06 — Complete Settings UI + Notification System + CoreML On-Device Model

> Ejecutar con: `claude --dangerously-skip-permissions`

---

```
# TOTH — EXECUTE PROMPT 06: Settings UI, Notifications, CoreML

This is a continuation of the Toth Trading Terminal. Prompts 01-05 are complete:
- P01: WebSocket, REST retry, rate limiter, historical download
- P02: Bug fixes, SL/TP exits, Dashboard polish
- P03: Regime detection (ADX/ATR), AuditLogger (JSON-lines), walk-forward validation
- P04: MeanVariance/RiskParity optimizer, trailing stop (HWM+ATR), Python ML pipeline, MLPrediction confidence
- P05: Real trading engine (TradingEngine protocol, RealTradingEngine, account sync, order lifecycle), DeepSeek LLM signals, EnsembleClient, enhanced LunarCrush (SocialSignalAnalyzer)
- BUILD SUCCEEDED, 12/12 tests pass, 0 stubs

## STEP 0: READ CURRENT STATE (mandatory — DO NOT SKIP)

### Must Read (will be heavily modified)
- toth/UI/SettingsView.swift — CURRENTLY MINIMAL: only API keys (Binance, LunarCrush, DeepSeek) and paper/live toggle. 23+ config params have NO UI.
- toth/Config/AppConfig.swift — All config params including new ones from P03-P05 (trailing stop, DeepSeek, social weights, liveTradingEnabled, etc.)
- toth/ML/MLInferenceClient.swift — CoreMLInferenceClient is a STUB returning .hold/0
- toth/App/DependencyContainer.swift — Multi-mode ML wiring, TradingEngine selection

### Must Read (context)
- toth/App/AppState.swift — All @Published properties
- toth/Trading/TradingCoordinator.swift — Trading loop with all phases
- toth/Utilities/AppLogger.swift — AuditLogger actor with JSON-lines
- toth/Networking/BinanceRESTClient.swift — Has fetchAccount(), queryOrder(), cancelOrder()
- toth/Domain/Models/MarketRegime.swift — 5 cases
- toth/ML/DeepSeekSignalClient.swift — MarketContext struct
- toth/ML/SocialSignalAnalyzer.swift — Configurable weights

---

## TASK 1: COMPLETE SETTINGS UI (~400 lines)

### WHAT THIS IS:
The SettingsView currently only shows API key inputs and a paper/live toggle. There are 23+ configuration parameters that require code changes to modify. This task creates a full settings UI organized into sections with proper controls, validation, and persistence.

### 1.1: Settings UI Architecture

Reorganize SettingsView into tabbed sections using SwiftUI TabView or a sidebar list:

```
Settings
├── 🔑 API Keys
│   ├── Binance API Key / Secret
│   ├── LunarCrush API Key
│   └── DeepSeek API Key
├── ⚙️ Trading
│   ├── Environment (testnet/mainnet picker)
│   ├── Trading Symbols (editable list)
│   ├── Time Frame (picker: 1m, 5m, 15m, 1h, 4h)
│   ├── Loop Interval (slider: 60-7200 seconds)
│   └── Live Trading (toggle + confirmation dialog)
├── 🛡️ Risk Management
│   ├── Starting Capital USDT
│   ├── Max Position % (slider 5-50%)
│   ├── Max Daily Loss % (slider 1-10%)
│   ├── Max Drawdown % (slider 5-30%)
│   ├── Per Trade Risk % (slider 0.5-5%)
│   ├── Stop Loss % (slider 1-10%)
│   ├── Take Profit % (slider 2-20%)
│   └── Trailing Stop ATR Multiplier (slider 1.0-5.0)
├── 🤖 ML Model
│   ├── ML Mode (picker: CoreML, Python, DeepSeek, Ensemble)
│   ├── Python Service URL (text field)
│   ├── DeepSeek Model (picker: deepseek-chat, deepseek-reasoner)
│   └── DeepSeek Base URL (text field, advanced)
├── 📊 Social Signals
│   ├── LunarCrush Enabled (toggle)
│   ├── Sentiment Weight (slider 0-1)
│   ├── Galaxy Score Weight (slider 0-1)
│   ├── Alt Rank Weight (slider 0-1)
│   ├── Dominance Weight (slider 0-1)
│   ├── Social Edge Multiplier BPS (slider 0-100)
│   ├── Bullish Threshold (slider 50-90)
│   └── Bearish Threshold (slider 10-50)
├── 📈 Execution
│   ├── Slippage BPS
│   ├── Fee BPS
│   ├── Min Notional USDT
│   └── Min Edge Over Cost BPS
└── 🧪 Backtest
    ├── Backtest Seed
    └── Risk Free Rate
```

### 1.2: Implementation Guidelines

For each setting section, use macOS-native SwiftUI controls:

```swift
// Example: Risk Management section
Section("Risk Management") {
    HStack {
        Text("Max Daily Loss")
        Spacer()
        Slider(value: Binding(
            get: { NSDecimalNumber(decimal: appState.container.config.maxDailyLossPct).doubleValue * 100 },
            set: { appState.container.config.maxDailyLossPct = Decimal($0 / 100) }
        ), in: 1...10, step: 0.5)
        Text("\(String(format: "%.1f", NSDecimalNumber(decimal: appState.container.config.maxDailyLossPct).doubleValue * 100))%")
            .frame(width: 50, alignment: .trailing)
            .monospacedDigit()
    }
    // ... similar for other risk params
}
```

### 1.3: Live Trading confirmation flow

The "Live Trading" toggle MUST show a confirmation dialog before enabling:

```swift
Toggle("Enable Live Trading", isOn: $liveTradingBinding)
    .toggleStyle(.switch)
    .alert("⚠️ Enable Live Trading?", isPresented: $showLiveConfirmation) {
        Button("Cancel", role: .cancel) {
            // Revert toggle
        }
        Button("I Understand the Risks", role: .destructive) {
            appState.container.config.liveTradingEnabled = true
            // Trigger coordinator reload
            appState.reloadCoordinatorAfterSettingsUpdate()
        }
    } message: {
        Text("Live trading will place REAL orders on Binance \(appState.container.config.environment.rawValue). Real money will be at risk. This cannot be undone.")
    }
```

### 1.4: Environment switch (testnet ↔ mainnet)

When switching environment, show a warning that API keys are DIFFERENT for testnet vs mainnet. Optionally store separate keys:

```swift
Picker("Environment", selection: $environmentBinding) {
    Text("Testnet").tag(AppConfig.Environment.testnet)
    Text("Mainnet ⚠️").tag(AppConfig.Environment.mainnet)
}
.onChange(of: environmentBinding) { newValue in
    if newValue == .mainnet {
        showMainnetWarning = true
    }
}
```

### 1.5: ML Mode selector

Show different configuration UI based on selected ML mode:

```swift
Picker("ML Model", selection: $mlModeBinding) {
    Text("CoreML (On-Device)").tag(AppConfig.MLMode.coreML)
    Text("Python Service (XGBoost)").tag(AppConfig.MLMode.pythonService)
    Text("DeepSeek (LLM)").tag(AppConfig.MLMode.deepSeek)
    Text("Ensemble (XGBoost + DeepSeek)").tag(AppConfig.MLMode.ensemble)
}

// Show relevant sub-settings based on mode
switch mlMode {
case .pythonService, .ensemble:
    TextField("Python Service URL", text: $pythonURLBinding)
case .deepSeek, .ensemble:
    Picker("DeepSeek Model", selection: $deepSeekModelBinding) {
        Text("deepseek-chat (Fast)").tag("deepseek-chat")
        Text("deepseek-reasoner (Analytical)").tag("deepseek-reasoner")
    }
case .coreML:
    Text("Using on-device CoreML model")
        .foregroundStyle(.secondary)
default:
    EmptyView()
}
```

### 1.6: Social Signal Weights visualization

Show a stacked bar or pie chart preview of the current weights, and ensure they sum to ~1.0:

```swift
HStack(spacing: 4) {
    // Visual weight bar
    let totalWeight = config.socialSentimentWeight + config.socialGalaxyScoreWeight + config.socialAltRankWeight + config.socialDominanceWeight
    Rectangle().fill(Color.blue).frame(width: CGFloat(config.socialSentimentWeight / totalWeight) * 200, height: 12)
    Rectangle().fill(Color.purple).frame(width: CGFloat(config.socialGalaxyScoreWeight / totalWeight) * 200, height: 12)
    Rectangle().fill(Color.orange).frame(width: CGFloat(config.socialAltRankWeight / totalWeight) * 200, height: 12)
    Rectangle().fill(Color.green).frame(width: CGFloat(config.socialDominanceWeight / totalWeight) * 200, height: 12)
}
```

### 1.7: Config persistence

Settings changes should be persisted using UserDefaults (for non-sensitive values) and Keychain (for API keys). Add to AppConfig:

```swift
func save() {
    let defaults = UserDefaults.standard
    defaults.set(environment.rawValue, forKey: "toth.environment")
    defaults.set(mlMode.rawValue, forKey: "toth.mlMode")
    defaults.set(NSDecimalNumber(decimal: maxDailyLossPct).doubleValue, forKey: "toth.maxDailyLossPct")
    defaults.set(NSDecimalNumber(decimal: maxDrawdownPct).doubleValue, forKey: "toth.maxDrawdownPct")
    // ... all other non-sensitive params
    defaults.set(liveTradingEnabled, forKey: "toth.liveTradingEnabled")
    defaults.set(trailingStopATRMultiplier, forKey: "toth.trailingStopATRMultiplier")
    defaults.set(socialSentimentWeight, forKey: "toth.socialSentimentWeight")
    defaults.set(socialGalaxyScoreWeight, forKey: "toth.socialGalaxyScoreWeight")
    defaults.set(socialAltRankWeight, forKey: "toth.socialAltRankWeight")
    defaults.set(socialDominanceWeight, forKey: "toth.socialDominanceWeight")
    defaults.set(socialEdgeMultiplierBps, forKey: "toth.socialEdgeMultiplierBps")
    defaults.set(socialBullishSentimentThreshold, forKey: "toth.socialBullishSentimentThreshold")
    defaults.set(socialBearishSentimentThreshold, forKey: "toth.socialBearishSentimentThreshold")
    defaults.set(deepSeekModel, forKey: "toth.deepSeekModel")
    defaults.set(deepSeekBaseURL, forKey: "toth.deepSeekBaseURL")
    defaults.set(pythonServiceURL, forKey: "toth.pythonServiceURL")
    defaults.set(tradingSymbols, forKey: "toth.tradingSymbols")
    defaults.set(timeFrame, forKey: "toth.timeFrame")
    defaults.set(loopIntervalSeconds, forKey: "toth.loopIntervalSeconds")
    defaults.set(lunarCrushEnabled, forKey: "toth.lunarCrushEnabled")
    // Decimals: convert to Double for storage
    defaults.set(NSDecimalNumber(decimal: stopLossPct).doubleValue, forKey: "toth.stopLossPct")
    defaults.set(NSDecimalNumber(decimal: takeProfitPct).doubleValue, forKey: "toth.takeProfitPct")
    defaults.set(NSDecimalNumber(decimal: perTradeRiskPct).doubleValue, forKey: "toth.perTradeRiskPct")
    defaults.set(NSDecimalNumber(decimal: maxPositionPct).doubleValue, forKey: "toth.maxPositionPct")
    defaults.set(NSDecimalNumber(decimal: slippageBps).doubleValue, forKey: "toth.slippageBps")
    defaults.set(NSDecimalNumber(decimal: feeBps).doubleValue, forKey: "toth.feeBps")
    defaults.set(NSDecimalNumber(decimal: minNotionalUSDT).doubleValue, forKey: "toth.minNotionalUSDT")
    defaults.set(NSDecimalNumber(decimal: minEdgeOverCostBps).doubleValue, forKey: "toth.minEdgeOverCostBps")
    defaults.set(NSDecimalNumber(decimal: startingCapitalUSDT).doubleValue, forKey: "toth.startingCapitalUSDT")
}

static func load() -> AppConfig {
    var config = AppConfig()
    let defaults = UserDefaults.standard
    if let env = defaults.string(forKey: "toth.environment"), let e = Environment(rawValue: env) {
        config.environment = e
    }
    if let ml = defaults.string(forKey: "toth.mlMode"), let m = MLMode(rawValue: ml) {
        config.mlMode = m
    }
    // ... load all other persisted params with fallbacks to defaults
    return config
}
```

### 1.8: Reload coordinator on settings change

When settings are saved, call `appState.reloadCoordinatorAfterSettingsUpdate()` to recreate the coordinator with new config. This method ALREADY exists — just ensure it's called after settings save.

After Task 1: run `swift build` and verify zero errors.

---

## TASK 2: NOTIFICATION SYSTEM (~250 lines, 2 new files)

### WHAT THIS IS:
Alert system for critical trading events via Telegram and Discord webhooks. Sends notifications for: trade executions, circuit breaker trips, daily P&L summaries, and ML signal disagreements.

### 2.1: Create NotificationManager

Create file: `toth/Utilities/NotificationManager.swift`

```swift
import Foundation

/// Sends notifications via Telegram Bot API and Discord Webhooks.
/// Fire-and-forget: never blocks the trading loop.
actor NotificationManager {
    enum Channel: String, Sendable, CaseIterable {
        case telegram
        case discord
    }

    enum EventType: String, Sendable {
        case tradeExecuted     // Order filled
        case exitTriggered     // SL/TP/trailing stop exit
        case circuitBreaker    // Daily loss or drawdown halt
        case dailySummary      // End-of-day P&L
        case signalConflict    // Ensemble models disagree
        case accountSync       // Real account balance update
        case error             // Critical error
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

    /// Send a notification. Fire-and-forget — never throws.
    func send(_ event: NotificationEvent) async {
        guard isEnabled else { return }

        let text = "\(event.severity.rawValue) **\(event.title)**\n\(event.message)"

        // Send to Telegram
        if let token = telegramBotToken, let chatId = telegramChatId {
            await sendTelegram(token: token, chatId: chatId, text: text)
        }

        // Send to Discord
        if let webhookURL = discordWebhookURL {
            await sendDiscord(webhookURL: webhookURL, text: text, event: event)
        }
    }

    private func sendTelegram(token: String, chatId: String, text: String) async {
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10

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
        request.timeoutInterval = 10

        // Discord embed format
        let color: Int
        switch event.severity {
        case .info: color = 3447003       // Blue
        case .warning: color = 16776960   // Yellow
        case .critical: color = 15158332  // Red
        case .success: color = 3066993    // Green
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
}
```

### 2.2: Add notification config to AppConfig

```swift
// Notifications
var notificationsEnabled: Bool = false
var telegramChatId: String = ""  // Chat/Group ID to send messages to
// Telegram Bot Token and Discord Webhook URL stored in Keychain
```

Add Keychain constants:
```swift
static let telegramBotToken = "TELEGRAM_BOT_TOKEN"
static let discordWebhookURL = "DISCORD_WEBHOOK_URL"
```

### 2.3: Wire NotificationManager in DependencyContainer

```swift
let notificationManager: NotificationManager

// In init():
let telegramToken = keychain.loadString(account: KeychainStore.telegramBotToken)
let discordURL = keychain.loadString(account: KeychainStore.discordWebhookURL)
self.notificationManager = NotificationManager(
    telegramBotToken: telegramToken,
    telegramChatId: config.telegramChatId.isEmpty ? nil : config.telegramChatId,
    discordWebhookURL: discordURL
)
```

### 2.4: Emit notifications from TradingCoordinator

At the appropriate points in `runOnce()`:

**Trade Executed (Phase 2):**
```swift
if let trade = result.trade {
    Task {
        await notificationManager?.send(NotificationManager.NotificationEvent(
            type: .tradeExecuted,
            title: "\(order.side == .buy ? "BUY" : "SELL") \(symbol)",
            message: "Qty: \(String(format: "%.6f", trade.quantity)) @ $\(String(format: "%.2f", trade.price))\nFee: $\(String(format: "%.4f", trade.fee))\nRegime: \(analysis.regime.displayName)",
            severity: .success
        ))
    }
}
```

**SL/TP Exit (Phase 0):**
```swift
Task {
    await notificationManager?.send(NotificationManager.NotificationEvent(
        type: .exitTriggered,
        title: "EXIT \(position.symbol)",
        message: reason,
        severity: .warning
    ))
}
```

**Circuit Breaker Trip:**
```swift
Task {
    await notificationManager?.send(NotificationManager.NotificationEvent(
        type: .circuitBreaker,
        title: "TRADING HALTED",
        message: check.reason,
        severity: .critical
    ))
}
```

### 2.5: Add notification settings to SettingsView

Add a "Notifications" section:

```swift
Section("Notifications") {
    Toggle("Enable Notifications", isOn: $notificationsEnabledBinding)

    GroupBox("Telegram") {
        SecureField("Bot Token", text: $telegramBotTokenBinding)
        TextField("Chat ID", text: $telegramChatIdBinding)
        Button("Send Test Message") {
            // Fire test notification
        }
    }

    GroupBox("Discord") {
        SecureField("Webhook URL", text: $discordWebhookBinding)
        Button("Send Test Message") {
            // Fire test notification
        }
    }
}
```

### 2.6: Add macOS native notifications (optional)

For local macOS notifications (system notification center):

```swift
import UserNotifications

extension NotificationManager {
    func sendLocalNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
```

After Task 2: run `swift build` and verify zero errors.

---

## TASK 3: COREML ON-DEVICE MODEL (~100 lines)

### WHAT THIS IS:
Replace the CoreMLInferenceClient stub with a functional on-device model. Since we can't train a real CoreML model in this prompt, we'll create a rule-based "model" that mimics ML behavior using the same 6-feature input, packaged as a proper CoreML-compatible client that can be swapped for a real .mlmodel file later.

### 3.1: Implement CoreMLInferenceClient with rule-based engine

Replace the stub in `toth/ML/MLInferenceClient.swift`:

```swift
/// On-device inference using feature-based rules.
/// Designed as a drop-in for a real CoreML .mlmodel when available.
/// Uses the same 6-feature vector: [return, volatility, rsi, macd, socialLag1, socialLag3]
struct CoreMLInferenceClient: MLInferenceClient {
    /// Feature indices (matching FeatureEngineering output order)
    private enum Feature: Int {
        case ret = 0, volatility, rsi, macd, socialLag1, socialLag3
    }

    func predict(features: FeatureVector) async throws -> MLPrediction {
        let vals = features.values
        guard vals.count >= 6 else {
            return MLPrediction(signal: .hold, confidence: 0)
        }

        let ret = vals[Feature.ret.rawValue]
        let vol = vals[Feature.volatility.rawValue]
        let rsi = vals[Feature.rsi.rawValue]
        let macd = vals[Feature.macd.rawValue]
        let social1 = vals[Feature.socialLag1.rawValue]
        let social3 = vals[Feature.socialLag3.rawValue]

        // Rule-based scoring (mimics XGBoost decision boundaries)
        var buyScore = 0.0
        var sellScore = 0.0

        // RSI signals
        if rsi < 30 { buyScore += 0.30 }            // Oversold
        else if rsi < 45 { buyScore += 0.15 }        // Approaching oversold
        else if rsi > 70 { sellScore += 0.30 }       // Overbought
        else if rsi > 55 { sellScore += 0.10 }        // Approaching overbought

        // MACD signals
        if macd > 0.001 { buyScore += 0.20 }
        else if macd > 0 { buyScore += 0.10 }
        else if macd < -0.001 { sellScore += 0.20 }
        else if macd < 0 { sellScore += 0.10 }

        // Momentum (return)
        if ret > 0.01 { buyScore += 0.15 }
        else if ret > 0 { buyScore += 0.05 }
        else if ret < -0.01 { sellScore += 0.15 }
        else if ret < 0 { sellScore += 0.05 }

        // Social sentiment
        let avgSocial = (social1 + social3) / 2
        if avgSocial > 0.3 { buyScore += 0.10 }
        else if avgSocial < -0.3 { sellScore += 0.10 }

        // Volatility penalty (high vol → reduce confidence)
        let volPenalty = min(0.15, vol * 2)
        buyScore = max(0, buyScore - volPenalty)
        sellScore = max(0, sellScore - volPenalty)

        // Decision
        let threshold = 0.35
        if buyScore > threshold && buyScore > sellScore + 0.10 {
            return MLPrediction(signal: .buy, confidence: min(0.85, buyScore))
        } else if sellScore > threshold && sellScore > buyScore + 0.10 {
            return MLPrediction(signal: .sell, confidence: min(0.85, sellScore))
        } else {
            return MLPrediction(signal: .hold, confidence: max(buyScore, sellScore))
        }
    }
}
```

### 3.2: Add model loading preparation

Add a comment block and infrastructure for future .mlmodel loading:

```swift
// MARK: - Future CoreML Model Integration
// To use a real CoreML model:
// 1. Train using toth-ml/train.py and export with coremltools:
//    import coremltools as ct
//    model = ct.converters.xgboost.convert(xgb_model, feature_names=FEATURE_COLS)
//    model.save("TothSignalModel.mlmodel")
// 2. Add TothSignalModel.mlmodel to the Xcode project
// 3. Replace the rule-based predict() above with:
//    let mlModel = try TothSignalModel(configuration: .init())
//    let input = TothSignalModelInput(features: MLMultiArray(vals))
//    let output = try mlModel.prediction(input: input)
//    return MLPrediction(signal: MLSignal(rawValue: output.signal), confidence: output.confidence)
```

### 3.3: Add coremltools export to train.py

Append to `toth-ml/train.py` after model training:

```python
def export_coreml(model, output_path: Path):
    """Export trained XGBoost model to CoreML format for on-device inference."""
    try:
        import coremltools as ct
        coreml_model = ct.converters.xgboost.convert(
            model,
            feature_names=FEATURE_COLS,
            class_labels=["sell", "hold", "buy"]
        )
        coreml_model.short_description = "Toth Trading Signal Model"
        coreml_model.author = "Toth ML Pipeline"
        coreml_path = output_path.with_suffix(".mlmodel")
        coreml_model.save(str(coreml_path))
        print(f"\n  CoreML model saved to {coreml_path}")
    except ImportError:
        print("\n  coremltools not installed. Install with: pip install coremltools")
    except Exception as e:
        print(f"\n  CoreML export failed: {e}")
```

Add `coremltools>=7.0` to requirements.txt.

Call `export_coreml(model, Path(args.output))` at the end of `train_model()`.

After Task 3: run `swift build` and verify zero errors.

---

## TASK 4: TRADING SYMBOLS MANAGEMENT (~60 lines)

### 4.1: Add symbol management to SettingsView

The `tradingSymbols` config is currently hardcoded as `["BTCUSDT", "ETHUSDT", "SOLUSDT"]`. Add a UI to:

```swift
Section("Trading Universe") {
    ForEach(symbols.indices, id: \.self) { index in
        HStack {
            Text(symbols[index])
                .font(.system(.body, design: .monospaced))
            Spacer()
            Button(action: { removeSymbol(at: index) }) {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
        }
    }

    HStack {
        TextField("Add symbol (e.g., XRPUSDT)", text: $newSymbol)
            .textFieldStyle(.roundedBorder)
            .onSubmit { addSymbol() }
        Button("Add") { addSymbol() }
            .disabled(newSymbol.isEmpty)
    }
}
```

Validate: symbol must end with the baseCurrency (USDT), uppercase, no duplicates.

After Task 4: run `swift build` and verify zero errors.

---

## VERIFICATION CHECKLIST

1. `swift build` — zero errors, zero warnings
2. All existing tests pass (12/12 minimum)
3. Verify SettingsView has all sections: API Keys, Trading, Risk, ML, Social, Execution, Backtest, Notifications
4. Verify each slider/picker properly binds to AppConfig property
5. Verify config.save() persists to UserDefaults
6. Verify AppConfig.load() restores persisted values
7. Verify live trading toggle shows confirmation dialog
8. Verify environment picker shows mainnet warning
9. Verify NotificationManager.sendTelegram() constructs correct API URL
10. Verify NotificationManager.sendDiscord() sends proper embed format
11. Verify CoreMLInferenceClient returns non-.hold signals for strong RSI/MACD inputs
12. Verify rule-based model: RSI=25 + MACD=0.005 → buy signal with confidence > 0.35
13. Verify notification events fire for trade execution, SL/TP exit, circuit breaker
14. Verify trading symbols can be added/removed from UI
15. `grep -r "TODO\|FIXME\|HACK\|STUB" toth/` — report count

## DESIGN CONSTRAINTS

- Settings UI must use macOS-native SwiftUI (no UIKit, no AppKit legacy)
- Slider values should show numeric readout next to the slider
- API keys stored in Keychain, all other config in UserDefaults
- NotificationManager is fire-and-forget (Task{} wrapper) — never blocks trading
- Telegram/Discord failures are logged but never halt execution
- CoreML rule-based model is a TEMPORARY implementation — documented for future .mlmodel replacement
- DO NOT modify the trading loop phases — only add notification calls
- DO NOT change SQLite schema
- All new types must be Sendable

## FINAL OUTPUT (REQUIRED)

Provide:
1. Complete list of every file created or modified
2. For each: what changed and why
3. Compilation errors encountered and resolutions
4. Any design decisions not specified in this prompt
5. Current stub/TODO count
6. `swift build` final output
7. Screenshot-ready description of the Settings UI layout
8. Test notification verification (describe what the Telegram/Discord message looks like)
9. Recommendation for NEXT prompt (Phase 6 candidates: Binance Futures USDT-M, Web Dashboard SSE real-time, Feature Store SQLite persistence, Multi-timeframe analysis, Backtesting with real historical data export, Performance attribution report)
```
