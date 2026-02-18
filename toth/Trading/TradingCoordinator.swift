import Foundation

protocol MarketDataClientProtocol {
    func fetchPriceTicker(symbol: String) async throws -> PriceTicker
    func fetchExchangeFilters(symbol: String) async throws -> ExchangeSymbolFilters
    func fetchKlines(symbol: String, interval: String, limit: Int, startTime: Int64?, endTime: Int64?) async throws -> [Candle]
}

protocol SocialDataClientProtocol {
    func fetchSnapshot(symbols: [String]) async throws -> [SocialSignalSnapshot]
    func resolveFreshSnapshots(
        fetched: [SocialSignalSnapshot],
        persisted: [String: SocialSignalSnapshot],
        stalenessThresholdSeconds: TimeInterval,
        referenceTime: Date
    ) -> [String: SocialSignalSnapshot]
}

protocol TradingStoreProtocol: Sendable {
    func upsertCandles(_ candles: [Candle], timeframe: String) async throws
    func loadCandles(symbol: String, timeframe: String, limit: Int) async throws -> [Candle]
    func upsertSocialMetrics(_ snapshots: [SocialSignalSnapshot]) async throws
    func loadLatestSocialMetric(symbol: String) async throws -> SocialSignalSnapshot?
    func loadSocialMetrics(symbol: String, limit: Int) async throws -> [SocialSignalSnapshot]
    func upsertOrder(_ order: Order) async throws
    func insertTrade(_ trade: Trade) async throws
}

extension BinanceRESTClient: MarketDataClientProtocol {}
extension LunarCrushClient: SocialDataClientProtocol {}
extension SQLiteStore: TradingStoreProtocol {}

enum TradingCoordinatorState: String, Hashable, Sendable {
    case stopped
    case running
}

enum SymbolDecisionAction: String, Hashable, Sendable {
    case executed
    case skipped
    case rejected
}

struct SymbolDecision: Hashable, Sendable {
    let symbol: String
    let signal: MLSignal
    let action: SymbolDecisionAction
    let reason: String
    let edgeBps: Double
    let expectedCostBps: Double
    let netEdgeBps: Double
    let quantity: Double
    let price: Double
    let regime: MarketRegime
}

struct TradingCycleReport: Hashable, Sendable {
    let startedAt: Date
    let finishedAt: Date
    let decisions: [SymbolDecision]
    let orders: [Order]
    let executedTrades: [Trade]
    let expectedCostBps: Double
    let socialDataStatus: String
    let portfolio: Portfolio
    let pendingOrderCount: Int
    let reconciliationDiscrepancies: Int
    let lastWeightTuningTimestamp: Date?

    init(
        startedAt: Date, finishedAt: Date, decisions: [SymbolDecision], orders: [Order],
        executedTrades: [Trade], expectedCostBps: Double, socialDataStatus: String, portfolio: Portfolio,
        pendingOrderCount: Int = 0, reconciliationDiscrepancies: Int = 0,
        lastWeightTuningTimestamp: Date? = nil
    ) {
        self.startedAt = startedAt; self.finishedAt = finishedAt; self.decisions = decisions
        self.orders = orders; self.executedTrades = executedTrades; self.expectedCostBps = expectedCostBps
        self.socialDataStatus = socialDataStatus; self.portfolio = portfolio
        self.pendingOrderCount = pendingOrderCount
        self.reconciliationDiscrepancies = reconciliationDiscrepancies
        self.lastWeightTuningTimestamp = lastWeightTuningTimestamp
    }
}

enum TradingCoordinatorEvent: Sendable {
    case stateChanged(TradingCoordinatorState)
    case cycleCompleted(TradingCycleReport)
    case cycleFailed(String)
}

struct SymbolAnalysis: Sendable {
    let symbol: String
    let signal: MLSignal
    let spotPrice: Double
    let edgeBps: Double
    let gate: ExecutionGateDecision
    let filters: ExchangeSymbolFilters
    let candles: [Candle]
    let social: SocialSignalSnapshot?
    let regime: MarketRegime
}

final class TradingCoordinator {
    var onEvent: (@MainActor (TradingCoordinatorEvent) -> Void)?

    private var config: AppConfig
    private let marketClient: MarketDataClientProtocol
    private let socialClient: SocialDataClientProtocol?
    private let mlClient: MLInferenceClient
    private let store: TradingStoreProtocol
    private let engine: TradingEngine
    private let riskState: RiskState?
    private let notificationManager: NotificationManager?
    private let featureEngineering: FeatureEngineering
    private let executionGate: ExecutionGate
    private let regimeDetector: RegimeDetector
    private let multiTimeframeAnalyzer: MultiTimeframeAnalyzer
    let orderManager: OrderManager
    private let reconciler: PortfolioReconciler
    private let weightTuner: SocialWeightTuner?

    private var loopTask: Task<Void, Never>?
    private var exchangeFiltersCache: [String: ExchangeSymbolFilters] = [:]
    private var inMemoryPortfolio: Portfolio
    private let isRunningCycle = NSLock()
    private var _isRunningCycleFlag = false
    private var cycleCount: Int = 0
    private var lastTuningCycle: Int = 0
    private var lastTuningTimestamp: Date?

    init(
        config: AppConfig,
        marketClient: MarketDataClientProtocol,
        socialClient: SocialDataClientProtocol?,
        mlClient: MLInferenceClient,
        store: TradingStoreProtocol,
        engine: TradingEngine,
        riskState: RiskState? = nil,
        notificationManager: NotificationManager? = nil,
        featureEngineering: FeatureEngineering = FeatureEngineering(),
        portfolio: Portfolio? = nil,
        orderManager: OrderManager? = nil,
        weightTuner: SocialWeightTuner? = nil
    ) {
        self.config = config
        self.marketClient = marketClient
        self.socialClient = socialClient
        self.mlClient = mlClient
        self.store = store
        self.engine = engine
        self.riskState = riskState
        self.notificationManager = notificationManager
        self.featureEngineering = featureEngineering
        self.regimeDetector = RegimeDetector()
        self.multiTimeframeAnalyzer = MultiTimeframeAnalyzer()
        self.reconciler = PortfolioReconciler()
        self.weightTuner = weightTuner
        self.executionGate = ExecutionGate(
            feeBps: config.feeBps,
            slippageBps: config.slippageBps,
            minEdgeOverCostBps: config.minEdgeOverCostBps
        )
        self.inMemoryPortfolio = portfolio ?? Portfolio(cashUSDT: config.startingCapitalUSDT, positions: [])
        self.orderManager = orderManager ?? OrderManager(
            restClient: config.liveTradingEnabled ? (marketClient as? BinanceRESTClient) : nil,
            store: store,
            notificationManager: notificationManager
        )
    }

    func start() {
        guard loopTask == nil else { return }
        emit(.stateChanged(.running))

        loopTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                _ = await self.runOnce()
                let delayNs = UInt64(max(1, self.config.loopIntervalSeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: delayNs)
            }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        emit(.stateChanged(.stopped))
    }

    @discardableResult
    func runOnce(referenceTime: Date = Date()) async -> TradingCycleReport {
        let startedAt = referenceTime
        let fallback = TradingCycleReport(
            startedAt: startedAt,
            finishedAt: Date(),
            decisions: [],
            orders: [],
            executedTrades: [],
            expectedCostBps: executionGate.expectedCostBps(),
            socialDataStatus: "No social data",
            portfolio: inMemoryPortfolio
        )

        // Atomic reentrancy guard
        let acquired = isRunningCycle.withLock {
            if _isRunningCycleFlag { return false }
            _isRunningCycleFlag = true
            return true
        }
        guard acquired else { return fallback }
        defer {
            isRunningCycle.withLock { _isRunningCycleFlag = false }
        }

        // Circuit breaker check
        if let riskState {
            let currentEquity = NSDecimalNumber(decimal: inMemoryPortfolio.equityUSDT).doubleValue
            let check = await riskState.checkCircuitBreakers(currentEquity: currentEquity)
            if !check.allowed {
                AppLogger.warn("Circuit breaker tripped: \(check.reason)")
                AppLogger.audit(category: "circuit_breaker", message: "Trading halted", data: [
                    "reason": check.reason,
                    "equity": String(format: "%.2f", currentEquity)
                ])
                if let nm = notificationManager {
                    Task {
                        await nm.send(NotificationManager.NotificationEvent(
                            type: .circuitBreaker,
                            title: "TRADING HALTED",
                            message: "Reason: \(check.reason)\nEquity: $\(String(format: "%.2f", currentEquity))",
                            severity: .critical
                        ))
                    }
                }
                let trippedReport = TradingCycleReport(
                    startedAt: startedAt,
                    finishedAt: Date(),
                    decisions: [],
                    orders: [],
                    executedTrades: [],
                    expectedCostBps: executionGate.expectedCostBps(),
                    socialDataStatus: check.reason,
                    portfolio: inMemoryPortfolio
                )
                emit(.cycleCompleted(trippedReport))
                return trippedReport
            }
        }

        cycleCount += 1

        // Social weight auto-tuning via DeepSeek Reasoner (skip when LunarCrush disabled)
        if config.lunarCrushEnabled,
           config.socialWeightAutoTuning,
           let tuner = weightTuner,
           cycleCount - lastTuningCycle >= config.socialWeightTuningIntervalCycles {
            await performWeightTuning(tuner: tuner, referenceTime: referenceTime)
        }

        var decisions: [SymbolDecision] = []
        var orders: [Order] = []
        var executedTrades: [Trade] = []
        var socialStatus = "Social disabled"
        var reconciliationDiscrepancyCount = 0
        let now = referenceTime
        let stopLossPct = NSDecimalNumber(decimal: config.stopLossPct).doubleValue
        let takeProfitPct = NSDecimalNumber(decimal: config.takeProfitPct).doubleValue

        // OMS: Poll pending orders for fills from previous cycle
        let pollResult = await orderManager.pollPendingOrders(portfolio: inMemoryPortfolio, referenceTime: now)
        if !pollResult.updates.isEmpty {
            inMemoryPortfolio = pollResult.portfolio
            for update in pollResult.updates {
                AppLogger.info("OMS update: \(update.order.symbol) → \(update.status.rawValue) — \(update.reason)")
            }
        }

        // OMS: Cancel stale orders that exceeded timeout
        let staleUpdates = await orderManager.cancelStaleOrders(referenceTime: now)
        for update in staleUpdates {
            AppLogger.info("OMS stale cancel: \(update.order.symbol) — \(update.reason)")
        }

        // Phase 0: Check open positions for trailing SL / TP exits
        let atrMultiplier = config.trailingStopATRMultiplier
        let symbolsWithOpenPosition = inMemoryPortfolio.positions
            .filter { $0.quantity > 0 }
            .map(\.symbol)
        for symbol in symbolsWithOpenPosition {
            guard let posIdx = inMemoryPortfolio.positions.firstIndex(where: { $0.symbol == symbol && $0.quantity > 0 }) else {
                continue
            }
            let position = inMemoryPortfolio.positions[posIdx]
            do {
                let ticker = try await marketClient.fetchPriceTicker(symbol: position.symbol)
                guard let currentPrice = Double(ticker.price), currentPrice > 0 else { continue }

                // Update high-water mark if price rose
                if currentPrice > position.highWaterMark {
                    inMemoryPortfolio.positions[posIdx].highWaterMark = currentPrice
                }
                let hwm = inMemoryPortfolio.positions[posIdx].highWaterMark

                // Trailing stop: computed from HWM, not entry price
                // If entryATR is available (> 0), use ATR-based trailing offset
                // Otherwise fall back to fixed stopLossPct from HWM
                let trailingSL: Double
                if position.entryATR > 0 {
                    trailingSL = hwm - (position.entryATR * atrMultiplier)
                } else {
                    trailingSL = hwm * (1.0 - stopLossPct)
                }

                let tpPrice = position.averagePrice * (1.0 + takeProfitPct)

                var exitReason: String?
                if currentPrice <= trailingSL {
                    exitReason = "Trailing stop triggered at \(String(format: "%.2f", currentPrice)) (HWM: \(String(format: "%.2f", hwm)), SL: \(String(format: "%.2f", trailingSL)))"
                } else if currentPrice >= tpPrice {
                    exitReason = "Take-profit triggered at \(String(format: "%.2f", currentPrice)) (TP: \(String(format: "%.2f", tpPrice)))"
                }

                if let reason = exitReason {
                    let filters = try await marketClient.fetchExchangeFilters(symbol: position.symbol)
                    let exitQty = filters.normalizeQuantity(position.quantity)
                    guard exitQty > 0 else { continue }

                    var exitOrder = Order(
                        symbol: position.symbol,
                        side: .sell,
                        type: .market,
                        quantity: exitQty,
                        price: currentPrice,
                        status: .new,
                        createdAt: now
                    )

                    if let execution = try await engine.executeTrade(
                        order: exitOrder,
                        portfolio: inMemoryPortfolio,
                        lastPrice: currentPrice,
                        executedAt: now
                    ) {
                        inMemoryPortfolio = execution.0
                        exitOrder.status = .filled
                        try? await store.upsertOrder(exitOrder)
                        try? await store.insertTrade(execution.1)
                        orders.append(exitOrder)
                        executedTrades.append(execution.1)
                        decisions.append(SymbolDecision(
                            symbol: position.symbol,
                            signal: .sell,
                            action: .executed,
                            reason: reason,
                            edgeBps: 0,
                            expectedCostBps: executionGate.expectedCostBps(),
                            netEdgeBps: 0,
                            quantity: exitQty,
                            price: currentPrice,
                            regime: .transitioning
                        ))
                        if let nm = notificationManager {
                            let sym = position.symbol
                            let r = reason
                            Task { await nm.send(NotificationManager.NotificationEvent(
                                type: .exitTriggered,
                                title: "EXIT \(sym)",
                                message: r,
                                severity: .warning
                            )) }
                        }
                        AppLogger.info("EXIT: \(position.symbol) — \(reason)")
                        AppLogger.audit(category: "exit", message: reason, data: [
                            "symbol": position.symbol,
                            "quantity": String(format: "%.6f", exitQty),
                            "price": String(format: "%.4f", currentPrice),
                            "avgEntry": String(format: "%.4f", position.averagePrice),
                            "hwm": String(format: "%.4f", hwm),
                            "trailingSL": String(format: "%.4f", trailingSL)
                        ])
                    }
                }
            } catch {
                AppLogger.warn("SL/TP check failed for \(position.symbol): \(error.localizedDescription)")
            }
        }

        // Update risk state after exits
        if let riskState, !executedTrades.isEmpty {
            let postExitEquity = NSDecimalNumber(decimal: inMemoryPortfolio.equityUSDT).doubleValue
            await riskState.updatePeakEquity(postExitEquity)
        }

        var freshSocial: [String: SocialSignalSnapshot] = [:]
        if config.lunarCrushEnabled {
            if socialClient == nil {
                socialStatus = "LunarCrush enabled, no API key"
            } else {
                do {
                    freshSocial = try await freshSocialMap(referenceTime: now)
                    socialStatus = "Fresh: \(freshSocial.count)/\(config.tradingSymbols.count)"
                } catch {
                    socialStatus = "Social unavailable (neutral fallback)"
                    AppLogger.warn("LunarCrush fallback: \(error.localizedDescription)")
                }
            }
        } else {
            socialStatus = "LunarCrush disabled"
        }

        // Prune old data periodically (256GB SSD optimization)
        if let sqliteStore = store as? SQLiteStore {
            do {
                try await sqliteStore.pruneOldData(referenceTime: now)
            } catch {
                AppLogger.warn("Data pruning failed: \(error.localizedDescription)")
            }
        }

        // Phase 1: Parallel analysis (network I/O + features + ML on M4 multi-core)
        // Skip symbols that have pending orders to avoid doubling up
        let pendingSymbols = await Set(orderManager.allPending().map(\.order.symbol))
        let symbolsToAnalyze = config.tradingSymbols.filter { !pendingSymbols.contains($0) }
        if !pendingSymbols.isEmpty {
            AppLogger.info("OMS: Skipping analysis for \(pendingSymbols.count) symbols with pending orders")
        }

        let analyses = await withTaskGroup(of: SymbolAnalysis?.self) { group in
            for symbol in symbolsToAnalyze {
                let social = freshSocial[symbol]
                group.addTask {
                    await self.analyzeSymbol(symbol: symbol, social: social, referenceTime: now)
                }
            }
            var results: [SymbolAnalysis] = []
            for await analysis in group {
                if let analysis { results.append(analysis) }
            }
            return results
        }

        // Phase 2: Sequential execution via OrderManager (portfolio mutation must be serial)
        for analysis in analyses {
            let result = await executeAnalysis(analysis, referenceTime: now)
            decisions.append(result.decision)
            if let order = result.order {
                orders.append(order)
            }
            if let trade = result.trade {
                executedTrades.append(trade)
            }
        }

        // Update peak equity after execution
        if let riskState {
            let postEquity = NSDecimalNumber(decimal: inMemoryPortfolio.equityUSDT).doubleValue
            await riskState.updatePeakEquity(postEquity)
        }

        // Portfolio reconciliation: every N cycles in live mode
        if config.liveTradingEnabled,
           cycleCount % config.reconciliationIntervalCycles == 0,
           let restClient = marketClient as? BinanceRESTClient {
            do {
                let result = try await reconciler.reconcile(
                    portfolio: inMemoryPortfolio,
                    restClient: restClient,
                    tradingSymbols: config.tradingSymbols,
                    tolerancePct: config.reconciliationTolerancePct
                )
                reconciliationDiscrepancyCount = result.discrepancies.count
                if !result.discrepancies.isEmpty {
                    for d in result.discrepancies {
                        AppLogger.audit(category: "reconciliation", message: "Discrepancy: \(d.symbol) \(d.field)", data: [
                            "expected": String(format: "%.6f", d.expected),
                            "actual": String(format: "%.6f", d.actual),
                            "delta": String(format: "%.6f", d.delta)
                        ])
                    }
                    // Check for large discrepancy → halt
                    let maxDiscrepancy = result.discrepancies.map { d in
                        guard d.expected > 0 else { return abs(d.delta) }
                        return abs(d.delta / d.expected) * 100
                    }.max() ?? 0
                    if maxDiscrepancy > config.reconciliationHaltThresholdPct {
                        AppLogger.error("Reconciliation: Large discrepancy (\(String(format: "%.1f", maxDiscrepancy))%) — halting")
                        if let nm = notificationManager {
                            Task { await nm.send(NotificationManager.NotificationEvent(
                                type: .accountSync,
                                title: "RECONCILIATION HALT",
                                message: "Portfolio discrepancy exceeds \(String(format: "%.1f", config.reconciliationHaltThresholdPct))%\nMax delta: \(String(format: "%.1f", maxDiscrepancy))%",
                                severity: .critical
                            )) }
                        }
                        if let riskState {
                            await riskState.engageStickyHalt(reason: "Portfolio reconciliation discrepancy: \(String(format: "%.1f", maxDiscrepancy))%")
                        }
                    } else {
                        // Apply reconciled portfolio for minor discrepancies
                        inMemoryPortfolio = result.reconciledPortfolio
                        if let nm = notificationManager {
                            Task { await nm.send(NotificationManager.NotificationEvent(
                                type: .accountSync,
                                title: "Portfolio Reconciled",
                                message: "\(result.discrepancies.count) discrepancies corrected",
                                severity: .warning
                            )) }
                        }
                    }
                }
            } catch {
                AppLogger.warn("Portfolio reconciliation failed: \(error.localizedDescription)")
            }
        }

        let currentPendingCount = await orderManager.pendingCount()
        let report = TradingCycleReport(
            startedAt: startedAt,
            finishedAt: Date(),
            decisions: decisions,
            orders: orders,
            executedTrades: executedTrades,
            expectedCostBps: executionGate.expectedCostBps(),
            socialDataStatus: socialStatus,
            portfolio: inMemoryPortfolio,
            pendingOrderCount: currentPendingCount,
            reconciliationDiscrepancies: reconciliationDiscrepancyCount,
            lastWeightTuningTimestamp: lastTuningTimestamp
        )

        // Audit log: cycle summary
        let execCount = decisions.filter { $0.action == .executed }.count
        let skipCount = decisions.filter { $0.action == .skipped }.count
        let rejectCount = decisions.filter { $0.action == .rejected }.count
        AppLogger.audit(category: "cycle", message: "Cycle completed", data: [
            "decisions": "\(decisions.count)",
            "executed": "\(execCount)",
            "skipped": "\(skipCount)",
            "rejected": "\(rejectCount)",
            "trades": "\(executedTrades.count)",
            "equity": String(format: "%.2f", NSDecimalNumber(decimal: inMemoryPortfolio.equityUSDT).doubleValue),
            "social": socialStatus
        ])

        // Audit log: individual decisions
        for d in decisions {
            AppLogger.audit(category: "decision", message: "\(d.symbol) \(d.signal.rawValue) → \(d.action.rawValue)", data: [
                "symbol": d.symbol,
                "signal": d.signal.rawValue,
                "action": d.action.rawValue,
                "regime": d.regime.rawValue,
                "edgeBps": String(format: "%.1f", d.edgeBps),
                "netEdgeBps": String(format: "%.1f", d.netEdgeBps),
                "reason": d.reason
            ])
        }

        emit(.cycleCompleted(report))
        return report
    }

    func portfolio() -> Portfolio {
        inMemoryPortfolio
    }

    private func freshSocialMap(referenceTime: Date) async throws -> [String: SocialSignalSnapshot] {
        guard config.lunarCrushEnabled, let socialClient else {
            return [:]
        }

        let requested = config.tradingSymbols.map(tradingToSocialSymbol)
        let fetched = try await socialClient.fetchSnapshot(symbols: requested)
            .map { toTradingSymbol(snapshot: $0) }

        if !fetched.isEmpty {
            try await store.upsertSocialMetrics(fetched)
        }

        var persisted: [String: SocialSignalSnapshot] = [:]
        for symbol in config.tradingSymbols {
            if let latest = try await store.loadLatestSocialMetric(symbol: symbol) {
                persisted[symbol] = latest
            }
        }

        return socialClient.resolveFreshSnapshots(
            fetched: fetched,
            persisted: persisted,
            stalenessThresholdSeconds: config.socialStalenessThresholdSeconds,
            referenceTime: referenceTime
        )
    }

    /// Parallel-safe: network I/O + feature computation + ML prediction. No portfolio mutation.
    private func analyzeSymbol(
        symbol: String,
        social: SocialSignalSnapshot?,
        referenceTime: Date
    ) async -> SymbolAnalysis? {
        do {
            let ticker = try await marketClient.fetchPriceTicker(symbol: symbol)
            guard let spotPrice = Double(ticker.price), spotPrice > 0 else {
                AppLogger.warn("Invalid price for \(symbol): \(ticker.price)")
                return nil
            }

            try await persistHourlyCandle(symbol: symbol, spotPrice: spotPrice, referenceTime: referenceTime)
            let candles = try await store.loadCandles(symbol: symbol, timeframe: config.timeFrame, limit: 300)
            guard candles.count >= 35 else {
                AppLogger.info("Insufficient candles for \(symbol): \(candles.count)/35")
                return nil
            }

            let socialHistory = try await store.loadSocialMetrics(symbol: symbol, limit: 96)
            guard let features = featureEngineering.computeFeatures(candles: candles, socialSnapshots: socialHistory).last else {
                return nil
            }

            let regime = regimeDetector.classify(candles: candles)

            // Build MarketContext for DeepSeek / Ensemble
            let closes = candles.map(\.close)
            let highs = candles.map(\.high)
            let lows = candles.map(\.low)
            let rsis = TechnicalIndicators.rsiSeries(closes: closes, period: 14)
            let macdLine = TechnicalIndicators.macdSeries(closes: closes, fast: 12, slow: 26)
            let atrs = TechnicalIndicators.atrSeries(highs: highs, lows: lows, closes: closes, period: 14)
            let vols = TechnicalIndicators.volatilitySeries(highs: highs, lows: lows, closes: closes)

            let existingPos = inMemoryPortfolio.positions.first(where: { $0.symbol == symbol && $0.quantity > 0 })
            let positionPnlPct: Double? = existingPos.map { pos in
                guard pos.averagePrice > 0 else { return 0 }
                return ((spotPrice - pos.averagePrice) / pos.averagePrice) * 100
            }

            let marketContext = MarketContext(
                symbol: symbol,
                spotPrice: spotPrice,
                rsiLatest: rsis.last ?? 50,
                macdHistogram: macdLine.last ?? 0,
                atr14: atrs.last ?? 0,
                volatility20: vols.last ?? 0,
                regime: regime,
                socialSentiment: social?.sentiment,
                socialGalaxyScore: social?.galaxyScore,
                hasPosition: existingPos != nil,
                positionSide: existingPos != nil ? "LONG" : nil,
                positionPnlPct: positionPnlPct
            )

            // Use ensemble with context if available, otherwise standard predict
            let prediction: MLPrediction
            if let ensemble = mlClient as? EnsembleClient {
                prediction = try await ensemble.predict(features: features, context: marketContext)
            } else if let deepSeek = mlClient as? DeepSeekSignalClient {
                prediction = try await deepSeek.predict(context: marketContext)
            } else {
                prediction = try await mlClient.predict(features: features)
            }
            guard prediction.signal != .hold else { return nil }
            let signal = prediction.signal
            // Confidence-weighted edge: higher confidence → stronger edge signal
            let confidenceMultiplier = 0.5 + (prediction.confidence * 0.5) // Range: 0.5 - 1.0
            let rawEdge = estimateEdgeBps(signal: signal, candles: candles, social: social, regime: regime)

            // HTF confirmation: load higher-timeframe candles for trend alignment
            let htfInterval = MultiTimeframeAnalyzer.higherTimeframe(for: config.timeFrame)
            let htfCandles = (try? await store.loadCandles(symbol: symbol, timeframe: htfInterval, limit: 100)) ?? []
            let htfConfirmation = multiTimeframeAnalyzer.analyze(htfCandles: htfCandles, ltfSignal: signal, ltfRegime: regime)
            let edgeBps = rawEdge * confidenceMultiplier * htfConfirmation.multiplier
            let gate = executionGate.evaluate(edgeBps: edgeBps)
            let filters = try await marketClient.fetchExchangeFilters(symbol: symbol)

            return SymbolAnalysis(
                symbol: symbol,
                signal: signal,
                spotPrice: spotPrice,
                edgeBps: edgeBps,
                gate: gate,
                filters: filters,
                candles: candles,
                social: social,
                regime: regime
            )
        } catch {
            AppLogger.warn("Analyze \(symbol) failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Sequential: mutates portfolio. Must be called serially.
    private func executeAnalysis(
        _ analysis: SymbolAnalysis,
        referenceTime: Date
    ) async -> (decision: SymbolDecision, order: Order?, trade: Trade?) {
        let symbol = analysis.symbol
        let signal = analysis.signal
        let spotPrice = analysis.spotPrice
        let edgeBps = analysis.edgeBps
        let gate = analysis.gate
        let regime = analysis.regime

        guard gate.isAllowed else {
            return (
                decision: SymbolDecision(
                    symbol: symbol, signal: signal, action: .skipped, reason: gate.reason,
                    edgeBps: edgeBps, expectedCostBps: gate.expectedCostBps, netEdgeBps: gate.netEdgeBps,
                    quantity: 0, price: spotPrice, regime: regime
                ),
                order: nil, trade: nil
            )
        }

        let filters = analysis.filters
        let side: OrderSide = signal == .buy ? .buy : .sell
        let normalizedPrice = filters.normalizePrice(spotPrice)
        let quantity = suggestedQuantity(symbol: symbol, side: side, price: normalizedPrice, filters: filters, candles: analysis.candles)

        guard quantity > 0, filters.isTradable(quantity: quantity, price: normalizedPrice) else {
            return (
                decision: SymbolDecision(
                    symbol: symbol, signal: signal, action: .skipped,
                    reason: "Invalid quantity or blocked by filters",
                    edgeBps: edgeBps, expectedCostBps: gate.expectedCostBps, netEdgeBps: gate.netEdgeBps,
                    quantity: quantity, price: normalizedPrice, regime: regime
                ),
                order: nil, trade: nil
            )
        }

        let order = Order(
            symbol: symbol, side: side, type: .market,
            quantity: quantity, price: normalizedPrice,
            status: .new, createdAt: referenceTime
        )

        do {
            let result = try await orderManager.submit(
                order, portfolio: inMemoryPortfolio,
                lastPrice: normalizedPrice, engine: engine,
                referenceTime: referenceTime
            )

            switch result {
            case .filled(let updatedPortfolio, let trade):
                inMemoryPortfolio = updatedPortfolio

                // Record entryATR on buy so trailing stop can use it
                if side == .buy, let posIdx = inMemoryPortfolio.positions.firstIndex(where: { $0.symbol == symbol }) {
                    let closes = analysis.candles.map(\.close)
                    let highs = analysis.candles.map(\.high)
                    let lows = analysis.candles.map(\.low)
                    let atrs = TechnicalIndicators.atrSeries(highs: highs, lows: lows, closes: closes, period: 14)
                    let currentATR = atrs.last ?? 0
                    inMemoryPortfolio.positions[posIdx].entryATR = currentATR
                    inMemoryPortfolio.positions[posIdx].highWaterMark = normalizedPrice
                }

                if let nm = notificationManager {
                    Task { await nm.send(NotificationManager.NotificationEvent(
                        type: .tradeExecuted,
                        title: "\(side == .buy ? "BUY" : "SELL") \(symbol)",
                        message: "Qty: \(String(format: "%.6f", trade.quantity)) @ $\(String(format: "%.2f", trade.price))\nFee: $\(String(format: "%.4f", trade.fee))\nRegime: \(regime.rawValue)",
                        severity: .success
                    )) }
                }
                var filledOrder = order
                filledOrder.status = .filled
                return (
                    decision: SymbolDecision(
                        symbol: symbol, signal: signal, action: .executed,
                        reason: "Order filled",
                        edgeBps: edgeBps, expectedCostBps: gate.expectedCostBps, netEdgeBps: gate.netEdgeBps,
                        quantity: quantity, price: normalizedPrice, regime: regime
                    ),
                    order: filledOrder, trade: trade
                )

            case .pending(let pendingOrder, let binanceOrderId):
                AppLogger.info("Order pending on Binance: \(symbol) orderId=\(binanceOrderId)")
                return (
                    decision: SymbolDecision(
                        symbol: symbol, signal: signal, action: .executed,
                        reason: "Order pending (binance #\(binanceOrderId))",
                        edgeBps: edgeBps, expectedCostBps: gate.expectedCostBps, netEdgeBps: gate.netEdgeBps,
                        quantity: quantity, price: normalizedPrice, regime: regime
                    ),
                    order: pendingOrder, trade: nil
                )

            case .rejected(let reason):
                var rejectedOrder = order
                rejectedOrder.status = .rejected
                try? await store.upsertOrder(rejectedOrder)
                return (
                    decision: SymbolDecision(
                        symbol: symbol, signal: signal, action: .rejected,
                        reason: reason,
                        edgeBps: edgeBps, expectedCostBps: gate.expectedCostBps, netEdgeBps: gate.netEdgeBps,
                        quantity: quantity, price: normalizedPrice, regime: regime
                    ),
                    order: rejectedOrder, trade: nil
                )
            }
        } catch {
            AppLogger.error("OrderManager submit failed for \(symbol): \(error.localizedDescription)")
            var failedOrder = order
            failedOrder.status = .rejected
            try? await store.upsertOrder(failedOrder)
            return (
                decision: SymbolDecision(
                    symbol: symbol, signal: signal, action: .rejected,
                    reason: "OMS error: \(error.localizedDescription)",
                    edgeBps: edgeBps, expectedCostBps: gate.expectedCostBps, netEdgeBps: gate.netEdgeBps,
                    quantity: quantity, price: normalizedPrice, regime: regime
                ),
                order: failedOrder, trade: nil
            )
        }
    }

    private func persistHourlyCandle(symbol: String, spotPrice: Double, referenceTime: Date) async throws {
        let bucketStart = hourBucketStart(for: referenceTime)
        let bucketEnd = bucketStart.addingTimeInterval(3600)
        let last = try await store.loadCandles(symbol: symbol, timeframe: config.timeFrame, limit: 1).last

        let open: Double
        let high: Double
        let low: Double
        let volume: Double

        if let last, abs(last.openTime.timeIntervalSince(bucketStart)) < 1 {
            open = last.open
            high = max(last.high, spotPrice)
            low = min(last.low, spotPrice)
            volume = last.volume + 1
        } else {
            open = last?.close ?? spotPrice
            high = max(open, spotPrice)
            low = min(open, spotPrice)
            volume = 1
        }

        let candle = Candle(
            symbol: symbol,
            openTime: bucketStart,
            closeTime: bucketEnd,
            open: open,
            high: high,
            low: low,
            close: spotPrice,
            volume: volume
        )
        try await store.upsertCandles([candle], timeframe: config.timeFrame)
    }

    private func estimateEdgeBps(signal: MLSignal, candles: [Candle], social: SocialSignalSnapshot?, regime: MarketRegime = .transitioning) -> Double {
        guard candles.count > 1 else { return 0 }
        let previous = candles[candles.count - 2]
        let latest = candles[candles.count - 1]
        let momentumBps = previous.close > 0 ? ((latest.close - previous.close) / previous.close) * 10_000.0 : 0
        let volatilityBps = latest.close > 0 ? abs(latest.high - latest.low) / latest.close * 10_000.0 : 0

        // Enhanced social analysis with configurable weights
        let socialBps: Double
        if let social {
            let analyzer = SocialSignalAnalyzer(config: config)
            let analysis = analyzer.analyze(snapshot: social, signal: signal)
            socialBps = analysis.edgeContributionBps
        } else {
            socialBps = 0
        }

        let directionAdjustedMomentum = signal == .buy ? momentumBps : -momentumBps
        var raw = directionAdjustedMomentum + socialBps - (volatilityBps * 0.2)

        // Regime-aware edge adjustment
        switch regime {
        case .uptrend:
            if signal == .buy { raw *= 1.15 }     // Boost buys in uptrend
        case .downtrend:
            if signal == .sell { raw *= 1.15 }     // Boost sells in downtrend
        case .ranging:
            raw *= 0.7                              // Reduce edge in ranging (mean-reversion favored)
        case .highVolatility:
            raw *= 0.5                              // Significant penalty in high vol
        case .transitioning:
            break                                   // Neutral — no adjustment
        }

        return raw.clamped(to: -500...500)
    }

    private func suggestedQuantity(
        symbol: String,
        side: OrderSide,
        price: Double,
        filters: ExchangeSymbolFilters,
        candles: [Candle] = []
    ) -> Double {
        guard price > 0 else { return 0 }
        let equity = NSDecimalNumber(decimal: inMemoryPortfolio.equityUSDT).doubleValue
        let minNotional = max(filters.minNotional, NSDecimalNumber(decimal: config.minNotionalUSDT).doubleValue)
        let riskAmount = equity * NSDecimalNumber(decimal: config.perTradeRiskPct).doubleValue

        if side == .sell {
            guard let position = inMemoryPortfolio.positions.first(where: { $0.symbol == symbol && $0.quantity > 0 }) else {
                return 0
            }
            let targetNotional = max(minNotional * 1.1, riskAmount)
            let raw = min(position.quantity, targetNotional / price)
            return filters.normalizeQuantity(raw)
        }

        // ATR-based position sizing: quantity = riskAmount / (ATR * multiplier)
        // This ensures each trade risks approximately the same dollar amount relative to current volatility
        let atrMultiplier = config.trailingStopATRMultiplier
        var targetNotional = max(minNotional * 1.1, riskAmount)

        if candles.count >= 15 {
            let closes = candles.map(\.close)
            let highs = candles.map(\.high)
            let lows = candles.map(\.low)
            let atrs = TechnicalIndicators.atrSeries(highs: highs, lows: lows, closes: closes, period: 14)
            if let currentATR = atrs.last, currentATR > 1e-10 {
                let atrBasedQty = riskAmount / (currentATR * atrMultiplier)
                let atrNotional = atrBasedQty * price
                // Use ATR sizing if it's at least minNotional, otherwise fall back
                if atrNotional >= minNotional {
                    targetNotional = atrNotional
                }
            }
        }

        let availableCash = NSDecimalNumber(decimal: inMemoryPortfolio.cashUSDT).doubleValue
        let maxAffordable = availableCash / price
        let raw = min(targetNotional / price, maxAffordable)
        return filters.normalizeQuantity(raw)
    }

    private func toTradingSymbol(snapshot: SocialSignalSnapshot) -> SocialSignalSnapshot {
        let upper = snapshot.symbol.uppercased()
        if upper.hasSuffix(config.baseCurrency) {
            return snapshot
        }
        return SocialSignalSnapshot(
            symbol: upper + config.baseCurrency,
            time: snapshot.time,
            sentiment: snapshot.sentiment,
            galaxyScore: snapshot.galaxyScore,
            altRank: snapshot.altRank,
            socialDominance: snapshot.socialDominance,
            interactions24h: snapshot.interactions24h,
            generatedAt: snapshot.generatedAt,
            source: snapshot.source
        )
    }

    private func tradingToSocialSymbol(_ symbol: String) -> String {
        let upper = symbol.uppercased()
        if upper.hasSuffix(config.baseCurrency) {
            return String(upper.dropLast(config.baseCurrency.count))
        }
        return upper
    }

    private func hourBucketStart(for date: Date) -> Date {
        let bucket = floor(date.timeIntervalSince1970 / 3600.0) * 3600.0
        return Date(timeIntervalSince1970: bucket)
    }

    // MARK: - Social Weight Auto-Tuning

    private func performWeightTuning(tuner: SocialWeightTuner, referenceTime: Date) async {
        lastTuningCycle = cycleCount
        let context = await buildTuningContext(referenceTime: referenceTime)

        AppLogger.info("SocialWeightTuner: Requesting weight recommendation (cycle \(cycleCount))...")

        guard let recommendation = await tuner.tune(context: context) else {
            AppLogger.warn("SocialWeightTuner: No recommendation received, keeping current weights")
            return
        }

        // Audit log: old → new weights
        AppLogger.audit(category: "weight_tuning", message: "Weights updated by DeepSeek Reasoner", data: [
            "old_sentiment": String(format: "%.2f", config.socialSentimentWeight),
            "new_sentiment": String(format: "%.2f", recommendation.sentimentWeight),
            "old_galaxy": String(format: "%.2f", config.socialGalaxyScoreWeight),
            "new_galaxy": String(format: "%.2f", recommendation.galaxyScoreWeight),
            "old_altRank": String(format: "%.2f", config.socialAltRankWeight),
            "new_altRank": String(format: "%.2f", recommendation.altRankWeight),
            "old_dominance": String(format: "%.2f", config.socialDominanceWeight),
            "new_dominance": String(format: "%.2f", recommendation.dominanceWeight),
            "old_edgeBps": String(format: "%.0f", config.socialEdgeMultiplierBps),
            "new_edgeBps": String(format: "%.0f", recommendation.edgeMultiplierBps),
            "old_bullish": String(format: "%.0f", config.socialBullishSentimentThreshold),
            "new_bullish": String(format: "%.0f", recommendation.bullishThreshold),
            "old_bearish": String(format: "%.0f", config.socialBearishSentimentThreshold),
            "new_bearish": String(format: "%.0f", recommendation.bearishThreshold),
            "reasoning": recommendation.reasoning
        ])

        // Apply new weights
        config.socialSentimentWeight = recommendation.sentimentWeight
        config.socialGalaxyScoreWeight = recommendation.galaxyScoreWeight
        config.socialAltRankWeight = recommendation.altRankWeight
        config.socialDominanceWeight = recommendation.dominanceWeight
        config.socialEdgeMultiplierBps = recommendation.edgeMultiplierBps
        config.socialBullishSentimentThreshold = recommendation.bullishThreshold
        config.socialBearishSentimentThreshold = recommendation.bearishThreshold
        lastTuningTimestamp = recommendation.timestamp

        AppLogger.info("SocialWeightTuner: Applied — sent=\(String(format: "%.2f", recommendation.sentimentWeight)) gal=\(String(format: "%.2f", recommendation.galaxyScoreWeight)) alt=\(String(format: "%.2f", recommendation.altRankWeight)) dom=\(String(format: "%.2f", recommendation.dominanceWeight)) edge=\(String(format: "%.0f", recommendation.edgeMultiplierBps))bps | \(recommendation.reasoning)")
    }

    private func buildTuningContext(referenceTime: Date) async -> TuningContext {
        // Current weights from config
        let currentWeights = TuningContext.CurrentWeights(
            sentiment: config.socialSentimentWeight,
            galaxyScore: config.socialGalaxyScoreWeight,
            altRank: config.socialAltRankWeight,
            dominance: config.socialDominanceWeight,
            edgeMultiplierBps: config.socialEdgeMultiplierBps,
            bullishThreshold: config.socialBullishSentimentThreshold,
            bearishThreshold: config.socialBearishSentimentThreshold
        )

        // Regime distribution from recent candle analysis
        var regimeCounts: [String: Int] = [:]
        for symbol in config.tradingSymbols {
            if let candles = try? await store.loadCandles(symbol: symbol, timeframe: config.timeFrame, limit: 100),
               candles.count >= 20 {
                let regime = regimeDetector.classify(candles: candles)
                regimeCounts[regime.rawValue, default: 0] += 1
            }
        }

        // Recent trade outcomes from store
        var totalTrades = 0
        var winCount = 0
        var totalPnL = 0.0
        if let sqliteStore = store as? SQLiteStore {
            let trades = (try? await sqliteStore.loadAllTrades(limit: 50)) ?? []
            let roundTrips = PerformanceCalculator.buildRoundTrips(trades: trades)
            totalTrades = roundTrips.count
            for rt in roundTrips {
                totalPnL += rt.netPnL
                if rt.isWin { winCount += 1 }
            }
        }
        let winRate = totalTrades > 0 ? Double(winCount) / Double(totalTrades) * 100 : 50
        let avgPnL = totalTrades > 0 ? totalPnL / Double(totalTrades) : 0

        let tradeOutcomes = TuningContext.RecentTradeOutcomes(
            totalTrades: totalTrades,
            winRate: winRate,
            avgPnLPerTrade: avgPnL
        )

        // Social data quality
        var sentimentSum = 0.0
        var galaxySum = 0.0
        var symbolsWithData = 0
        for symbol in config.tradingSymbols {
            if let latest = try? await store.loadLatestSocialMetric(symbol: symbol) {
                let age = referenceTime.timeIntervalSince(latest.generatedAt)
                if age < config.socialStalenessThresholdSeconds {
                    sentimentSum += latest.sentiment
                    galaxySum += latest.galaxyScore
                    symbolsWithData += 1
                }
            }
        }
        let avgSentiment = symbolsWithData > 0 ? sentimentSum / Double(symbolsWithData) : 50
        let avgGalaxy = symbolsWithData > 0 ? galaxySum / Double(symbolsWithData) : 50

        let socialQuality = TuningContext.SocialDataQuality(
            avgSentiment: avgSentiment,
            avgGalaxyScore: avgGalaxy,
            symbolsWithData: symbolsWithData,
            totalSymbols: config.tradingSymbols.count
        )

        return TuningContext(
            currentWeights: currentWeights,
            regimeDistribution: regimeCounts,
            recentTradeOutcomes: tradeOutcomes,
            socialDataQuality: socialQuality
        )
    }

    private func emit(_ event: TradingCoordinatorEvent) {
        guard let onEvent else { return }
        Task { @MainActor in
            onEvent(event)
        }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
