import Foundation

struct DependencyContainer {
    var config: AppConfig
    let keychain: KeychainStore
    let signer: BinanceSigner
    let restClient: BinanceRESTClient
    let webSocketClient: BinanceWebSocketClient
    let lunarCrushClient: LunarCrushClient?
    let store: SQLiteStore
    let riskManager: RiskManager
    let riskState: RiskState
    let paperEngine: PaperTradingEngine
    let engine: TradingEngine
    let backtestEngine: BacktestEngine
    let mlClient: MLInferenceClient
    let optimizer: PortfolioOptimizer
    let walkForwardEngine: WalkForwardEngine
    let notificationManager: NotificationManager
    let dataDownloadManager: DataDownloadManager
    let orderManager: OrderManager
    let weightTuner: SocialWeightTuner?
    let tradingCoordinator: TradingCoordinator

    init(config: AppConfig = AppConfig()) {
        self.config = config
        self.keychain = KeychainStore()
        self.signer = BinanceSigner()
        let rateLimiter = RateLimiter(maxTokens: 1200, refillIntervalSeconds: 60)
        self.restClient = BinanceRESTClient(config: config, signer: signer, rateLimiter: rateLimiter, keychain: keychain)
        self.webSocketClient = BinanceWebSocketClient(config: config)
        let lunarKey = (try? keychain.read(key: "LUNARCRUSH_API_KEY")).flatMap { data in
            String(data: data, encoding: .utf8)
        }?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lunarKey, !lunarKey.isEmpty {
            self.lunarCrushClient = LunarCrushClient(apiKey: lunarKey)
        } else {
            self.lunarCrushClient = nil
        }
        self.store = SQLiteStore()
        let limits = RiskLimits(
            maxPositionPct: config.maxPositionPct,
            maxDailyLossPct: config.maxDailyLossPct,
            maxDrawdownPct: config.maxDrawdownPct,
            perTradeRiskPct: config.perTradeRiskPct,
            stopLossPct: config.stopLossPct,
            takeProfitPct: config.takeProfitPct,
            minNotionalUSDT: config.minNotionalUSDT
        )
        self.riskManager = RiskManager(limits: limits)
        self.riskState = RiskState(
            maxDailyLossPct: config.maxDailyLossPct,
            maxDrawdownPct: config.maxDrawdownPct,
            initialEquity: NSDecimalNumber(decimal: config.startingCapitalUSDT).doubleValue
        )
        self.paperEngine = PaperTradingEngine(riskManager: riskManager, slippageBps: config.slippageBps, feeBps: config.feeBps)

        // Engine selection: paper (default) or real (requires explicit liveTradingEnabled)
        if config.liveTradingEnabled {
            self.engine = RealTradingEngine(restClient: restClient, riskManager: riskManager)
        } else {
            self.engine = PaperTradingEngineAdapter(paperEngine: paperEngine)
        }

        self.backtestEngine = BacktestEngine(
            paperEngine: paperEngine,
            seed: config.backtestSeed,
            startingCapitalUSDT: config.startingCapitalUSDT,
            minOrderNotionalUSDT: config.minNotionalUSDT,
            perTradeRiskPct: config.perTradeRiskPct
        )
        self.walkForwardEngine = WalkForwardEngine(backtestEngine: backtestEngine)
        self.optimizer = MeanVarianceOptimizer(maxPositionPct: config.maxPositionPct)

        // ML client selection
        let deepSeekKey = (try? keychain.read(key: "DEEPSEEK_API_KEY")).flatMap { data in
            String(data: data, encoding: .utf8)
        }?.trimmingCharacters(in: .whitespacesAndNewlines)

        let pythonClient = PythonServiceClient(baseURL: URL(string: config.pythonServiceURL)!)
        let deepSeekClient: DeepSeekSignalClient? = {
            guard let key = deepSeekKey, !key.isEmpty else { return nil }
            return DeepSeekSignalClient(
                apiKey: key,
                baseURL: config.deepSeekBaseURL,
                model: config.deepSeekModel
            )
        }()

        switch config.mlMode {
        case .coreML:
            self.mlClient = CoreMLInferenceClient()
        case .pythonService:
            self.mlClient = pythonClient
        case .deepSeek:
            self.mlClient = deepSeekClient ?? CoreMLInferenceClient()
        case .ensemble:
            if let ds = deepSeekClient {
                self.mlClient = EnsembleClient(primary: pythonClient, secondary: ds)
            } else {
                self.mlClient = pythonClient
            }
        }

        // Notification manager
        let telegramToken = (try? keychain.read(key: KeychainStore.telegramBotToken)).flatMap { data in
            String(data: data, encoding: .utf8)
        }?.trimmingCharacters(in: .whitespacesAndNewlines)
        let discordURL = (try? keychain.read(key: KeychainStore.discordWebhookURL)).flatMap { data in
            String(data: data, encoding: .utf8)
        }?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.notificationManager = NotificationManager(
            telegramBotToken: (telegramToken?.isEmpty == false) ? telegramToken : nil,
            telegramChatId: config.telegramChatId.isEmpty ? nil : config.telegramChatId,
            discordWebhookURL: (discordURL?.isEmpty == false) ? discordURL : nil
        )

        self.dataDownloadManager = DataDownloadManager(marketClient: restClient, store: store, config: config)
        self.orderManager = OrderManager(
            restClient: config.liveTradingEnabled ? restClient : nil,
            store: store,
            notificationManager: config.notificationsEnabled ? notificationManager : nil
        )

        // Social weight auto-tuner (uses DeepSeek Reasoner model, same API key)
        if let dsKey = deepSeekKey, !dsKey.isEmpty {
            self.weightTuner = SocialWeightTuner(apiKey: dsKey, baseURL: config.deepSeekBaseURL)
        } else {
            self.weightTuner = nil
        }

        self.tradingCoordinator = TradingCoordinator(
            config: config,
            marketClient: restClient,
            socialClient: lunarCrushClient,
            mlClient: mlClient,
            store: store,
            engine: engine,
            riskState: riskState,
            notificationManager: config.notificationsEnabled ? notificationManager : nil,
            orderManager: orderManager,
            weightTuner: weightTuner
        )
    }
}
