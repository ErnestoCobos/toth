import Foundation
import Testing
@testable import toth

private final class MockMarketClient: MarketDataClientProtocol {
    nonisolated(unsafe) var priceBySymbol: [String: String] = [:]
    nonisolated(unsafe) var filtersBySymbol: [String: ExchangeSymbolFilters] = [:]

    nonisolated func fetchPriceTicker(symbol: String) async throws -> PriceTicker {
        let price = priceBySymbol[symbol] ?? "0"
        return PriceTicker(symbol: symbol, price: price)
    }

    nonisolated func fetchExchangeFilters(symbol: String) async throws -> ExchangeSymbolFilters {
        filtersBySymbol[symbol] ?? ExchangeSymbolFilters(symbol: symbol, minNotional: 5, stepSize: 0.0001, tickSize: 0.01)
    }

    nonisolated func fetchKlines(symbol: String, interval: String, limit: Int, startTime: Int64?, endTime: Int64?) async throws -> [Candle] {
        []
    }
}

private final class MockSocialClient: SocialDataClientProtocol {
    nonisolated(unsafe) var snapshots: [SocialSignalSnapshot] = []

    nonisolated func fetchSnapshot(symbols: [String]) async throws -> [SocialSignalSnapshot] {
        _ = symbols
        return snapshots
    }

    nonisolated func resolveFreshSnapshots(
        fetched: [SocialSignalSnapshot],
        persisted: [String: SocialSignalSnapshot],
        stalenessThresholdSeconds: TimeInterval,
        referenceTime: Date
    ) -> [String: SocialSignalSnapshot] {
        let fetchedMap = Dictionary(uniqueKeysWithValues: fetched.map { ($0.symbol, $0) })
        let keys = Set(fetchedMap.keys).union(persisted.keys)
        var result: [String: SocialSignalSnapshot] = [:]
        for symbol in keys {
            if let item = fetchedMap[symbol], item.stalenessSeconds(reference: referenceTime) <= stalenessThresholdSeconds {
                result[symbol] = item
                continue
            }
            if let item = persisted[symbol], item.stalenessSeconds(reference: referenceTime) <= stalenessThresholdSeconds {
                result[symbol] = item
            }
        }
        return result
    }
}

private struct MockMLClient: MLInferenceClient {
    let output: MLSignal

    nonisolated func predict(features: FeatureVector) async throws -> MLPrediction {
        _ = features
        return MLPrediction(signal: output, confidence: 0.8)
    }
}

@MainActor
struct TradingCoordinatorTests {
    @Test
    func runOnceExecutesPaperTradeAndPersistsResults() async throws {
        var config = AppConfig()
        config.tradingSymbols = ["BTCUSDT"]
        config.timeFrame = "1h"
        config.startingCapitalUSDT = 1_000
        config.perTradeRiskPct = Decimal(string: "0.10")!
        config.minNotionalUSDT = 5
        config.feeBps = 2
        config.slippageBps = 2
        config.minEdgeOverCostBps = 1
        config.socialStalenessThresholdSeconds = 7_200
        config.lunarCrushEnabled = true

        let market = MockMarketClient()
        market.priceBySymbol["BTCUSDT"] = "140.0"
        market.filtersBySymbol["BTCUSDT"] = ExchangeSymbolFilters(symbol: "BTCUSDT", minNotional: 5, stepSize: 0.0001, tickSize: 0.01)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let social = MockSocialClient()
        social.snapshots = [
            SocialSignalSnapshot(
                symbol: "BTC",
                time: now,
                sentiment: 70,
                galaxyScore: 72,
                altRank: 10,
                socialDominance: 2.1,
                interactions24h: 200_000,
                generatedAt: now,
                source: .lunarCrush
            )
        ]

        let dbURL = uniqueTempDBURL()
        let store = SQLiteStore(databaseURL: dbURL)
        try await store.upsertCandles(makeTrendingCandles(symbol: "BTCUSDT", end: now), timeframe: "1h")

        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "0.50")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "0.10")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let paperEngine = PaperTradingEngine(
            riskManager: RiskManager(limits: limits),
            slippageBps: config.slippageBps,
            feeBps: config.feeBps
        )
        let engine = PaperTradingEngineAdapter(paperEngine: paperEngine)

        let coordinator = TradingCoordinator(
            config: config,
            marketClient: market,
            socialClient: social,
            mlClient: MockMLClient(output: .buy),
            store: store,
            engine: engine,
            portfolio: Portfolio(cashUSDT: 1_000, positions: [])
        )

        let report = await coordinator.runOnce(referenceTime: now)
        let storedTrades = try await store.loadTrades(symbol: "BTCUSDT", limit: 20)

        #expect(report.decisions.count == 1, "Expected 1 decision, got \(report.decisions.count). Social: \(report.socialDataStatus)")
        guard report.decisions.count == 1 else { return }
        #expect(report.decisions[0].action == .executed, "Expected .executed, got \(report.decisions[0].action): \(report.decisions[0].reason)")
        #expect(report.executedTrades.count == 1)
        #expect(report.orders.count == 1)
        #expect(report.portfolio.positions.count == 1)
        #expect(storedTrades.count == 1)
    }

    @Test
    func runOnceClosesMultiplePositionsWithoutIndexInvalidation() async throws {
        var config = AppConfig()
        config.tradingSymbols = []
        config.timeFrame = "1h"
        config.startingCapitalUSDT = 1_000
        config.perTradeRiskPct = Decimal(string: "0.10")!
        config.minNotionalUSDT = 5
        config.feeBps = 0
        config.slippageBps = 0
        config.lunarCrushEnabled = false

        let market = MockMarketClient()
        market.priceBySymbol["BTCUSDT"] = "110.0"
        market.priceBySymbol["ETHUSDT"] = "60.0"
        market.filtersBySymbol["BTCUSDT"] = ExchangeSymbolFilters(symbol: "BTCUSDT", minNotional: 5, stepSize: 0.0001, tickSize: 0.01)
        market.filtersBySymbol["ETHUSDT"] = ExchangeSymbolFilters(symbol: "ETHUSDT", minNotional: 5, stepSize: 0.0001, tickSize: 0.01)

        let dbURL = uniqueTempDBURL()
        let store = SQLiteStore(databaseURL: dbURL)

        let limits = RiskLimits(
            maxPositionPct: Decimal(string: "1.00")!,
            maxDailyLossPct: Decimal(string: "0.10")!,
            maxDrawdownPct: Decimal(string: "0.25")!,
            perTradeRiskPct: Decimal(string: "0.10")!,
            stopLossPct: Decimal(string: "0.02")!,
            takeProfitPct: Decimal(string: "0.04")!,
            minNotionalUSDT: Decimal(string: "5")!
        )
        let paperEngine = PaperTradingEngine(
            riskManager: RiskManager(limits: limits),
            slippageBps: 0,
            feeBps: 0
        )
        let engine = PaperTradingEngineAdapter(paperEngine: paperEngine)

        let startingPortfolio = Portfolio(
            cashUSDT: 100,
            positions: [
                Position(symbol: "BTCUSDT", quantity: 1, averagePrice: 100),
                Position(symbol: "ETHUSDT", quantity: 1, averagePrice: 50)
            ]
        )

        let coordinator = TradingCoordinator(
            config: config,
            marketClient: market,
            socialClient: nil,
            mlClient: MockMLClient(output: .hold),
            store: store,
            engine: engine,
            portfolio: startingPortfolio
        )

        let now = Date(timeIntervalSince1970: 1_700_100_000)
        let report = await coordinator.runOnce(referenceTime: now)
        let btcTrades = try await store.loadTrades(symbol: "BTCUSDT", limit: 10)
        let ethTrades = try await store.loadTrades(symbol: "ETHUSDT", limit: 10)

        #expect(report.orders.count == 2)
        #expect(report.executedTrades.count == 2)
        #expect(report.portfolio.positions.isEmpty)
        #expect(report.decisions.count == 2)
        #expect(report.decisions.allSatisfy { $0.action == .executed && $0.signal == .sell })
        #expect(btcTrades.count == 1)
        #expect(ethTrades.count == 1)
    }

    private func makeTrendingCandles(symbol: String, end: Date) -> [Candle] {
        let start = end.addingTimeInterval(-Double(40 * 3600))
        return (0..<40).map { index in
            let openTime = start.addingTimeInterval(Double(index) * 3600)
            let closeTime = openTime.addingTimeInterval(3599)
            let close = 100 + Double(index) * 0.8
            return Candle(
                symbol: symbol,
                openTime: openTime,
                closeTime: closeTime,
                open: close * 0.999,
                high: close * 1.002,
                low: close * 0.998,
                close: close,
                volume: 1_000 + Double(index)
            )
        }
    }

    private func uniqueTempDBURL() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("toth-coordinator-\(UUID().uuidString).sqlite")
    }
}
