import Foundation
import Testing
@testable import toth

struct PerformanceCalculatorTests {

    // MARK: - Helpers

    private func makeTrade(
        symbol: String = "BTCUSDT",
        side: OrderSide,
        quantity: Double = 1.0,
        price: Double,
        fee: Double = 0.1,
        timeOffset: TimeInterval = 0
    ) -> Trade {
        Trade(
            symbol: symbol,
            side: side,
            quantity: quantity,
            price: price,
            fee: fee,
            executedAt: Date(timeIntervalSince1970: 1_700_000_000 + timeOffset)
        )
    }

    // MARK: - Empty Input

    @Test
    @MainActor
    func emptyTradesReturnsEmpty() {
        let result = PerformanceCalculator.compute(trades: [], startingCapital: 10_000)
        #expect(result.totalTrades == 0)
        #expect(result.winRate == 0)
        #expect(result.netPnL == 0)
    }

    // MARK: - Single Round Trip (Win)

    @Test
    @MainActor
    func singleWinningRoundTrip() {
        let trades = [
            makeTrade(side: .buy, price: 100, fee: 0.5, timeOffset: 0),
            makeTrade(side: .sell, price: 110, fee: 0.5, timeOffset: 3600),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        #expect(result.totalTrades == 1)
        #expect(result.winCount == 1)
        #expect(result.lossCount == 0)
        #expect(result.winRate == 100.0)
        // grossPnL = (110 - 100) * 1.0 = 10
        // fees = 0.5 + 0.5 = 1.0
        // netPnL = 10 - 1 = 9
        #expect(abs(result.netPnL - 9.0) < 0.01)
        #expect(result.profitFactor.isInfinite) // no losses
    }

    // MARK: - Single Round Trip (Loss)

    @Test
    @MainActor
    func singleLosingRoundTrip() {
        let trades = [
            makeTrade(side: .buy, price: 100, fee: 0.5, timeOffset: 0),
            makeTrade(side: .sell, price: 90, fee: 0.5, timeOffset: 3600),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        #expect(result.totalTrades == 1)
        #expect(result.winCount == 0)
        #expect(result.lossCount == 1)
        #expect(result.winRate == 0.0)
        // grossPnL = (90 - 100) * 1 = -10
        // fees = 1.0
        // netPnL = -10 - 1 = -11
        #expect(abs(result.netPnL - (-11.0)) < 0.01)
        #expect(result.profitFactor == 0) // no profits
    }

    // MARK: - Multiple Round Trips

    @Test
    @MainActor
    func multipleRoundTrips() {
        let trades = [
            // Round trip 1: Buy @100, Sell @110 → +10 gross
            makeTrade(side: .buy, price: 100, fee: 0.1, timeOffset: 0),
            makeTrade(side: .sell, price: 110, fee: 0.1, timeOffset: 3600),
            // Round trip 2: Buy @105, Sell @100 → -5 gross
            makeTrade(side: .buy, price: 105, fee: 0.1, timeOffset: 7200),
            makeTrade(side: .sell, price: 100, fee: 0.1, timeOffset: 10800),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        #expect(result.totalTrades == 2)
        #expect(result.winCount == 1)
        #expect(result.lossCount == 1)
        #expect(result.winRate == 50.0)
        #expect(result.maxConsecutiveWins == 1)
        #expect(result.maxConsecutiveLosses == 1)
    }

    // MARK: - Consecutive Streaks

    @Test
    @MainActor
    func consecutiveStreaks() {
        // 3 wins, then 2 losses
        let trades = [
            makeTrade(side: .buy, price: 100, timeOffset: 0),
            makeTrade(side: .sell, price: 110, timeOffset: 1000),
            makeTrade(side: .buy, price: 100, timeOffset: 2000),
            makeTrade(side: .sell, price: 115, timeOffset: 3000),
            makeTrade(side: .buy, price: 100, timeOffset: 4000),
            makeTrade(side: .sell, price: 105, timeOffset: 5000),
            makeTrade(side: .buy, price: 100, timeOffset: 6000),
            makeTrade(side: .sell, price: 90, timeOffset: 7000),
            makeTrade(side: .buy, price: 100, timeOffset: 8000),
            makeTrade(side: .sell, price: 85, timeOffset: 9000),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        #expect(result.maxConsecutiveWins == 3)
        #expect(result.maxConsecutiveLosses == 2)
    }

    // MARK: - Equity Curve

    @Test
    @MainActor
    func equityCurveStartsAtCapitalAndUpdates() {
        let trades = [
            makeTrade(side: .buy, price: 100, fee: 0, timeOffset: 0),
            makeTrade(side: .sell, price: 110, fee: 0, timeOffset: 3600),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        #expect(result.equityCurve.count == 2)
        #expect(result.equityCurve.first?.equity == 10_000)
        #expect(abs((result.equityCurve.last?.equity ?? 0) - 10_010) < 0.01) // +10 PnL
    }

    // MARK: - Per-Symbol Breakdown

    @Test
    @MainActor
    func symbolBreakdownGroupsBySymbol() {
        let trades = [
            makeTrade(symbol: "BTCUSDT", side: .buy, price: 100, fee: 0, timeOffset: 0),
            makeTrade(symbol: "BTCUSDT", side: .sell, price: 110, fee: 0, timeOffset: 1000),
            makeTrade(symbol: "ETHUSDT", side: .buy, price: 50, fee: 0, timeOffset: 2000),
            makeTrade(symbol: "ETHUSDT", side: .sell, price: 45, fee: 0, timeOffset: 3000),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        #expect(result.symbolBreakdown.count == 2)
        // Sorted by P&L descending
        let btc = result.symbolBreakdown.first { $0.symbol == "BTCUSDT" }
        let eth = result.symbolBreakdown.first { $0.symbol == "ETHUSDT" }
        #expect(btc != nil)
        #expect(eth != nil)
        #expect(btc!.pnl > 0)
        #expect(eth!.pnl < 0)
        #expect(btc!.winRate == 100.0)
        #expect(eth!.winRate == 0.0)
    }

    // MARK: - Build Round Trips (FIFO matching)

    @Test
    @MainActor
    func buildRoundTripsFIFOMatching() {
        let trades = [
            makeTrade(side: .buy, quantity: 2.0, price: 100, timeOffset: 0),
            makeTrade(side: .sell, quantity: 1.0, price: 110, timeOffset: 1000),
            makeTrade(side: .sell, quantity: 1.0, price: 105, timeOffset: 2000),
        ]

        let roundTrips = PerformanceCalculator.buildRoundTrips(trades: trades)

        #expect(roundTrips.count == 2)
        #expect(abs(roundTrips[0].quantity - 1.0) < 0.001)
        #expect(abs(roundTrips[0].exitPrice - 110) < 0.001)
        #expect(abs(roundTrips[1].quantity - 1.0) < 0.001)
        #expect(abs(roundTrips[1].exitPrice - 105) < 0.001)
    }

    // MARK: - Only Buys (No Sells) → No Round Trips

    @Test
    @MainActor
    func onlyBuysProducesNoRoundTrips() {
        let trades = [
            makeTrade(side: .buy, price: 100, timeOffset: 0),
            makeTrade(side: .buy, price: 102, timeOffset: 1000),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        // Has trades but no round trips → fallback with 0 metrics
        #expect(result.totalTrades == 2) // counts raw trades
        #expect(result.winCount == 0)
        #expect(result.netPnL == 0)
    }

    // MARK: - Profit Factor

    @Test
    @MainActor
    func profitFactorComputation() {
        let trades = [
            // Win: +10 net (buy @100, sell @110, 0 fee)
            makeTrade(side: .buy, price: 100, fee: 0, timeOffset: 0),
            makeTrade(side: .sell, price: 110, fee: 0, timeOffset: 1000),
            // Loss: -5 net (buy @100, sell @95, 0 fee)
            makeTrade(side: .buy, price: 100, fee: 0, timeOffset: 2000),
            makeTrade(side: .sell, price: 95, fee: 0, timeOffset: 3000),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        // profitFactor = grossProfit / grossLoss = 10 / 5 = 2.0
        #expect(abs(result.profitFactor - 2.0) < 0.01)
    }

    // MARK: - Holding Period

    @Test
    @MainActor
    func averageHoldingPeriodComputed() {
        let trades = [
            // RT1: 3600s hold
            makeTrade(side: .buy, price: 100, timeOffset: 0),
            makeTrade(side: .sell, price: 105, timeOffset: 3600),
            // RT2: 7200s hold
            makeTrade(side: .buy, price: 100, timeOffset: 10000),
            makeTrade(side: .sell, price: 103, timeOffset: 17200),
        ]

        let result = PerformanceCalculator.compute(trades: trades, startingCapital: 10_000)

        // avg = (3600 + 7200) / 2 = 5400
        #expect(abs(result.averageHoldingPeriodSeconds - 5400) < 1.0)
    }
}
