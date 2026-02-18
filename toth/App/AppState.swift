import Foundation
import Combine
import SwiftUI
import AppKit

@MainActor
final class AppState: ObservableObject {
    enum StartupMode {
        case full
        case uiTest
    }

    @Published var portfolio: Portfolio
    @Published var positions: [Position]
    @Published var openOrders: [Order]
    @Published var metrics: Metrics
    @Published var backtestSummary: BacktestSummary?
    @Published var isBacktesting: Bool
    @Published var isPaperTradingEnabled: Bool
    @Published var userAcknowledgedRisk: Bool
    @Published var liveTradingRequested: Bool
    @Published var lastErrorMessage: String?
    @Published var coordinatorState: TradingCoordinatorState
    @Published var lastCycleAt: Date?
    @Published var lastCycleReason: String
    @Published var lastExpectedCostBps: Double
    @Published var socialDataStatus: String
    @Published var cycleDecisions: [SymbolDecision]
    @Published var webSocketConnected: Bool
    @Published var lastWebSocketCandle: Candle?
    @Published var dailyLossTripped: Bool
    @Published var drawdownTripped: Bool
    @Published var downloadProgress: DataDownloadManager.DownloadProgress?
    @Published var isDownloadingData: Bool
    @Published var latestPrices: [String: Double] = [:]
    @Published var dailyPnLPct: Double = 0.0
    @Published var currentDrawdownPct: Double = 0.0
    @Published var currentRegimes: [String: MarketRegime] = [:]
    @Published var walkForwardResult: WalkForwardResult?
    @Published var isWalkForwardRunning: Bool = false
    @Published var lastWeightTuningTimestamp: Date?
    @Published var logEntries: [AuditLogger.Entry] = []

    var container: DependencyContainer
    private var tradingCoordinator: TradingCoordinator
    private var exportCancellable: AnyCancellable?
    private var wsCancellables = Set<AnyCancellable>()
    private let sseServer = EmbeddedSSEServer()
    private var terminationObserver: Any?

    init(container: DependencyContainer, startupMode: StartupMode = .full) {
        self.container = container
        self.tradingCoordinator = container.tradingCoordinator
        self.portfolio = Portfolio(cashUSDT: container.config.startingCapitalUSDT, positions: [])
        self.positions = []
        self.openOrders = []
        self.metrics = Metrics.empty
        self.backtestSummary = nil
        self.isBacktesting = false
        self.isPaperTradingEnabled = true
        self.userAcknowledgedRisk = false
        self.liveTradingRequested = false
        self.lastErrorMessage = nil
        self.coordinatorState = .stopped
        self.lastCycleAt = nil
        self.lastCycleReason = "No decisions yet"
        self.lastExpectedCostBps = NSDecimalNumber(decimal: container.config.feeBps + container.config.slippageBps).doubleValue
        self.socialDataStatus = "No social data"
        self.cycleDecisions = []
        self.webSocketConnected = false
        self.lastWebSocketCandle = nil
        self.dailyLossTripped = false
        self.drawdownTripped = false
        self.downloadProgress = nil
        self.isDownloadingData = false
        if startupMode == .full {
            restorePortfolioState()
            bindCoordinatorEvents()
            bindStateExporter()
            bindWebSocket()
            registerTerminationHandler()
            sseServer.start()
        }
    }

    var isLiveTradingEnabled: Bool {
        liveTradingRequested && userAcknowledgedRisk
    }

    func toggleLiveTrading(_ enabled: Bool) {
        liveTradingRequested = enabled
        if !userAcknowledgedRisk {
            liveTradingRequested = false
        }
    }

    func runBacktest(candles: [Candle]) {
        guard !isBacktesting else { return }
        isBacktesting = true
        let engine = container.backtestEngine
        Task(priority: .userInitiated) {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try engine.run(candles: candles, strategy: HybridSignalStrategy())
                }.value
                backtestSummary = result
                isBacktesting = false
            } catch {
                lastErrorMessage = "Backtest failed: \(error.localizedDescription)"
                isBacktesting = false
            }
        }
    }

    func runWalkForward(candles: [Candle], mode: WalkForwardMode, folds: Int = 5) {
        guard !isWalkForwardRunning else { return }
        isWalkForwardRunning = true
        let engine = container.walkForwardEngine
        Task(priority: .userInitiated) {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try engine.run(
                        candles: candles,
                        strategy: HybridSignalStrategy(),
                        mode: mode,
                        folds: folds
                    )
                }.value
                walkForwardResult = result
                isWalkForwardRunning = false
            } catch {
                lastErrorMessage = "Walk-forward failed: \(error.localizedDescription)"
                isWalkForwardRunning = false
            }
        }
    }

    func applyPortfolioUpdate(_ portfolio: Portfolio) {
        self.portfolio = portfolio
        self.positions = portfolio.positions
    }

    func startPaperLoop() {
        guard isPaperTradingEnabled else {
            lastErrorMessage = "Paper trading is disabled in Settings."
            return
        }
        container.webSocketClient.connect(symbols: container.config.tradingSymbols)
        tradingCoordinator.start()
    }

    func stopPaperLoop() {
        tradingCoordinator.stop()
        container.webSocketClient.disconnect()
        saveState()
    }

    // MARK: - Logs

    func refreshLogs(limit: Int = 200) {
        Task {
            let entries = await AuditLogger.shared.fetchEntries(limit: limit)
            self.logEntries = entries
        }
    }

    // MARK: - Portfolio Persistence

    func saveState() {
        Task {
            try? await container.store.savePortfolioState(portfolio)
            AppLogger.info("Portfolio state saved")
        }
    }

    func resetPortfolio() {
        let freshPortfolio = Portfolio(cashUSDT: container.config.startingCapitalUSDT, positions: [])
        applyPortfolioUpdate(freshPortfolio)
        Task {
            try? await container.store.deletePortfolioState()
            AppLogger.info("Portfolio reset to starting capital")
        }
    }

    private func restorePortfolioState() {
        Task {
            if let saved = try? await container.store.loadPortfolioState() {
                await MainActor.run {
                    self.portfolio = saved
                    self.positions = saved.positions
                    AppLogger.info("Portfolio restored: \(NSDecimalNumber(decimal: saved.cashUSDT).doubleValue) USDT, \(saved.positions.count) positions")
                }
            }
        }
    }

    private func registerTerminationHandler() {
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // Synchronous-enough save: fire and forget since app is terminating
            Task { @MainActor in
                self.saveState()
            }
        }
    }

    func runPaperCycleOnce() {
        guard isPaperTradingEnabled else {
            lastErrorMessage = "Paper trading is disabled in Settings."
            return
        }
        Task {
            _ = await tradingCoordinator.runOnce()
        }
    }

    func downloadHistoricalData() {
        guard !isDownloadingData else { return }
        isDownloadingData = true
        container.dataDownloadManager.onProgress = { [weak self] progress in
            self?.downloadProgress = progress
            if progress.isComplete {
                self?.isDownloadingData = false
            }
        }
        Task.detached { [container] in
            await container.dataDownloadManager.downloadHistory()
        }
    }

    func downloadCandlesForBacktest(symbol: String) async throws -> [Candle] {
        isDownloadingData = true
        defer { isDownloadingData = false }
        return try await container.dataDownloadManager.downloadForBacktest(symbol: symbol)
    }

    func resetCircuitBreaker() {
        Task {
            let marketEq = NSDecimalNumber(decimal: portfolio.marketEquity(prices: latestPrices)).doubleValue
            await container.riskState.reset(equity: marketEq)
            await MainActor.run {
                self.dailyLossTripped = false
                self.drawdownTripped = false
            }
        }
    }

    func reloadCoordinatorAfterSettingsUpdate() {
        let lunarKey = (try? container.keychain.read(key: "LUNARCRUSH_API_KEY"))
            .flatMap { String(data: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lunarClient = (lunarKey?.isEmpty == false) ? LunarCrushClient(apiKey: lunarKey) : nil
        let shouldResume = coordinatorState == .running
        tradingCoordinator.stop()
        container.webSocketClient.disconnect()
        tradingCoordinator = TradingCoordinator(
            config: container.config,
            marketClient: container.restClient,
            socialClient: lunarClient,
            mlClient: container.mlClient,
            store: container.store,
            engine: container.engine,
            riskState: container.riskState,
            notificationManager: container.config.notificationsEnabled ? container.notificationManager : nil,
            portfolio: portfolio,
            orderManager: container.orderManager,
            weightTuner: container.weightTuner
        )
        bindCoordinatorEvents()
        if shouldResume {
            container.webSocketClient.connect(symbols: container.config.tradingSymbols)
            tradingCoordinator.start()
        }
    }

    static var live: AppState {
        AppState(container: DependencyContainer(config: AppConfig.load()))
    }

    static var uiTest: AppState {
        var config = AppConfig()
        config.liveTradingEnabled = false
        config.lunarCrushEnabled = false
        config.notificationsEnabled = false
        config.tradingSymbols = ["BTCUSDT"]
        return AppState(container: DependencyContainer(config: config), startupMode: .uiTest)
    }

    static var preview: AppState {
        let appState = AppState(container: DependencyContainer())

        // Realistic positions
        let samplePositions = [
            Position(symbol: "BTCUSDT", quantity: 0.002340, averagePrice: 98_432.50, unrealizedPnl: 142.30),
            Position(symbol: "ETHUSDT", quantity: 0.185000, averagePrice: 3_215.80, unrealizedPnl: -18.65),
            Position(symbol: "SOLUSDT", quantity: 4.500000, averagePrice: 178.42, unrealizedPnl: 35.90),
        ]
        appState.portfolio = Portfolio(cashUSDT: 8_645.20, positions: samplePositions)
        appState.positions = samplePositions

        // Metrics
        appState.metrics = Metrics(totalReturnPct: 3.45, sharpeRatio: 1.28, maxDrawdownPct: 2.10, winRatePct: 62.5)

        // Orders
        appState.openOrders = [
            Order(symbol: "BTCUSDT", side: .buy, type: .market, quantity: 0.001200, price: 98_510.00, status: .filled, createdAt: Date().addingTimeInterval(-180)),
            Order(symbol: "ETHUSDT", side: .sell, type: .limit, quantity: 0.050000, price: 3_250.00, status: .new, createdAt: Date().addingTimeInterval(-60)),
            Order(symbol: "SOLUSDT", side: .buy, type: .market, quantity: 2.000000, price: 179.80, status: .filled, createdAt: Date().addingTimeInterval(-3600)),
            Order(symbol: "AVAXUSDT", side: .buy, type: .limit, quantity: 5.500000, price: 38.20, status: .canceled, createdAt: Date().addingTimeInterval(-7200)),
        ]

        // Decisions
        appState.cycleDecisions = [
            SymbolDecision(symbol: "BTCUSDT", signal: .buy, action: .executed, reason: "Strong momentum + social surge", edgeBps: 28.5, expectedCostBps: 15.0, netEdgeBps: 13.5, quantity: 0.001200, price: 98_510.00, regime: .uptrend),
            SymbolDecision(symbol: "ETHUSDT", signal: .hold, action: .skipped, reason: "Insufficient edge over cost", edgeBps: 8.2, expectedCostBps: 15.0, netEdgeBps: -6.8, quantity: 0, price: 3_220.00, regime: .ranging),
            SymbolDecision(symbol: "SOLUSDT", signal: .buy, action: .executed, reason: "RSI bounce + volume spike", edgeBps: 22.0, expectedCostBps: 15.0, netEdgeBps: 7.0, quantity: 2.0, price: 179.80, regime: .uptrend),
            SymbolDecision(symbol: "AVAXUSDT", signal: .sell, action: .rejected, reason: "Risk limit: max daily loss", edgeBps: 18.0, expectedCostBps: 15.0, netEdgeBps: 3.0, quantity: 0, price: 38.50, regime: .highVolatility),
        ]

        // Engine state
        appState.coordinatorState = .running
        appState.lastCycleAt = Date().addingTimeInterval(-45)
        appState.lastCycleReason = "Strong momentum + social surge"
        appState.socialDataStatus = "Fresh (2m ago)"
        appState.lastExpectedCostBps = 15.0

        // Latest prices
        appState.latestPrices = [
            "BTCUSDT": 99_200.00,
            "ETHUSDT": 3_198.50,
            "SOLUSDT": 182.30,
        ]
        appState.dailyPnLPct = 1.25
        appState.currentDrawdownPct = 0.8

        return appState
    }

    static var backtestPreview: AppState {
        let state: AppState = preview
        let curve: [Double] = (0..<100).map { (i: Int) -> Double in
            let base: Double = 10000.0 + Double(i) * 12.4
            let wave: Double = sin(Double(i) / 8.0) * 200.0
            return base + wave
        }
        let t1 = Trade(symbol: "BTCUSDT", side: .buy, quantity: 0.0024, price: 97_800, fee: 0.12)
        let t2 = Trade(symbol: "BTCUSDT", side: .sell, quantity: 0.0024, price: 98_500, fee: 0.12)
        let t3 = Trade(symbol: "ETHUSDT", side: .buy, quantity: 0.15, price: 3_180, fee: 0.08)
        let t4 = Trade(symbol: "ETHUSDT", side: .sell, quantity: 0.15, price: 3_250, fee: 0.08)
        let t5 = Trade(symbol: "SOLUSDT", side: .buy, quantity: 3.0, price: 175.4, fee: 0.05)
        let trades: [Trade] = [t1, t2, t3, t4, t5]
        let metrics = Metrics(totalReturnPct: 12.4, sharpeRatio: 1.65, maxDrawdownPct: 4.8, winRatePct: 58.3)
        state.backtestSummary = BacktestSummary(metrics: metrics, trades: trades, equityCurve: curve)
        return state
    }

    private func bindCoordinatorEvents() {
        tradingCoordinator.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .stateChanged(let state):
                self.coordinatorState = state
            case .cycleFailed(let message):
                self.lastErrorMessage = message
            case .cycleCompleted(let report):
                self.lastCycleAt = report.finishedAt
                self.lastExpectedCostBps = report.expectedCostBps
                self.socialDataStatus = report.socialDataStatus
                self.cycleDecisions = report.decisions
                self.lastCycleReason = report.decisions.first?.reason ?? "Cycle completed, no decisions"
                self.openOrders = report.orders
                if let tuningTs = report.lastWeightTuningTimestamp {
                    self.lastWeightTuningTimestamp = tuningTs
                }
                // Update latest prices and regimes from cycle decisions
                for decision in report.decisions {
                    if decision.price > 0 {
                        self.latestPrices[decision.symbol] = decision.price
                    }
                    self.currentRegimes[decision.symbol] = decision.regime
                }
                self.applyPortfolioUpdate(report.portfolio)
                // Sync circuit breaker state and live risk metrics
                Task {
                    let snap = await self.container.riskState.snapshot()
                    await MainActor.run {
                        self.dailyLossTripped = snap.dailyLossTripped
                        self.drawdownTripped = snap.drawdownTripped
                        // Compute live daily P&L and drawdown
                        let marketEq = NSDecimalNumber(decimal: self.portfolio.marketEquity(prices: self.latestPrices)).doubleValue
                        if snap.startOfDayEquity > 0 {
                            self.dailyPnLPct = ((marketEq - snap.startOfDayEquity) / snap.startOfDayEquity) * 100
                        }
                        if snap.peakEquity > 0 {
                            self.currentDrawdownPct = ((snap.peakEquity - marketEq) / snap.peakEquity) * 100
                        }
                    }
                }
            }
        }
    }

    private func bindWebSocket() {
        container.webSocketClient.connectionStatusSubject
            .receive(on: RunLoop.main)
            .sink { [weak self] connected in
                self?.webSocketConnected = connected
            }
            .store(in: &wsCancellables)

        container.webSocketClient.candleSubject
            .receive(on: RunLoop.main)
            .sink { [weak self] candle in
                self?.lastWebSocketCandle = candle
                // Update latest prices from closed candles
                self?.latestPrices[candle.symbol] = candle.close
            }
            .store(in: &wsCancellables)
    }

    private func bindStateExporter() {
        exportCancellable = objectWillChange
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let snapshot = StateExporter.buildSnapshot(self)
                // File export
                if let data = StateExporter.encodeSnapshot(snapshot) {
                    try? data.write(to: StateExporter.outputURL, options: .atomic)
                }
                // SSE broadcast (compact JSON for streaming)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                if let sseData = try? encoder.encode(snapshot) {
                    self.sseServer.broadcast(jsonData: sseData)
                }
            }
        // Write initial state immediately
        StateExporter.export(self)
    }
}
