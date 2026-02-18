import Foundation
import Testing
@testable import toth

private struct AlternatingStrategy: TradingStrategy {
    func signal(candle: Candle, history: [Candle]) -> TradeSignal {
        _ = candle
        return history.count.isMultiple(of: 2) ? .sell : .buy
    }
}

private struct BuyThenHoldStrategy: TradingStrategy {
    func signal(candle: Candle, history: [Candle]) -> TradeSignal {
        _ = candle
        return history.count == 1 ? .buy : .hold
    }
}

private struct BuyThenSellStrategy: TradingStrategy {
    func signal(candle: Candle, history: [Candle]) -> TradeSignal {
        _ = candle
        if history.count == 1 { return .buy }
        if history.count == 2 { return .sell }
        return .hold
    }
}

struct BacktestEngineTests {
    @Test
    @MainActor
    func backtestProducesDeterministicOutputWithFixedSeed() throws {
        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "0.50")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "0.02")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let engine = BacktestEngine(
            paperEngine: PaperTradingEngine(
                riskManager: RiskManager(limits: limits),
                slippageBps: Decimal(string: "5")!,
                feeBps: Decimal(string: "10")!
            ),
            seed: 42,
            startingCapitalUSDT: Decimal(string: "100")!,
            minOrderNotionalUSDT: Decimal(string: "5")!
        )
        let candles = makeCandles(count: 120, close: 100)
        let strategy = AlternatingStrategy()

        let first = try engine.run(candles: candles, strategy: strategy)
        let second = try engine.run(candles: candles, strategy: strategy)

        #expect(first.metrics == second.metrics)
        #expect(first.equityCurve == second.equityCurve)
        #expect(tradeSignature(first.trades) == tradeSignature(second.trades))
        #expect(first.trades.count > 0)
    }

    @Test
    @MainActor
    func backtestMarksOpenPositionsToMarketPrice() throws {
        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "1.00")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "1.00")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let engine = BacktestEngine(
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
        let candles = makeCandles(closes: [100, 110, 120, 130])
        let result = try engine.run(candles: candles, strategy: BuyThenHoldStrategy())

        #expect(result.trades.count == 1)
        #expect(result.trades.first?.side == .buy)
        #expect(result.equityCurve.count == candles.count + 1)
        #expect((result.equityCurve.last ?? 0) > (result.equityCurve.first ?? 0))
        #expect(result.metrics.totalReturnPct > 0)
    }

    @Test
    @MainActor
    func backtestSortsCandlesBeforeRunning() throws {
        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "1.00")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "1.00")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let engine = BacktestEngine(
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

        let sorted = makeCandles(closes: [100, 110, 120, 130])
        let shuffled = [sorted[2], sorted[0], sorted[3], sorted[1]]
        let sortedResult = try engine.run(candles: sorted, strategy: BuyThenHoldStrategy())
        let shuffledResult = try engine.run(candles: shuffled, strategy: BuyThenHoldStrategy())

        #expect(abs(sortedResult.metrics.totalReturnPct - shuffledResult.metrics.totalReturnPct) < 0.0001)
        #expect(abs((sortedResult.equityCurve.last ?? 0) - (shuffledResult.equityCurve.last ?? 0)) < 0.0001)
    }

    @Test
    @MainActor
    func backtestRejectsMixedSymbols() throws {
        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "1.00")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "1.00")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let engine = BacktestEngine(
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

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let candles = [
            Candle(symbol: "BTCUSDT", openTime: start, closeTime: start.addingTimeInterval(3_599), open: 100, high: 101, low: 99, close: 100, volume: 1_000),
            Candle(symbol: "ETHUSDT", openTime: start.addingTimeInterval(3_600), closeTime: start.addingTimeInterval(7_199), open: 200, high: 201, low: 199, close: 200, volume: 1_000)
        ]

        var threwExpectedError = false
        do {
            _ = try engine.run(candles: candles, strategy: BuyThenHoldStrategy())
        } catch BacktestEngineError.mixedSymbols(let symbols) {
            threwExpectedError = true
            #expect(symbols == ["BTCUSDT", "ETHUSDT"])
        }

        #expect(threwExpectedError)
    }

    @Test
    @MainActor
    func backtestAllowsSellExitWhenPositionExceedsMaxPositionLimit() throws {
        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "0.10")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "0.05")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let engine = BacktestEngine(
            paperEngine: PaperTradingEngine(
                riskManager: RiskManager(limits: limits),
                slippageBps: 0,
                feeBps: 0
            ),
            seed: 42,
            startingCapitalUSDT: Decimal(string: "100")!,
            minOrderNotionalUSDT: Decimal(string: "5")!,
            perTradeRiskPct: Decimal(string: "0.06")!
        )

        // With one-bar signal delay:
        // buy executes on 2nd candle (~100), sell on 3rd candle (~300).
        // Position notional at sell is intentionally > maxPositionPct * equity.
        let candles = makeCandles(closes: [100, 100, 300])
        let result = try engine.run(candles: candles, strategy: BuyThenSellStrategy())

        #expect(result.trades.count == 2)
        #expect(result.trades.first?.side == .buy)
        #expect(result.trades.last?.side == .sell)
    }

    @Test
    @MainActor
    func backtestDelaysSignalByOneBarToAvoidLookahead() throws {
        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "1.00")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "1.00")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let engine = BacktestEngine(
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
        let candles = makeCandles(closes: [100, 110, 120, 130])
        let result = try engine.run(candles: candles, strategy: BuyThenHoldStrategy())

        #expect(result.trades.count == 1)
        #expect(result.trades.first?.executedAt == candles[1].closeTime)
    }

    private func makeCandles(count: Int, close: Double) -> [Candle] {
        var candles: [Candle] = []
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<count {
            let openTime = start.addingTimeInterval(Double(index) * 3_600)
            let closeTime = openTime.addingTimeInterval(3_599)
            candles.append(
                Candle(
                    symbol: "BTCUSDT",
                    openTime: openTime,
                    closeTime: closeTime,
                    open: close,
                    high: close * 1.001,
                    low: close * 0.999,
                    close: close,
                    volume: 1_000
                )
            )
        }
        return candles
    }

    private func makeCandles(closes: [Double]) -> [Candle] {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return closes.enumerated().map { index, close in
            let openTime = start.addingTimeInterval(Double(index) * 3_600)
            let closeTime = openTime.addingTimeInterval(3_599)
            return Candle(
                symbol: "BTCUSDT",
                openTime: openTime,
                closeTime: closeTime,
                open: close,
                high: close * 1.001,
                low: close * 0.999,
                close: close,
                volume: 1_000
            )
        }
    }

    private func tradeSignature(_ trades: [Trade]) -> [String] {
        trades.map { trade in
            [
                trade.symbol,
                trade.side.rawValue,
                String(format: "%.8f", trade.quantity),
                String(format: "%.8f", trade.price),
                String(format: "%.8f", trade.fee),
                String(format: "%.0f", trade.executedAt.timeIntervalSince1970)
            ].joined(separator: "|")
        }
    }
}
