import Foundation
import Testing
@testable import toth

private actor MockDownloadStore: TradingStoreProtocol {
    nonisolated func upsertCandles(_ candles: [Candle], timeframe: String) async throws {}
    nonisolated func loadCandles(symbol: String, timeframe: String, limit: Int) async throws -> [Candle] { [] }
    nonisolated func upsertSocialMetrics(_ snapshots: [SocialSignalSnapshot]) async throws {}
    nonisolated func loadLatestSocialMetric(symbol: String) async throws -> SocialSignalSnapshot? { nil }
    nonisolated func loadSocialMetrics(symbol: String, limit: Int) async throws -> [SocialSignalSnapshot] { [] }
    nonisolated func upsertOrder(_ order: Order) async throws {}
    nonisolated func insertTrade(_ trade: Trade) async throws {}
}

private final class MockDownloadMarketClient: MarketDataClientProtocol {
    nonisolated(unsafe) var startTimes: [Int64] = []
    nonisolated(unsafe) var callCount = 0
    private let intervalMs: Int64

    init(intervalMs: Int64) {
        self.intervalMs = intervalMs
    }

    nonisolated func fetchPriceTicker(symbol: String) async throws -> PriceTicker {
        PriceTicker(symbol: symbol, price: "0")
    }

    nonisolated func fetchExchangeFilters(symbol: String) async throws -> ExchangeSymbolFilters {
        ExchangeSymbolFilters(symbol: symbol, minNotional: 5, stepSize: 0.0001, tickSize: 0.01)
    }

    nonisolated func fetchKlines(
        symbol: String,
        interval: String,
        limit: Int,
        startTime: Int64?,
        endTime: Int64?
    ) async throws -> [Candle] {
        _ = interval
        _ = limit
        _ = endTime
        guard let startTime else { return [] }

        startTimes.append(startTime)
        let index = callCount
        callCount += 1
        if index >= 3 { return [] }

        let openTime = Date(timeIntervalSince1970: Double(startTime) / 1000.0)
        let closeTime = openTime.addingTimeInterval(Double(intervalMs) / 1000.0 - 1)
        return [
            Candle(
                symbol: symbol,
                openTime: openTime,
                closeTime: closeTime,
                open: 100 + Double(index),
                high: 101 + Double(index),
                low: 99 + Double(index),
                close: 100 + Double(index),
                volume: 1_000
            )
        ]
    }
}

@MainActor
struct DataDownloadManagerTests {
    @Test
    func downloadForBacktestAdvancesWithConfiguredTimeframe() async throws {
        var config = AppConfig()
        config.timeFrame = "15m"

        let intervalMs: Int64 = 15 * 60 * 1000
        let market = MockDownloadMarketClient(intervalMs: intervalMs)
        let manager = DataDownloadManager(marketClient: market, store: MockDownloadStore(), config: config)

        let candles = try await manager.downloadForBacktest(symbol: "BTCUSDT", hours: 1)
        let starts = market.startTimes

        #expect(candles.count == 3)
        #expect(starts.count >= 3)
        #expect(starts[1] - starts[0] == intervalMs)
        #expect(starts[2] - starts[1] == intervalMs)
    }
}
