import Foundation

/// Writes AppState as JSON to ~/.toth-state.json for the web dashboard.
/// Also provides `buildSnapshot()` for SSE streaming.
/// Lightweight: uses only Foundation, no extra dependencies.
enum StateExporter {

    static let outputURL: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".toth-state.json")
    }()

    struct Snapshot: Encodable {
        let timestamp: String
        let engine: Engine
        let portfolio: PortfolioDTO
        let metrics: MetricsDTO
        let positions: [PositionDTO]
        let orders: [OrderDTO]
        let decisions: [DecisionDTO]
        let config: ConfigDTO
        let downloadInProgress: Bool
    }

    struct Engine: Encodable {
        let state: String
        let lastCycleAt: String?
        let lastCycleReason: String
        let socialDataStatus: String
        let expectedCostBps: Double
        let isPaperTrading: Bool
        let isLiveTrading: Bool
        let mlMode: String
        let webSocketConnected: Bool
        let dailyLossTripped: Bool
        let drawdownTripped: Bool
        let isHalted: Bool
        let haltReason: String?
        let dailyPnLPct: Double
        let currentDrawdownPct: Double
        let regimes: [String: String]
    }

    struct PortfolioDTO: Encodable {
        let equityUSDT: Double
        let cashUSDT: Double
        let positionCount: Int
    }

    struct MetricsDTO: Encodable {
        let totalReturnPct: Double
        let sharpeRatio: Double
        let maxDrawdownPct: Double
        let winRatePct: Double
    }

    struct PositionDTO: Encodable {
        let symbol: String
        let quantity: Double
        let averagePrice: Double
        let notional: Double
        let unrealizedPnl: Double
        let currentPrice: Double
        let marketPnl: Double
        let stopLossPrice: Double
        let takeProfitPrice: Double
    }

    struct OrderDTO: Encodable {
        let symbol: String
        let side: String
        let type: String
        let quantity: Double
        let price: Double
        let status: String
        let createdAt: String
    }

    struct DecisionDTO: Encodable {
        let symbol: String
        let signal: String
        let action: String
        let reason: String
        let edgeBps: Double
        let expectedCostBps: Double
        let netEdgeBps: Double
        let quantity: Double
        let price: Double
        let regime: String
    }

    struct ConfigDTO: Encodable {
        let tradingSymbols: [String]
        let maxPositionPct: Double
        let maxDailyLossPct: Double
        let maxDrawdownPct: Double
        let feeBps: Double
        let slippageBps: Double
        let minEdgeOverCostBps: Double
        let loopIntervalSeconds: Double
        let lunarCrushEnabled: Bool
        let environment: String
    }

    // MARK: - Build Snapshot (shared by file exporter + SSE server)

    @MainActor
    static func buildSnapshot(_ appState: AppState) -> Snapshot {
        let iso = ISO8601DateFormatter()
        let config = appState.container.config

        return Snapshot(
            timestamp: iso.string(from: Date()),
            engine: Engine(
                state: appState.coordinatorState.rawValue,
                lastCycleAt: appState.lastCycleAt.map { iso.string(from: $0) },
                lastCycleReason: appState.lastCycleReason,
                socialDataStatus: appState.socialDataStatus,
                expectedCostBps: appState.lastExpectedCostBps,
                isPaperTrading: appState.isPaperTradingEnabled,
                isLiveTrading: config.liveTradingEnabled,
                mlMode: config.mlMode.rawValue,
                webSocketConnected: appState.webSocketConnected,
                dailyLossTripped: appState.dailyLossTripped,
                drawdownTripped: appState.drawdownTripped,
                isHalted: appState.dailyLossTripped || appState.drawdownTripped,
                haltReason: appState.dailyLossTripped ? "Daily loss limit" : appState.drawdownTripped ? "Max drawdown limit" : nil,
                dailyPnLPct: appState.dailyPnLPct,
                currentDrawdownPct: appState.currentDrawdownPct,
                regimes: appState.currentRegimes.mapValues(\.rawValue)
            ),
            portfolio: PortfolioDTO(
                equityUSDT: NSDecimalNumber(decimal: appState.portfolio.equityUSDT).doubleValue,
                cashUSDT: NSDecimalNumber(decimal: appState.portfolio.cashUSDT).doubleValue,
                positionCount: appState.positions.count
            ),
            metrics: MetricsDTO(
                totalReturnPct: appState.metrics.totalReturnPct,
                sharpeRatio: appState.metrics.sharpeRatio,
                maxDrawdownPct: appState.metrics.maxDrawdownPct,
                winRatePct: appState.metrics.winRatePct
            ),
            positions: appState.positions.map { p in
                let curPrice = appState.latestPrices[p.symbol] ?? p.averagePrice
                let marketPnl = (curPrice - p.averagePrice) * p.quantity
                let slPct = NSDecimalNumber(decimal: config.stopLossPct).doubleValue
                let tpPct = NSDecimalNumber(decimal: config.takeProfitPct).doubleValue
                let atrMult = config.trailingStopATRMultiplier
                let hwm = max(p.highWaterMark, curPrice)
                let trailingSL = p.entryATR > 0 ? hwm - (p.entryATR * atrMult) : hwm * (1.0 - slPct)
                return PositionDTO(
                    symbol: p.symbol,
                    quantity: p.quantity,
                    averagePrice: p.averagePrice,
                    notional: p.quantity * curPrice,
                    unrealizedPnl: p.unrealizedPnl,
                    currentPrice: curPrice,
                    marketPnl: marketPnl,
                    stopLossPrice: trailingSL,
                    takeProfitPrice: p.averagePrice * (1.0 + tpPct)
                )
            },
            orders: appState.openOrders.map { o in
                OrderDTO(
                    symbol: o.symbol,
                    side: o.side.rawValue,
                    type: o.type.rawValue,
                    quantity: o.quantity,
                    price: o.price,
                    status: o.status.rawValue,
                    createdAt: iso.string(from: o.createdAt)
                )
            },
            decisions: appState.cycleDecisions.map { d in
                DecisionDTO(
                    symbol: d.symbol,
                    signal: d.signal.rawValue,
                    action: d.action.rawValue,
                    reason: d.reason,
                    edgeBps: d.edgeBps,
                    expectedCostBps: d.expectedCostBps,
                    netEdgeBps: d.netEdgeBps,
                    quantity: d.quantity,
                    price: d.price,
                    regime: d.regime.rawValue
                )
            },
            config: ConfigDTO(
                tradingSymbols: config.tradingSymbols,
                maxPositionPct: NSDecimalNumber(decimal: config.maxPositionPct).doubleValue,
                maxDailyLossPct: NSDecimalNumber(decimal: config.maxDailyLossPct).doubleValue,
                maxDrawdownPct: NSDecimalNumber(decimal: config.maxDrawdownPct).doubleValue,
                feeBps: NSDecimalNumber(decimal: config.feeBps).doubleValue,
                slippageBps: NSDecimalNumber(decimal: config.slippageBps).doubleValue,
                minEdgeOverCostBps: NSDecimalNumber(decimal: config.minEdgeOverCostBps).doubleValue,
                loopIntervalSeconds: config.loopIntervalSeconds,
                lunarCrushEnabled: config.lunarCrushEnabled,
                environment: config.environment.rawValue
            ),
            downloadInProgress: appState.isDownloadingData
        )
    }

    // MARK: - Encode to JSON Data

    static func encodeSnapshot(_ snapshot: Snapshot) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(snapshot)
    }

    // MARK: - File Export

    @MainActor
    static func export(_ appState: AppState) {
        let snapshot = buildSnapshot(appState)
        guard let data = encodeSnapshot(snapshot) else {
            AppLogger.warn("StateExporter: Failed to encode snapshot")
            return
        }
        do {
            try data.write(to: outputURL, options: .atomic)
        } catch {
            AppLogger.warn("StateExporter: \(error.localizedDescription)")
        }
    }
}
