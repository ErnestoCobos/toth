import Foundation
import Testing
@testable import toth

struct SQLiteStoreTests {
    @Test
    func upsertAndLoadCandlesAndSocialMetrics() async throws {
        let dbURL = uniqueTempDBURL()
        let store = SQLiteStore(databaseURL: dbURL)

        let openTime = Date(timeIntervalSince1970: 1_700_000_000)
        let closeTime = openTime.addingTimeInterval(3599)
        let first = Candle(
            symbol: "BTCUSDT",
            openTime: openTime,
            closeTime: closeTime,
            open: 100,
            high: 101,
            low: 99,
            close: 100.5,
            volume: 12
        )
        let updated = Candle(
            symbol: "BTCUSDT",
            openTime: openTime,
            closeTime: closeTime,
            open: 100,
            high: 102,
            low: 98.5,
            close: 101.25,
            volume: 25
        )

        try await store.upsertCandles([first], timeframe: "1h")
        try await store.upsertCandles([updated], timeframe: "1h")
        let loaded = try await store.loadCandles(symbol: "BTCUSDT", timeframe: "1h", limit: 10)
        #expect(loaded.count == 1)
        #expect(abs(loaded[0].close - 101.25) < 0.000001)
        #expect(abs(loaded[0].high - 102) < 0.000001)

        let social = SocialSignalSnapshot(
            symbol: "BTCUSDT",
            time: openTime,
            sentiment: 62,
            galaxyScore: 68,
            altRank: 15,
            socialDominance: 1.7,
            interactions24h: 120_000,
            generatedAt: openTime.addingTimeInterval(90),
            source: .lunarCrush
        )
        try await store.upsertSocialMetrics([social])
        let latest = try await store.loadLatestSocialMetric(symbol: "BTCUSDT")
        #expect(latest != nil)
        #expect(latest?.symbol == "BTCUSDT")

        let history = try await store.loadSocialMetrics(symbol: "BTCUSDT", limit: 5)
        #expect(history.count == 1)
        #expect(abs(history[0].sentiment - 62) < 0.000001)
    }

    @Test
    func insertTradeAndLoadTrades() async throws {
        let dbURL = uniqueTempDBURL()
        let store = SQLiteStore(databaseURL: dbURL)

        let trade = Trade(
            symbol: "ETHUSDT",
            side: .buy,
            quantity: 0.2,
            price: 3200,
            fee: 0.64,
            executedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try await store.insertTrade(trade)
        let trades = try await store.loadTrades(symbol: "ETHUSDT", limit: 10)
        #expect(trades.count == 1)
        #expect(trades[0].side == .buy)
        #expect(abs(trades[0].quantity - 0.2) < 0.000001)
    }

    @Test
    func pruneOldDataRemovesExpiredRows() async throws {
        let dbURL = uniqueTempDBURL()
        let store = SQLiteStore(databaseURL: dbURL)

        let oldTime = Date(timeIntervalSince1970: 1_600_000_000)
        let recentTime = Date()
        let oldCandle = Candle(
            symbol: "BTCUSDT", openTime: oldTime, closeTime: oldTime.addingTimeInterval(3599),
            open: 100, high: 101, low: 99, close: 100, volume: 1
        )
        let recentCandle = Candle(
            symbol: "BTCUSDT", openTime: recentTime, closeTime: recentTime.addingTimeInterval(3599),
            open: 200, high: 201, low: 199, close: 200, volume: 2
        )
        try await store.upsertCandles([oldCandle, recentCandle], timeframe: "1h")
        try await store.pruneOldData(olderThan: 30 * 24 * 3600)
        let loaded = try await store.loadCandles(symbol: "BTCUSDT", timeframe: "1h", limit: 100)
        #expect(loaded.count == 1)
        #expect(abs(loaded[0].close - 200) < 0.01)
    }

    private func uniqueTempDBURL() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("toth-tests-\(UUID().uuidString).sqlite")
    }
}
