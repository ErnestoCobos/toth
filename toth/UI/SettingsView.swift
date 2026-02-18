import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    // API keys
    @State private var binanceApiKey: String = ""
    @State private var binanceSecret: String = ""
    @State private var lunarCrushApiKey: String = ""
    @State private var deepSeekApiKey: String = ""
    @State private var telegramBotToken: String = ""
    @State private var discordWebhookURL: String = ""
    @State private var showBinanceKey = false
    @State private var showBinanceSecret = false
    @State private var showLunarKey = false
    @State private var showDeepSeekKey = false
    @State private var showTelegramToken = false
    @State private var showDiscordURL = false

    // Config bindings (local copies, saved on apply)
    @State private var environment: AppConfig.Environment = .testnet
    @State private var mlMode: AppConfig.MLMode = .pythonService
    @State private var liveTradingEnabled: Bool = false
    @State private var lunarCrushEnabled: Bool = true
    @State private var notificationsEnabled: Bool = false
    @State private var telegramChatId: String = ""
    @State private var pythonServiceURL: String = "http://127.0.0.1:8000"
    @State private var deepSeekBaseURL: String = "https://api.deepseek.com"
    @State private var deepSeekModel: String = "deepseek-chat"
    @State private var loopIntervalSeconds: Double = 3600
    @State private var trailingStopATRMultiplier: Double = 2.0

    // Risk (Decimal stored as Double for sliders)
    @State private var maxDailyLossPct: Double = 2.0
    @State private var maxDrawdownPct: Double = 10.0
    @State private var maxPositionPct: Double = 10.0
    @State private var perTradeRiskPct: Double = 1.0
    @State private var stopLossPct: Double = 2.0
    @State private var takeProfitPct: Double = 4.0
    @State private var slippageBps: Double = 5.0
    @State private var feeBps: Double = 10.0
    @State private var minNotionalUSDT: Double = 5.0
    @State private var minEdgeOverCostBps: Double = 8.0
    @State private var startingCapitalUSDT: Double = 100.0

    // Social weights
    @State private var socialSentimentWeight: Double = 0.40
    @State private var socialGalaxyScoreWeight: Double = 0.30
    @State private var socialAltRankWeight: Double = 0.20
    @State private var socialDominanceWeight: Double = 0.10
    @State private var socialEdgeMultiplierBps: Double = 30.0
    @State private var socialBullishThreshold: Double = 65.0
    @State private var socialBearishThreshold: Double = 35.0
    @State private var socialWeightAutoTuning: Bool = false
    @State private var tuningIntervalCycles: Double = 10

    // Trading symbols
    @State private var symbols: [String] = []
    @State private var newSymbol: String = ""

    // Alerts
    @State private var showLiveConfirmation = false
    @State private var showMainnetWarning = false
    @State private var showResetPortfolioConfirmation = false
    @State private var saveStatus: SaveStatus = .idle
    @State private var testNotificationStatus: String = ""

    enum SaveStatus: Equatable {
        case idle, saved, error(String)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                HStack {
                    Text("Settings")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                    Spacer()
                    saveButton
                }

                apiKeysCard
                tradingModeCard
                riskManagementCard
                executionCard
                mlModelCard
                if lunarCrushEnabled {
                    socialWeightsCard
                }
                tradingUniverseCard
                notificationsCard
                aboutCard
            }
            .padding(24)
        }
        .background(TothTheme.viewBackground)
        .onAppear { loadAll() }
    }

    // MARK: - Save Button

    private var saveButton: some View {
        HStack(spacing: 12) {
            statusIndicator
            Button {
                saveAll()
            } label: {
                Label("Save & Apply", systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(TothTheme.accent)
        }
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch saveStatus {
        case .idle:
            EmptyView()
        case .saved:
            Label("Saved", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(TothTheme.profit)
                .transition(.opacity.combined(with: .scale))
        case .error(let msg):
            Label(msg, systemImage: "xmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(TothTheme.loss)
                .transition(.opacity.combined(with: .scale))
        }
    }

    // MARK: - API Keys

    private var apiKeysCard: some View {
        TCard(title: "API Keys", icon: "key.fill") {
            VStack(spacing: 16) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption)
                        .foregroundStyle(TothTheme.profit)
                    Text("Keys are stored securely in your macOS Keychain.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                secretField(label: "Binance API Key", text: $binanceApiKey, revealed: $showBinanceKey, placeholder: "pk_...")
                secretField(label: "Binance Secret", text: $binanceSecret, revealed: $showBinanceSecret, placeholder: "sk_...")
                secretField(label: "LunarCrush API Key", text: $lunarCrushApiKey, revealed: $showLunarKey, placeholder: "lc_...")
                secretField(label: "DeepSeek API Key", text: $deepSeekApiKey, revealed: $showDeepSeekKey, placeholder: "sk-...")
            }
        }
    }

    // MARK: - Trading Mode

    private var tradingModeCard: some View {
        TCard(title: "Trading Mode", icon: "shield.lefthalf.filled") {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Environment", selection: $environment) {
                    Text("Testnet").tag(AppConfig.Environment.testnet)
                    Text("Mainnet").tag(AppConfig.Environment.mainnet)
                }
                .pickerStyle(.segmented)
                .onChange(of: environment) { _, newValue in
                    if newValue == .mainnet { showMainnetWarning = true }
                }

                Toggle(isOn: $liveTradingEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable Live Trading")
                            .font(.subheadline.weight(.medium))
                        Text("Places REAL orders on Binance. Real money at risk.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .toggleStyle(.switch)
                .tint(TothTheme.loss)
                .onChange(of: liveTradingEnabled) { _, newValue in
                    if newValue { showLiveConfirmation = true }
                }

                Toggle("LunarCrush Social Data", isOn: $lunarCrushEnabled)
                    .toggleStyle(.switch)
                    .tint(TothTheme.accent)

                HStack {
                    Text("Loop Interval")
                    Spacer()
                    Slider(value: $loopIntervalSeconds, in: 60...7200, step: 60)
                        .frame(width: 200)
                    Text("\(Int(loopIntervalSeconds))s")
                        .frame(width: 55, alignment: .trailing)
                        .monospacedDigit()
                }
                .font(.subheadline)

                HStack {
                    Text("Starting Capital")
                    Spacer()
                    TextField("USDT", value: $startingCapitalUSDT, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                        .monospacedDigit()
                    Text("USDT")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Portfolio")
                            .font(.subheadline.weight(.medium))
                        Text("Clears all positions and resets cash to starting capital.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        showResetPortfolioConfirmation = true
                    } label: {
                        Label("Reset", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.coordinatorState == .running)
                }
            }
            .alert("Reset Portfolio?", isPresented: $showResetPortfolioConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Reset to Starting Capital", role: .destructive) {
                    appState.resetPortfolio()
                    withAnimation(.easeInOut(duration: 0.3)) { saveStatus = .saved }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        withAnimation(.easeOut(duration: 0.3)) {
                            if saveStatus == .saved { saveStatus = .idle }
                        }
                    }
                }
            } message: {
                Text("This will erase all positions and reset your portfolio to \(String(format: "%.0f", startingCapitalUSDT)) USDT. This cannot be undone.")
            }
            .alert("Enable Live Trading?", isPresented: $showLiveConfirmation) {
                Button("Cancel", role: .cancel) { liveTradingEnabled = false }
                Button("I Understand the Risks", role: .destructive) { }
            } message: {
                Text("Live trading will place REAL orders on Binance \(environment.rawValue). Real money will be at risk.")
            }
            .alert("Mainnet Selected", isPresented: $showMainnetWarning) {
                Button("OK") { }
            } message: {
                Text("API keys are DIFFERENT for testnet vs mainnet. Make sure your keys match the selected environment.")
            }
        }
    }

    // MARK: - Risk Management

    private var riskManagementCard: some View {
        TCard(title: "Risk Management", icon: "exclamationmark.shield") {
            VStack(spacing: 12) {
                sliderRow(label: "Max Daily Loss", value: $maxDailyLossPct, range: 0.5...10, step: 0.5, suffix: "%")
                sliderRow(label: "Max Drawdown", value: $maxDrawdownPct, range: 1...20, step: 0.5, suffix: "%")
                sliderRow(label: "Max Position Size", value: $maxPositionPct, range: 1...50, step: 1, suffix: "%")
                sliderRow(label: "Per-Trade Risk", value: $perTradeRiskPct, range: 0.1...5, step: 0.1, suffix: "%")
                sliderRow(label: "Stop Loss", value: $stopLossPct, range: 0.5...10, step: 0.5, suffix: "%")
                sliderRow(label: "Take Profit", value: $takeProfitPct, range: 1...20, step: 0.5, suffix: "%")
                sliderRow(label: "ATR Trailing Multiplier", value: $trailingStopATRMultiplier, range: 0.5...5, step: 0.25, suffix: "x")
            }
        }
    }

    // MARK: - Execution

    private var executionCard: some View {
        TCard(title: "Execution", icon: "bolt.fill") {
            VStack(spacing: 12) {
                sliderRow(label: "Slippage", value: $slippageBps, range: 0...30, step: 1, suffix: " bps")
                sliderRow(label: "Fee", value: $feeBps, range: 0...30, step: 1, suffix: " bps")
                sliderRow(label: "Min Edge Over Cost", value: $minEdgeOverCostBps, range: 0...50, step: 1, suffix: " bps")

                HStack {
                    Text("Min Notional")
                        .font(.subheadline)
                    Spacer()
                    TextField("USDT", value: $minNotionalUSDT, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .monospacedDigit()
                    Text("USDT")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - ML Model

    private var mlModelCard: some View {
        TCard(title: "ML Model", icon: "brain.head.profile") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("ML Mode", selection: $mlMode) {
                    Text("CoreML (On-Device)").tag(AppConfig.MLMode.coreML)
                    Text("Python Service (XGBoost)").tag(AppConfig.MLMode.pythonService)
                    Text("DeepSeek (LLM)").tag(AppConfig.MLMode.deepSeek)
                    Text("Ensemble (XGBoost + DeepSeek)").tag(AppConfig.MLMode.ensemble)
                }
                .pickerStyle(.radioGroup)

                switch mlMode {
                case .pythonService:
                    HStack {
                        Text("Python Service URL")
                            .font(.subheadline)
                        Spacer()
                        TextField("http://127.0.0.1:8000", text: $pythonServiceURL)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 280)
                    }
                case .deepSeek:
                    deepSeekSettings
                case .ensemble:
                    HStack {
                        Text("Python Service URL")
                            .font(.subheadline)
                        Spacer()
                        TextField("http://127.0.0.1:8000", text: $pythonServiceURL)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 280)
                    }
                    deepSeekSettings
                case .coreML:
                    Text("Using on-device rule-based model (replace with .mlmodel for production)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var deepSeekSettings: some View {
        VStack(spacing: 10) {
            Picker("DeepSeek Model", selection: $deepSeekModel) {
                Text("deepseek-chat (Fast)").tag("deepseek-chat")
                Text("deepseek-reasoner (Analytical)").tag("deepseek-reasoner")
            }
            HStack {
                Text("Base URL")
                    .font(.subheadline)
                Spacer()
                TextField("https://api.deepseek.com", text: $deepSeekBaseURL)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
            }
        }
    }

    // MARK: - Social Weights

    private var socialWeightsCard: some View {
        TCard(title: "Social Signal Weights", icon: "chart.bar.fill") {
            VStack(spacing: 14) {
                // Auto-tune toggle
                Toggle(isOn: $socialWeightAutoTuning) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Tune Weights (DeepSeek Reasoner)")
                            .font(.subheadline.weight(.medium))
                        Text("Periodically optimizes weights based on market regime, trade outcomes, and social data quality.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .toggleStyle(.switch)
                .tint(TothTheme.accent)

                if socialWeightAutoTuning {
                    VStack(spacing: 8) {
                        sliderRow(label: "Tuning Interval", value: $tuningIntervalCycles, range: 3...50, step: 1, suffix: " cycles")

                        if let lastTuned = appState.lastWeightTuningTimestamp {
                            HStack {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("Last tuned: \(lastTuned, style: .relative) ago")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }

                        Text("Weights will be updated automatically by DeepSeek Reasoner every \(Int(tuningIntervalCycles)) cycles.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 4)
                }

                Divider()

                // Visual weight bar
                HStack(spacing: 2) {
                    let total = socialSentimentWeight + socialGalaxyScoreWeight + socialAltRankWeight + socialDominanceWeight
                    if total > 0 {
                        Rectangle().fill(Color.blue).frame(width: CGFloat(socialSentimentWeight / total) * 300, height: 14)
                        Rectangle().fill(Color.purple).frame(width: CGFloat(socialGalaxyScoreWeight / total) * 300, height: 14)
                        Rectangle().fill(Color.orange).frame(width: CGFloat(socialAltRankWeight / total) * 300, height: 14)
                        Rectangle().fill(Color.green).frame(width: CGFloat(socialDominanceWeight / total) * 300, height: 14)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))

                HStack(spacing: 16) {
                    legendDot(color: .blue, label: "Sentiment")
                    legendDot(color: .purple, label: "Galaxy")
                    legendDot(color: .orange, label: "AltRank")
                    legendDot(color: .green, label: "Dominance")
                }
                .font(.caption2)

                sliderRow(label: "Sentiment", value: $socialSentimentWeight, range: 0...1, step: 0.05, suffix: "", format: "%.2f")
                sliderRow(label: "Galaxy Score", value: $socialGalaxyScoreWeight, range: 0...1, step: 0.05, suffix: "", format: "%.2f")
                sliderRow(label: "AltRank", value: $socialAltRankWeight, range: 0...1, step: 0.05, suffix: "", format: "%.2f")
                sliderRow(label: "Dominance", value: $socialDominanceWeight, range: 0...1, step: 0.05, suffix: "", format: "%.2f")

                Divider()

                sliderRow(label: "Edge Multiplier", value: $socialEdgeMultiplierBps, range: 0...100, step: 5, suffix: " bps")
                sliderRow(label: "Bullish Threshold", value: $socialBullishThreshold, range: 50...90, step: 5, suffix: "")
                sliderRow(label: "Bearish Threshold", value: $socialBearishThreshold, range: 10...50, step: 5, suffix: "")
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).foregroundStyle(.secondary)
        }
    }

    // MARK: - Trading Universe (Task 4)

    private var tradingUniverseCard: some View {
        TCard(title: "Trading Universe", icon: "globe") {
            VStack(spacing: 10) {
                ForEach(symbols.indices, id: \.self) { index in
                    HStack {
                        Text(symbols[index])
                            .font(.system(.body, design: .monospaced))
                        Spacer()
                        Button {
                            removeSymbol(at: index)
                        } label: {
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

                if symbols.isEmpty {
                    Text("At least one trading symbol is required.")
                        .font(.caption)
                        .foregroundStyle(TothTheme.loss)
                }
            }
        }
    }

    private func addSymbol() {
        let cleaned = newSymbol.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard cleaned.hasSuffix("USDT") else {
            saveStatus = .error("Symbol must end with USDT")
            return
        }
        guard !symbols.contains(cleaned) else {
            saveStatus = .error("Duplicate symbol")
            return
        }
        symbols.append(cleaned)
        newSymbol = ""
    }

    private func removeSymbol(at index: Int) {
        guard symbols.count > 1 else {
            saveStatus = .error("Need at least 1 symbol")
            return
        }
        symbols.remove(at: index)
    }

    // MARK: - Notifications

    private var notificationsCard: some View {
        TCard(title: "Notifications", icon: "bell.fill") {
            VStack(alignment: .leading, spacing: 14) {
                Toggle("Enable Notifications", isOn: $notificationsEnabled)
                    .toggleStyle(.switch)
                    .tint(TothTheme.accent)

                GroupBox("Telegram") {
                    VStack(spacing: 8) {
                        secretField(label: "Bot Token", text: $telegramBotToken, revealed: $showTelegramToken, placeholder: "123456:ABC-DEF...")
                        HStack {
                            Text("Chat ID")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField("-100123456789", text: $telegramChatId)
                                .textFieldStyle(.roundedBorder)
                        }
                        Button("Send Test") { sendTestNotification(channel: .telegram) }
                            .buttonStyle(.bordered)
                            .disabled(telegramBotToken.isEmpty || telegramChatId.isEmpty)
                    }
                }

                GroupBox("Discord") {
                    VStack(spacing: 8) {
                        secretField(label: "Webhook URL", text: $discordWebhookURL, revealed: $showDiscordURL, placeholder: "https://discord.com/api/webhooks/...")
                        Button("Send Test") { sendTestNotification(channel: .discord) }
                            .buttonStyle(.bordered)
                            .disabled(discordWebhookURL.isEmpty)
                    }
                }

                if !testNotificationStatus.isEmpty {
                    Text(testNotificationStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func sendTestNotification(channel: NotificationManager.Channel) {
        testNotificationStatus = "Sending..."
        Task {
            let nm: NotificationManager
            switch channel {
            case .telegram:
                nm = NotificationManager(
                    telegramBotToken: telegramBotToken,
                    telegramChatId: telegramChatId
                )
            case .discord:
                nm = NotificationManager(
                    discordWebhookURL: discordWebhookURL
                )
            }
            await nm.send(NotificationManager.NotificationEvent(
                type: .dailySummary,
                title: "Test Notification",
                message: "Toth Trading Terminal is connected.",
                severity: .info
            ))
            testNotificationStatus = "Test sent to \(channel.rawValue)"
        }
    }

    // MARK: - About

    private var aboutCard: some View {
        TCard(title: "About", icon: "info.circle.fill") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Toth Trading Terminal")
                    .font(.subheadline.weight(.semibold))
                Text("This application is for educational and research purposes only. It does not constitute financial advice. Trading cryptocurrencies involves substantial risk of loss. Use at your own risk.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineSpacing(2)
            }
        }
    }

    // MARK: - Shared Components

    private func secretField(
        label: String,
        text: Binding<String>,
        revealed: Binding<Bool>,
        placeholder: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Group {
                    if revealed.wrappedValue {
                        TextField(placeholder, text: text)
                    } else {
                        SecureField(placeholder, text: text)
                    }
                }
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)

                Button {
                    revealed.wrappedValue.toggle()
                } label: {
                    Image(systemName: revealed.wrappedValue ? "eye.slash.fill" : "eye.fill")
                        .foregroundStyle(.tertiary)
                        .frame(width: 28)
                }
                .buttonStyle(.borderless)
                .help(revealed.wrappedValue ? "Hide" : "Reveal")
            }
        }
    }

    private func sliderRow(
        label: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        suffix: String,
        format: String = "%.1f"
    ) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            Slider(value: value, in: range, step: step)
                .frame(width: 180)
            Text("\(String(format: format, value.wrappedValue))\(suffix)")
                .frame(width: 65, alignment: .trailing)
                .font(.subheadline.monospacedDigit())
        }
    }

    // MARK: - Load / Save

    private func loadAll() {
        let config = appState.container.config
        let keychain = appState.container.keychain

        // API keys from Keychain
        binanceApiKey = loadKey(keychain: keychain, key: KeychainStore.binanceApiKey)
        binanceSecret = loadKey(keychain: keychain, key: KeychainStore.binanceApiSecret)
        lunarCrushApiKey = loadKey(keychain: keychain, key: KeychainStore.lunarCrushApiKey)
        deepSeekApiKey = loadKey(keychain: keychain, key: KeychainStore.deepSeekApiKey)
        telegramBotToken = loadKey(keychain: keychain, key: KeychainStore.telegramBotToken)
        discordWebhookURL = loadKey(keychain: keychain, key: KeychainStore.discordWebhookURL)

        // Config values
        environment = config.environment
        mlMode = config.mlMode
        liveTradingEnabled = config.liveTradingEnabled
        lunarCrushEnabled = config.lunarCrushEnabled
        notificationsEnabled = config.notificationsEnabled
        telegramChatId = config.telegramChatId
        pythonServiceURL = config.pythonServiceURL
        deepSeekBaseURL = config.deepSeekBaseURL
        deepSeekModel = config.deepSeekModel
        loopIntervalSeconds = config.loopIntervalSeconds
        trailingStopATRMultiplier = config.trailingStopATRMultiplier
        startingCapitalUSDT = NSDecimalNumber(decimal: config.startingCapitalUSDT).doubleValue

        // Risk
        maxDailyLossPct = NSDecimalNumber(decimal: config.maxDailyLossPct).doubleValue * 100
        maxDrawdownPct = NSDecimalNumber(decimal: config.maxDrawdownPct).doubleValue * 100
        maxPositionPct = NSDecimalNumber(decimal: config.maxPositionPct).doubleValue * 100
        perTradeRiskPct = NSDecimalNumber(decimal: config.perTradeRiskPct).doubleValue * 100
        stopLossPct = NSDecimalNumber(decimal: config.stopLossPct).doubleValue * 100
        takeProfitPct = NSDecimalNumber(decimal: config.takeProfitPct).doubleValue * 100
        slippageBps = NSDecimalNumber(decimal: config.slippageBps).doubleValue
        feeBps = NSDecimalNumber(decimal: config.feeBps).doubleValue
        minNotionalUSDT = NSDecimalNumber(decimal: config.minNotionalUSDT).doubleValue
        minEdgeOverCostBps = NSDecimalNumber(decimal: config.minEdgeOverCostBps).doubleValue

        // Social
        socialSentimentWeight = config.socialSentimentWeight
        socialGalaxyScoreWeight = config.socialGalaxyScoreWeight
        socialAltRankWeight = config.socialAltRankWeight
        socialDominanceWeight = config.socialDominanceWeight
        socialEdgeMultiplierBps = config.socialEdgeMultiplierBps
        socialBullishThreshold = config.socialBullishSentimentThreshold
        socialBearishThreshold = config.socialBearishSentimentThreshold
        socialWeightAutoTuning = config.socialWeightAutoTuning
        tuningIntervalCycles = Double(config.socialWeightTuningIntervalCycles)

        // Symbols
        symbols = config.tradingSymbols
    }

    private func loadKey(keychain: KeychainStore, key: String) -> String {
        guard let data = try? keychain.read(key: key),
              let str = String(data: data, encoding: .utf8) else { return "" }
        return str
    }

    private func saveAll() {
        do {
            let keychain = appState.container.keychain

            // Save API keys to Keychain
            let keyPairs: [(String, String)] = [
                (KeychainStore.binanceApiKey, binanceApiKey),
                (KeychainStore.binanceApiSecret, binanceSecret),
                (KeychainStore.lunarCrushApiKey, lunarCrushApiKey),
                (KeychainStore.deepSeekApiKey, deepSeekApiKey),
                (KeychainStore.telegramBotToken, telegramBotToken),
                (KeychainStore.discordWebhookURL, discordWebhookURL),
            ]
            for (key, value) in keyPairs {
                if !value.isEmpty {
                    try keychain.save(key: key, value: Data(value.utf8))
                }
            }

            // Update config in-place on container
            appState.container.config.environment = environment
            appState.container.config.mlMode = mlMode
            appState.container.config.liveTradingEnabled = liveTradingEnabled
            appState.container.config.lunarCrushEnabled = lunarCrushEnabled
            appState.container.config.notificationsEnabled = notificationsEnabled
            appState.container.config.telegramChatId = telegramChatId
            appState.container.config.pythonServiceURL = pythonServiceURL
            appState.container.config.deepSeekBaseURL = deepSeekBaseURL
            appState.container.config.deepSeekModel = deepSeekModel
            appState.container.config.loopIntervalSeconds = loopIntervalSeconds
            appState.container.config.trailingStopATRMultiplier = trailingStopATRMultiplier
            appState.container.config.startingCapitalUSDT = Decimal(startingCapitalUSDT)

            // Risk (convert from % to fraction)
            appState.container.config.maxDailyLossPct = Decimal(maxDailyLossPct / 100)
            appState.container.config.maxDrawdownPct = Decimal(maxDrawdownPct / 100)
            appState.container.config.maxPositionPct = Decimal(maxPositionPct / 100)
            appState.container.config.perTradeRiskPct = Decimal(perTradeRiskPct / 100)
            appState.container.config.stopLossPct = Decimal(stopLossPct / 100)
            appState.container.config.takeProfitPct = Decimal(takeProfitPct / 100)
            appState.container.config.slippageBps = Decimal(slippageBps)
            appState.container.config.feeBps = Decimal(feeBps)
            appState.container.config.minNotionalUSDT = Decimal(minNotionalUSDT)
            appState.container.config.minEdgeOverCostBps = Decimal(minEdgeOverCostBps)

            // Social
            appState.container.config.socialSentimentWeight = socialSentimentWeight
            appState.container.config.socialGalaxyScoreWeight = socialGalaxyScoreWeight
            appState.container.config.socialAltRankWeight = socialAltRankWeight
            appState.container.config.socialDominanceWeight = socialDominanceWeight
            appState.container.config.socialEdgeMultiplierBps = socialEdgeMultiplierBps
            appState.container.config.socialBullishSentimentThreshold = socialBullishThreshold
            appState.container.config.socialBearishSentimentThreshold = socialBearishThreshold
            appState.container.config.socialWeightAutoTuning = socialWeightAutoTuning
            appState.container.config.socialWeightTuningIntervalCycles = Int(tuningIntervalCycles)

            // Symbols
            appState.container.config.tradingSymbols = symbols

            // Persist to UserDefaults
            appState.container.config.save()

            // Reload coordinator with new config
            appState.reloadCoordinatorAfterSettingsUpdate()

            withAnimation(.easeInOut(duration: 0.3)) { saveStatus = .saved }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                withAnimation(.easeOut(duration: 0.3)) {
                    if saveStatus == .saved { saveStatus = .idle }
                }
            }
        } catch {
            withAnimation { saveStatus = .error("Failed to save: \(error.localizedDescription)") }
        }
    }
}

#Preview("Settings") {
    SettingsView()
        .environmentObject(AppState.preview)
        .frame(width: 740, height: 900)
}
