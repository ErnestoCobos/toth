import Foundation

struct Metrics: Hashable, Sendable {
    var totalReturnPct: Double
    var sharpeRatio: Double
    var maxDrawdownPct: Double
    var winRatePct: Double

    static let empty = Metrics(totalReturnPct: 0, sharpeRatio: 0, maxDrawdownPct: 0, winRatePct: 0)
}

struct RegimeBreakdown: Hashable, Sendable {
    let regime: MarketRegime
    let barCount: Int
    let tradeCount: Int
    let returnPct: Double
    let winRatePct: Double
}

// MARK: - Benchmark

struct BenchmarkResult: Hashable, Sendable {
    let buyAndHoldReturnPct: Double
    let buyAndHoldSharpe: Double
    let buyAndHoldMaxDrawdownPct: Double
    let buyAndHoldEquityCurve: [Double]

    /// Strategy alpha = strategy return - buy-and-hold return
    let alphaPct: Double
    /// Strategy Sharpe - B&H Sharpe
    let sharpeDelta: Double

    static let empty = BenchmarkResult(
        buyAndHoldReturnPct: 0, buyAndHoldSharpe: 0, buyAndHoldMaxDrawdownPct: 0,
        buyAndHoldEquityCurve: [], alphaPct: 0, sharpeDelta: 0
    )
}

// MARK: - Extended Analytics (from PerformanceCalculator round-trips)

struct ExtendedAnalytics: Hashable, Sendable {
    let roundTripCount: Int
    let profitFactor: Double
    let sortinoRatio: Double
    let averageWin: Double
    let averageLoss: Double
    let largestWin: Double
    let largestLoss: Double
    let maxConsecutiveWins: Int
    let maxConsecutiveLosses: Int
    let averageHoldingPeriodSeconds: TimeInterval
    let totalFees: Double
    let netPnL: Double

    static let empty = ExtendedAnalytics(
        roundTripCount: 0, profitFactor: 0, sortinoRatio: 0,
        averageWin: 0, averageLoss: 0, largestWin: 0, largestLoss: 0,
        maxConsecutiveWins: 0, maxConsecutiveLosses: 0,
        averageHoldingPeriodSeconds: 0, totalFees: 0, netPnL: 0
    )
}

// MARK: - Data Quality Report

struct DataQualityReport: Hashable, Sendable {
    let totalCandles: Int
    let timeGaps: Int            // gaps > 1.5x expected interval
    let duplicateTimestamps: Int
    let zeroVolumeCandles: Int
    let negativePriceCandles: Int
    let nanOrInfCandles: Int
    let dateRangeStart: Date?
    let dateRangeEnd: Date?
    let expectedIntervalSeconds: TimeInterval

    var isClean: Bool { timeGaps == 0 && duplicateTimestamps == 0 && negativePriceCandles == 0 && nanOrInfCandles == 0 }
    var issueCount: Int { timeGaps + duplicateTimestamps + negativePriceCandles + nanOrInfCandles }

    static let empty = DataQualityReport(
        totalCandles: 0, timeGaps: 0, duplicateTimestamps: 0,
        zeroVolumeCandles: 0, negativePriceCandles: 0, nanOrInfCandles: 0,
        dateRangeStart: nil, dateRangeEnd: nil, expectedIntervalSeconds: 3600
    )
}

// MARK: - BacktestSummary

struct BacktestSummary: Hashable, Sendable {
    let metrics: Metrics
    let trades: [Trade]
    let equityCurve: [Double]
    let regimeBreakdown: [RegimeBreakdown]
    let benchmark: BenchmarkResult
    let extended: ExtendedAnalytics
    let dataQuality: DataQualityReport

    init(
        metrics: Metrics,
        trades: [Trade],
        equityCurve: [Double],
        regimeBreakdown: [RegimeBreakdown] = [],
        benchmark: BenchmarkResult = .empty,
        extended: ExtendedAnalytics = .empty,
        dataQuality: DataQualityReport = .empty
    ) {
        self.metrics = metrics
        self.trades = trades
        self.equityCurve = equityCurve
        self.regimeBreakdown = regimeBreakdown
        self.benchmark = benchmark
        self.extended = extended
        self.dataQuality = dataQuality
    }
}
