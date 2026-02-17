import Foundation
import Accelerate

enum BacktestEngineError: Error, LocalizedError {
    case mixedSymbols([String])

    var errorDescription: String? {
        switch self {
        case .mixedSymbols(let symbols):
            return "Backtest requires a single symbol, got: \(symbols.joined(separator: ", "))"
        }
    }
}

fileprivate func prepareBacktestCandles(_ candles: [Candle]) throws -> [Candle] {
    let uniqueSymbols = Set(candles.map(\.symbol))
    if uniqueSymbols.count > 1 {
        throw BacktestEngineError.mixedSymbols(uniqueSymbols.sorted())
    }

    return candles.sorted { lhs, rhs in
        if lhs.openTime == rhs.openTime {
            return lhs.closeTime < rhs.closeTime
        }
        return lhs.openTime < rhs.openTime
    }
}

final class BacktestEngine {
    private let paperEngine: PaperTradingEngine
    private let seed: UInt64
    private let startingCapitalUSDT: Decimal
    private let minOrderNotionalUSDT: Decimal
    private let perTradeRiskPct: Double

    init(paperEngine: PaperTradingEngine, seed: UInt64, startingCapitalUSDT: Decimal, minOrderNotionalUSDT: Decimal, perTradeRiskPct: Decimal = 0.05) {
        self.paperEngine = paperEngine
        self.seed = seed
        self.startingCapitalUSDT = startingCapitalUSDT
        self.minOrderNotionalUSDT = minOrderNotionalUSDT
        self.perTradeRiskPct = NSDecimalNumber(decimal: perTradeRiskPct).doubleValue
    }

    func run(candles: [Candle], strategy: TradingStrategy) throws -> BacktestSummary {
        guard !candles.isEmpty else {
            return BacktestSummary(metrics: Metrics.empty, trades: [], equityCurve: [])
        }
        let preparedCandles = try prepareBacktestCandles(candles)

        // Pre-compute regime series for breakdown
        let regimeDetector = RegimeDetector()
        let regimeSeries = regimeDetector.classifySeries(candles: preparedCandles)

        var portfolio = Portfolio(cashUSDT: startingCapitalUSDT, positions: [])
        var trades: [Trade] = []
        var equityCurve: [Double] = []
        var wins = 0
        var closedTrades = 0
        var entryFeeBySymbol: [String: Double] = [:] // Track actual buy fee for accurate win/loss
        var currentPrices: [String: Double] = [:]

        // Per-regime tracking
        var regimeBarCounts: [MarketRegime: Int] = [:]
        var regimeTradeCounts: [MarketRegime: Int] = [:]
        var regimeWins: [MarketRegime: Int] = [:]
        var regimeClosedTrades: [MarketRegime: Int] = [:]
        var regimeReturnFactors: [MarketRegime: Double] = [:]

        // Pre-compute signals for HybridSignalStrategy (O(n) instead of O(n²))
        let precomputedSignals: [TradeSignal]?
        if let hybrid = strategy as? HybridSignalStrategy {
            precomputedSignals = hybrid.precomputeSignals(candles: preparedCandles)
        } else {
            precomputedSignals = nil
        }

        let startingEquity = (startingCapitalUSDT as NSDecimalNumber).doubleValue
        equityCurve.append(startingEquity)
        var previousEquity = startingEquity
        var history: [Candle] = []
        for (index, candle) in preparedCandles.enumerated() {
            let regime = regimeSeries[index]
            currentPrices[candle.symbol] = candle.close

            // Track bar count per regime
            regimeBarCounts[regime, default: 0] += 1

            // Use only prior candles to avoid lookahead bias.
            let signal: TradeSignal
            if index == 0 {
                signal = .hold
            } else if let precomputed = precomputedSignals, (index - 1) < precomputed.count {
                signal = precomputed[index - 1]
            } else if precomputedSignals != nil {
                signal = .hold
            } else {
                let referenceCandle = history.last ?? candle
                signal = strategy.signal(candle: referenceCandle, history: history)
            }

            if signal != .hold {
                let side: OrderSide = signal == .buy ? .buy : .sell
                let existingPosition = portfolio.positions.first(where: { $0.symbol == candle.symbol })

                // Only buy when flat, only sell when holding — prevents pyramiding
                // and wasted sell signals when there's nothing to close.
                let canExecuteSignal: Bool
                if side == .buy {
                    canExecuteSignal = existingPosition == nil
                } else {
                    canExecuteSignal = existingPosition != nil
                }

                if canExecuteSignal {
                    let quantity: Double
                    if side == .sell, let pos = existingPosition {
                        // Sell entire position (close trade completely).
                        quantity = pos.quantity
                    } else {
                        quantity = orderQuantity(for: candle, portfolio: portfolio, prices: currentPrices)
                    }

                    if quantity > 0 {
                        let averageEntryBeforeSell = existingPosition?.averagePrice
                        let order = Order(
                            symbol: candle.symbol,
                            side: side,
                            type: .market,
                            quantity: quantity,
                            price: candle.close,
                            status: .new,
                            createdAt: candle.closeTime
                        )

                        if let result = paperEngine.execute(order: order, portfolio: portfolio, lastPrice: candle.close, executedAt: candle.closeTime) {
                            portfolio = result.0
                            trades.append(result.1)
                            regimeTradeCounts[regime, default: 0] += 1

                            if side == .buy {
                                // Store actual buy fee for accurate win/loss on the sell side.
                                entryFeeBySymbol[candle.symbol] = result.1.fee
                            } else if side == .sell, let entryPrice = averageEntryBeforeSell {
                                closedTrades += 1
                                regimeClosedTrades[regime, default: 0] += 1
                                // Use PerformanceCalculator round-trip logic:
                                // grossPnL = (exitPrice - entryPrice) * qty
                                // netPnL = grossPnL - entryFee - exitFee
                                let sellPrice = result.1.price
                                let qty = result.1.quantity
                                let grossPnL = (sellPrice - entryPrice) * qty
                                let buyFee = entryFeeBySymbol[candle.symbol] ?? result.1.fee
                                let totalFees = buyFee + result.1.fee
                                let netPnL = grossPnL - totalFees
                                if netPnL > 0 {
                                    wins += 1
                                    regimeWins[regime, default: 0] += 1
                                }
                                entryFeeBySymbol.removeValue(forKey: candle.symbol)
                            }
                        }
                    }
                }
            }

            let marketEquity = self.marketEquity(portfolio: portfolio, prices: currentPrices)
            equityCurve.append(marketEquity)
            if previousEquity > 0 {
                regimeReturnFactors[regime, default: 1.0] *= (marketEquity / previousEquity)
            }
            previousEquity = marketEquity
            history.append(candle)
        }

        let winRatePct = closedTrades > 0 ? (Double(wins) / Double(closedTrades)) * 100.0 : 0
        let metrics = computeMetrics(equityCurve: equityCurve, winRatePct: winRatePct)

        // Build regime breakdown
        let breakdown = MarketRegime.allCases.compactMap { regime -> RegimeBreakdown? in
            let barCount = regimeBarCounts[regime, default: 0]
            guard barCount > 0 else { return nil }
            let tradeCount = regimeTradeCounts[regime, default: 0]
            let closed = regimeClosedTrades[regime, default: 0]
            let winRate = closed > 0 ? (Double(regimeWins[regime, default: 0]) / Double(closed)) * 100 : 0
            let returnFactor = regimeReturnFactors[regime, default: 1.0]
            let returnPct = (returnFactor - 1.0) * 100.0
            return RegimeBreakdown(regime: regime, barCount: barCount, tradeCount: tradeCount, returnPct: returnPct, winRatePct: winRate)
        }

        // Buy-and-hold benchmark
        let benchmark = computeBenchmark(candles: preparedCandles, strategyMetrics: metrics, equityCurve: equityCurve)

        // Extended analytics via PerformanceCalculator round-trips
        let extended = computeExtendedAnalytics(trades: trades)

        // Data quality report
        let dataQuality = Self.validateDataQuality(candles: preparedCandles)

        return BacktestSummary(
            metrics: metrics,
            trades: trades,
            equityCurve: equityCurve,
            regimeBreakdown: breakdown,
            benchmark: benchmark,
            extended: extended,
            dataQuality: dataQuality
        )
    }

    private func orderQuantity(for candle: Candle, portfolio: Portfolio, prices: [String: Double]) -> Double {
        guard candle.close > 0 else { return 0 }
        let equity = marketEquity(portfolio: portfolio, prices: prices)
        let minNotional = (minOrderNotionalUSDT as NSDecimalNumber).doubleValue
        let targetNotional = max(minNotional, equity * perTradeRiskPct)
        return targetNotional / candle.close
    }

    private func marketEquity(portfolio: Portfolio, prices: [String: Double]) -> Double {
        (portfolio.marketEquity(prices: prices) as NSDecimalNumber).doubleValue
    }

    private func computeMetrics(equityCurve: [Double], winRatePct: Double) -> Metrics {
        guard equityCurve.count > 1, let first = equityCurve.first, let last = equityCurve.last, first > 0 else {
            return Metrics(totalReturnPct: 0, sharpeRatio: 0, maxDrawdownPct: 0, winRatePct: winRatePct)
        }

        let totalReturnPct = ((last - first) / first) * 100.0
        let returns = TechnicalIndicators.equityReturns(equityCurve: equityCurve)
        let sharpe = TechnicalIndicators.sharpeRatio(returns: returns)
        let maxDrawdownPct = TechnicalIndicators.maxDrawdown(equityCurve: equityCurve) * 100.0

        return Metrics(
            totalReturnPct: totalReturnPct,
            sharpeRatio: sharpe,
            maxDrawdownPct: maxDrawdownPct,
            winRatePct: winRatePct
        )
    }

    // MARK: - Buy-and-Hold Benchmark

    private func computeBenchmark(candles: [Candle], strategyMetrics: Metrics, equityCurve: [Double]) -> BenchmarkResult {
        guard candles.count > 1,
              let firstPrice = candles.first?.close, firstPrice > 0,
              let lastPrice = candles.last?.close else {
            return .empty
        }

        let capital = (startingCapitalUSDT as NSDecimalNumber).doubleValue
        guard capital > 0 else { return .empty }

        // B&H: buy at first close, hold entire period
        let bhReturnPct = ((lastPrice - firstPrice) / firstPrice) * 100.0

        // B&H equity curve (proportional to price movement)
        let bhEquityCurve = candles.map { candle in
            capital * (candle.close / firstPrice)
        }

        let bhReturns = TechnicalIndicators.equityReturns(equityCurve: bhEquityCurve)
        let bhSharpe = TechnicalIndicators.sharpeRatio(returns: bhReturns)
        let bhMaxDD = TechnicalIndicators.maxDrawdown(equityCurve: bhEquityCurve) * 100.0

        let alphaPct = strategyMetrics.totalReturnPct - bhReturnPct
        let sharpeDelta = strategyMetrics.sharpeRatio - bhSharpe

        return BenchmarkResult(
            buyAndHoldReturnPct: bhReturnPct,
            buyAndHoldSharpe: bhSharpe,
            buyAndHoldMaxDrawdownPct: bhMaxDD,
            buyAndHoldEquityCurve: bhEquityCurve,
            alphaPct: alphaPct,
            sharpeDelta: sharpeDelta
        )
    }

    // MARK: - Extended Analytics

    private func computeExtendedAnalytics(trades: [Trade]) -> ExtendedAnalytics {
        let capital = (startingCapitalUSDT as NSDecimalNumber).doubleValue
        let analytics = PerformanceCalculator.compute(trades: trades, startingCapital: capital)

        return ExtendedAnalytics(
            roundTripCount: analytics.totalTrades,
            profitFactor: analytics.profitFactor,
            sortinoRatio: analytics.sortinoRatio,
            averageWin: analytics.averageWin,
            averageLoss: analytics.averageLoss,
            largestWin: analytics.largestWin,
            largestLoss: analytics.largestLoss,
            maxConsecutiveWins: analytics.maxConsecutiveWins,
            maxConsecutiveLosses: analytics.maxConsecutiveLosses,
            averageHoldingPeriodSeconds: analytics.averageHoldingPeriodSeconds,
            totalFees: analytics.totalFees,
            netPnL: analytics.netPnL
        )
    }

    // MARK: - Data Quality Validation

    static func validateDataQuality(candles: [Candle]) -> DataQualityReport {
        guard !candles.isEmpty else { return .empty }

        let sorted = candles.sorted { $0.openTime < $1.openTime }

        // Detect expected interval from median of first 10 intervals
        var intervals: [TimeInterval] = []
        for i in 1..<min(sorted.count, 11) {
            intervals.append(sorted[i].openTime.timeIntervalSince(sorted[i - 1].openTime))
        }
        let expectedInterval: TimeInterval
        if !intervals.isEmpty {
            let sortedIntervals = intervals.sorted()
            expectedInterval = sortedIntervals[sortedIntervals.count / 2]
        } else {
            expectedInterval = 3600
        }

        var timeGaps = 0
        var duplicateTimestamps = 0
        var zeroVolumeCandles = 0
        var negativePriceCandles = 0
        var nanOrInfCandles = 0

        for i in 0..<sorted.count {
            let c = sorted[i]

            // NaN / Inf check
            if c.close.isNaN || c.close.isInfinite || c.open.isNaN || c.open.isInfinite ||
               c.high.isNaN || c.high.isInfinite || c.low.isNaN || c.low.isInfinite {
                nanOrInfCandles += 1
            }

            // Negative price check
            if c.close <= 0 || c.open <= 0 || c.high <= 0 || c.low <= 0 {
                negativePriceCandles += 1
            }

            // Zero volume
            if c.volume == 0 {
                zeroVolumeCandles += 1
            }

            // Gap / duplicate detection
            if i > 0 {
                let gap = sorted[i].openTime.timeIntervalSince(sorted[i - 1].openTime)
                if gap < 1 {
                    duplicateTimestamps += 1
                } else if gap > expectedInterval * 1.5 {
                    timeGaps += 1
                }
            }
        }

        return DataQualityReport(
            totalCandles: sorted.count,
            timeGaps: timeGaps,
            duplicateTimestamps: duplicateTimestamps,
            zeroVolumeCandles: zeroVolumeCandles,
            negativePriceCandles: negativePriceCandles,
            nanOrInfCandles: nanOrInfCandles,
            dateRangeStart: sorted.first?.openTime,
            dateRangeEnd: sorted.last?.closeTime,
            expectedIntervalSeconds: expectedInterval
        )
    }
}

protocol TradingStrategy {
    func signal(candle: Candle, history: [Candle]) -> TradeSignal
}

struct HybridSignalStrategy: TradingStrategy {
    let fastPeriod: Int
    let slowPeriod: Int
    let rsiPeriod: Int
    let volatilityLookback: Int

    init(fastPeriod: Int = 12, slowPeriod: Int = 26, rsiPeriod: Int = 14, volatilityLookback: Int = 20) {
        self.fastPeriod = fastPeriod
        self.slowPeriod = slowPeriod
        self.rsiPeriod = rsiPeriod
        self.volatilityLookback = volatilityLookback
    }

    /// O(n) pre-computation of all signals using vectorized TechnicalIndicators.
    func precomputeSignals(candles: [Candle]) -> [TradeSignal] {
        guard candles.count >= slowPeriod else {
            return [TradeSignal](repeating: .hold, count: candles.count)
        }

        let closes = candles.map(\.close)
        let fastEMA = TechnicalIndicators.emaSeries(closes, period: fastPeriod)
        let slowEMA = TechnicalIndicators.emaSeries(closes, period: slowPeriod)
        let rsiValues = TechnicalIndicators.rsiSeries(closes: closes, period: rsiPeriod)
        let volValues = TechnicalIndicators.realizedVolatilitySeries(closes: closes, lookback: volatilityLookback)

        var signals = [TradeSignal](repeating: .hold, count: candles.count)
        for i in slowPeriod..<candles.count {
            let fast = fastEMA[i]
            let slow = slowEMA[i]
            guard slow > 0 else { continue }

            let rsiValue = rsiValues[i]
            let volatility = volValues[i]
            let trendStrength = abs((fast - slow) / slow)
            let minTrendStrength = volatility > 0.03 ? 0.003 : 0.001

            if fast > slow, rsiValue < 70, trendStrength > minTrendStrength {
                signals[i] = .buy
            } else if fast < slow, rsiValue > 30, trendStrength > minTrendStrength {
                signals[i] = .sell
            }
        }
        return signals
    }

    /// Per-candle signal (kept for protocol conformance and non-precomputed use).
    func signal(candle: Candle, history: [Candle]) -> TradeSignal {
        _ = candle
        guard history.count >= slowPeriod else { return .hold }
        let closes = history.map(\.close)

        let fastEMA = TechnicalIndicators.emaSeries(closes, period: fastPeriod)
        let slowEMA = TechnicalIndicators.emaSeries(closes, period: slowPeriod)
        guard let fast = fastEMA.last, let slow = slowEMA.last, slow > 0 else { return .hold }

        let rsiValues = TechnicalIndicators.rsiSeries(closes: closes, period: rsiPeriod)
        let rsiValue = rsiValues.last ?? 50
        let volValues = TechnicalIndicators.realizedVolatilitySeries(closes: closes, lookback: volatilityLookback)
        let volatility = volValues.last ?? 0
        let trendStrength = abs((fast - slow) / slow)
        let minTrendStrength = volatility > 0.03 ? 0.003 : 0.001

        if fast > slow, rsiValue < 70, trendStrength > minTrendStrength {
            return .buy
        }
        if fast < slow, rsiValue > 30, trendStrength > minTrendStrength {
            return .sell
        }
        return .hold
    }
}

// MARK: - Walk-Forward Validation

enum WalkForwardMode: String, Sendable, CaseIterable {
    case anchored  // Training window grows from start (expanding window)
    case rolling   // Training window slides forward (fixed size)
}

struct WalkForwardFold: Hashable, Sendable {
    let foldIndex: Int
    let trainSize: Int
    let testSize: Int
    let inSampleMetrics: Metrics
    let outOfSampleMetrics: Metrics
    let overfitRatio: Double // IS Sharpe / OOS Sharpe (>1 = overfitting)
}

struct WalkForwardSkippedFold: Hashable, Sendable {
    let foldIndex: Int
    let reason: String
}

struct WalkForwardResult: Hashable, Sendable {
    let mode: WalkForwardMode
    let requestedFoldCount: Int
    let folds: [WalkForwardFold]
    let skippedFolds: [WalkForwardSkippedFold]
    let aggregateOOS: Metrics
    let meanOverfitRatio: Double

    var foldCount: Int { folds.count }
    var skippedFoldCount: Int { skippedFolds.count }
    var hasSkippedFolds: Bool { !skippedFolds.isEmpty }

    static func hash(into hasher: inout Hasher, _ value: WalkForwardMode) {
        hasher.combine(value)
    }
}

extension WalkForwardResult: CustomStringConvertible {
    var description: String {
        "WalkForward(\(mode.rawValue), completed=\(folds.count)/\(requestedFoldCount), skipped=\(skippedFoldCount), OOS return=\(String(format: "%.2f", aggregateOOS.totalReturnPct))%, overfit=\(String(format: "%.2f", meanOverfitRatio)))"
    }
}

final class WalkForwardEngine {
    private let backtestEngine: BacktestEngine

    init(backtestEngine: BacktestEngine) {
        self.backtestEngine = backtestEngine
    }

    /// Run walk-forward validation with the given mode and fold count.
    /// - Parameters:
    ///   - candles: Full candle dataset (sorted by time ascending)
    ///   - strategy: Trading strategy to evaluate
    ///   - mode: Anchored (expanding) or rolling (fixed window)
    ///   - folds: Number of out-of-sample folds
    ///   - trainRatio: Fraction of each fold's available data used for training (default 0.7)
    func run(
        candles: [Candle],
        strategy: TradingStrategy,
        mode: WalkForwardMode,
        folds: Int = 5,
        trainRatio: Double = 0.7
    ) throws -> WalkForwardResult {
        guard folds >= 2 else {
            return WalkForwardResult(
                mode: mode,
                requestedFoldCount: folds,
                folds: [],
                skippedFolds: [],
                aggregateOOS: Metrics.empty,
                meanOverfitRatio: 0
            )
        }

        if mode == .rolling {
            guard trainRatio.isFinite, trainRatio > 0, trainRatio < 1 else {
                let ratioLabel = trainRatio.isNaN ? "nan" : String(format: "%.6f", trainRatio)
                let reason = "Invalid trainRatio \(ratioLabel). Expected 0 < trainRatio < 1 for rolling mode."
                return WalkForwardResult(
                    mode: mode,
                    requestedFoldCount: folds,
                    folds: [],
                    skippedFolds: (0..<folds).map { WalkForwardSkippedFold(foldIndex: $0, reason: reason) },
                    aggregateOOS: Metrics.empty,
                    meanOverfitRatio: 0
                )
            }
        }

        let preparedCandles = try prepareBacktestCandles(candles)
        guard preparedCandles.count >= 50 else {
            return WalkForwardResult(
                mode: mode,
                requestedFoldCount: folds,
                folds: [],
                skippedFolds: [],
                aggregateOOS: Metrics.empty,
                meanOverfitRatio: 0
            )
        }

        let n = preparedCandles.count
        // Each fold's test portion gets an equal share of the data
        let testSize = n / (folds + 1) // Reserve at least 1 portion for initial training
        guard testSize >= 10 else {
            return WalkForwardResult(
                mode: mode,
                requestedFoldCount: folds,
                folds: [],
                skippedFolds: [],
                aggregateOOS: Metrics.empty,
                meanOverfitRatio: 0
            )
        }

        var foldResults: [WalkForwardFold] = []
        var skippedFolds: [WalkForwardSkippedFold] = []
        var allOOSReturns: [Double] = []

        for fold in 0..<folds {
            let testStart: Int
            let testEnd: Int
            let trainStart: Int
            let trainEnd: Int

            testEnd = n - (folds - 1 - fold) * testSize
            testStart = testEnd - testSize

            switch mode {
            case .anchored:
                // Training grows from start
                trainStart = 0
                trainEnd = testStart
            case .rolling:
                // Fixed-size training window
                let trainSizeDouble = Double(testSize) * trainRatio / (1.0 - trainRatio)
                guard trainSizeDouble.isFinite, trainSizeDouble > 0, trainSizeDouble < Double(Int.max) else {
                    let ratioLabel = trainRatio.isNaN ? "nan" : String(format: "%.6f", trainRatio)
                    skippedFolds.append(
                        WalkForwardSkippedFold(
                            foldIndex: fold,
                            reason: "Invalid derived training size for trainRatio \(ratioLabel)"
                        )
                    )
                    continue
                }
                let trainSize = Int(trainSizeDouble.rounded(.down))
                trainStart = max(0, testStart - trainSize)
                trainEnd = testStart
            }

            guard trainEnd > trainStart, trainEnd - trainStart >= 30 else {
                skippedFolds.append(
                    WalkForwardSkippedFold(
                        foldIndex: fold,
                        reason: "Training window too small (\(max(0, trainEnd - trainStart)) < 30)"
                    )
                )
                continue
            }
            guard testStart >= 0, testEnd <= n, testEnd > testStart else {
                skippedFolds.append(
                    WalkForwardSkippedFold(
                        foldIndex: fold,
                        reason: "Invalid test bounds [\(testStart), \(testEnd)) for n=\(n)"
                    )
                )
                continue
            }

            let trainCandles = Array(preparedCandles[trainStart..<trainEnd])
            let testCandles = Array(preparedCandles[testStart..<testEnd])

            do {
                let isSummary = try backtestEngine.run(candles: trainCandles, strategy: strategy)
                let oosSummary = try backtestEngine.run(candles: testCandles, strategy: strategy)

                let overfitRatio: Double
                if oosSummary.metrics.sharpeRatio > 0.01 {
                    overfitRatio = isSummary.metrics.sharpeRatio / oosSummary.metrics.sharpeRatio
                } else if isSummary.metrics.sharpeRatio > 0.01 {
                    overfitRatio = 10.0 // OOS Sharpe near zero but IS positive = severe overfit
                } else {
                    overfitRatio = 1.0 // Both near zero
                }

                let foldResult = WalkForwardFold(
                    foldIndex: fold,
                    trainSize: trainCandles.count,
                    testSize: testCandles.count,
                    inSampleMetrics: isSummary.metrics,
                    outOfSampleMetrics: oosSummary.metrics,
                    overfitRatio: overfitRatio
                )
                foldResults.append(foldResult)

                // Collect OOS equity returns for aggregate metrics
                allOOSReturns.append(contentsOf: TechnicalIndicators.equityReturns(equityCurve: oosSummary.equityCurve))
            } catch {
                skippedFolds.append(
                    WalkForwardSkippedFold(
                        foldIndex: fold,
                        reason: "Backtest error: \(error.localizedDescription)"
                    )
                )
                continue
            }
        }

        // Aggregate OOS metrics
        let aggregateOOS: Metrics
        if !foldResults.isEmpty {
            let avgReturn = foldResults.map(\.outOfSampleMetrics.totalReturnPct).reduce(0, +) / Double(foldResults.count)
            let avgSharpe = allOOSReturns.isEmpty ? 0 : TechnicalIndicators.sharpeRatio(returns: allOOSReturns)
            let avgDD = foldResults.map(\.outOfSampleMetrics.maxDrawdownPct).reduce(0, +) / Double(foldResults.count)
            let avgWR = foldResults.map(\.outOfSampleMetrics.winRatePct).reduce(0, +) / Double(foldResults.count)
            aggregateOOS = Metrics(totalReturnPct: avgReturn, sharpeRatio: avgSharpe, maxDrawdownPct: avgDD, winRatePct: avgWR)
        } else {
            aggregateOOS = Metrics.empty
        }

        let meanOverfit = foldResults.isEmpty ? 0 : foldResults.map(\.overfitRatio).reduce(0, +) / Double(foldResults.count)

        return WalkForwardResult(
            mode: mode,
            requestedFoldCount: folds,
            folds: foldResults,
            skippedFolds: skippedFolds,
            aggregateOOS: aggregateOOS,
            meanOverfitRatio: meanOverfit
        )
    }
}
