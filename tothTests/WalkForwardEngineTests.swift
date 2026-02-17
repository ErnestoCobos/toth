import Foundation
import Testing
@testable import toth

private struct WalkForwardBuyThenHoldStrategy: TradingStrategy {
    func signal(candle: Candle, history: [Candle]) -> TradeSignal {
        _ = candle
        return history.count == 1 ? .buy : .hold
    }
}

@MainActor
struct WalkForwardEngineTests {
    @Test
    func walkForwardNormalizesInputOrderBeforeFoldSplit() throws {
        let walkForward = makeWalkForwardEngine()
        let strategy = WalkForwardBuyThenHoldStrategy()
        let sorted = makeCandles(symbol: "BTCUSDT", count: 120)
        let shuffled = makeDeterministicShuffle(sorted)

        let sortedResult = try walkForward.run(candles: sorted, strategy: strategy, mode: .anchored, folds: 5)
        let shuffledResult = try walkForward.run(candles: shuffled, strategy: strategy, mode: .anchored, folds: 5)

        #expect(sortedResult.folds.count == shuffledResult.folds.count)
        #expect(sortedResult.folds.map(\.trainSize) == shuffledResult.folds.map(\.trainSize))
        #expect(sortedResult.folds.map(\.testSize) == shuffledResult.folds.map(\.testSize))
        #expect(approximatelyEqual(sortedResult.aggregateOOS.totalReturnPct, shuffledResult.aggregateOOS.totalReturnPct))
        #expect(approximatelyEqual(sortedResult.aggregateOOS.sharpeRatio, shuffledResult.aggregateOOS.sharpeRatio))
        #expect(approximatelyEqual(sortedResult.aggregateOOS.maxDrawdownPct, shuffledResult.aggregateOOS.maxDrawdownPct))
        #expect(approximatelyEqual(sortedResult.aggregateOOS.winRatePct, shuffledResult.aggregateOOS.winRatePct))
        #expect(approximatelyEqual(sortedResult.meanOverfitRatio, shuffledResult.meanOverfitRatio))
        #expect(sortedResult.requestedFoldCount == 5)
        #expect(shuffledResult.requestedFoldCount == 5)
        #expect(sortedResult.skippedFoldCount == shuffledResult.skippedFoldCount)
        #expect(sortedResult.skippedFolds.map(\.reason) == shuffledResult.skippedFolds.map(\.reason))
        #expect(sortedResult.foldCount + sortedResult.skippedFoldCount == sortedResult.requestedFoldCount)
        #expect(shuffledResult.foldCount + shuffledResult.skippedFoldCount == shuffledResult.requestedFoldCount)
    }

    @Test
    func walkForwardRejectsMixedSymbols() throws {
        let walkForward = makeWalkForwardEngine()
        let strategy = WalkForwardBuyThenHoldStrategy()
        var mixed = makeCandles(symbol: "BTCUSDT", count: 60)
        mixed.append(contentsOf: makeCandles(symbol: "ETHUSDT", count: 60))

        var threwExpectedError = false
        do {
            _ = try walkForward.run(candles: mixed, strategy: strategy, mode: .rolling, folds: 4)
        } catch BacktestEngineError.mixedSymbols(let symbols) {
            threwExpectedError = true
            #expect(symbols == ["BTCUSDT", "ETHUSDT"])
        }

        #expect(threwExpectedError)
    }

    @Test
    func walkForwardReportsSkippedFoldsWhenTrainingWindowIsTooSmall() throws {
        let walkForward = makeWalkForwardEngine()
        let strategy = WalkForwardBuyThenHoldStrategy()
        let candles = makeCandles(symbol: "BTCUSDT", count: 60)

        let result = try walkForward.run(candles: candles, strategy: strategy, mode: .rolling, folds: 5)

        #expect(result.requestedFoldCount == 5)
        #expect(result.foldCount == 0)
        #expect(result.skippedFoldCount == 5)
        #expect(result.hasSkippedFolds)
        #expect(result.aggregateOOS == .empty)
        #expect(result.skippedFolds.allSatisfy { $0.reason.contains("Training window too small") })
    }

    @Test
    func walkForwardRollingRejectsInvalidTrainRatioWithoutCrashing() throws {
        let walkForward = makeWalkForwardEngine()
        let strategy = WalkForwardBuyThenHoldStrategy()
        let candles = makeCandles(symbol: "BTCUSDT", count: 120)

        let result = try walkForward.run(
            candles: candles,
            strategy: strategy,
            mode: .rolling,
            folds: 4,
            trainRatio: 1.0
        )

        #expect(result.requestedFoldCount == 4)
        #expect(result.foldCount == 0)
        #expect(result.skippedFoldCount == 4)
        #expect(result.aggregateOOS == .empty)
        #expect(result.skippedFolds.allSatisfy { $0.reason.contains("Invalid trainRatio") })
    }

    private func makeWalkForwardEngine() -> WalkForwardEngine {
        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "1.00")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "1.00")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let backtest = BacktestEngine(
            paperEngine: PaperTradingEngine(
                riskManager: RiskManager(limits: limits),
                slippageBps: 0,
                feeBps: 0
            ),
            seed: 42,
            startingCapitalUSDT: Decimal(string: "100")!,
            minOrderNotionalUSDT: Decimal(string: "5")!,
            perTradeRiskPct: Decimal(string: "1.00")!
        )
        return WalkForwardEngine(backtestEngine: backtest)
    }

    private func makeCandles(symbol: String, count: Int) -> [Candle] {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return (0..<count).map { index in
            let openTime = start.addingTimeInterval(Double(index) * 3_600)
            let closeTime = openTime.addingTimeInterval(3_599)
            let close = 100.0 + Double(index) * 0.5
            return Candle(
                symbol: symbol,
                openTime: openTime,
                closeTime: closeTime,
                open: close - 0.2,
                high: close + 0.4,
                low: close - 0.4,
                close: close,
                volume: 1_000
            )
        }
    }

    private func makeDeterministicShuffle(_ candles: [Candle]) -> [Candle] {
        var shuffled: [Candle] = []
        for index in stride(from: candles.count - 1, through: 0, by: -2) {
            shuffled.append(candles[index])
        }
        for index in stride(from: 0, to: candles.count, by: 2) {
            shuffled.append(candles[index])
        }
        return shuffled
    }

    private func approximatelyEqual(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9) -> Bool {
        if lhs.isNaN && rhs.isNaN { return true }
        if lhs.isInfinite || rhs.isInfinite { return lhs == rhs }
        return abs(lhs - rhs) <= tolerance
    }
}
