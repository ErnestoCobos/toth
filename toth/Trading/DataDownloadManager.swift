import Foundation

/// Orchestrates batch downloading of historical kline data from Binance.
/// Downloads in pages of up to 1000 candles, respecting rate limits.
final class DataDownloadManager {
    private let marketClient: MarketDataClientProtocol
    private let store: TradingStoreProtocol
    private let config: AppConfig

    /// Progress snapshot published to AppState.
    struct DownloadProgress: Sendable {
        let symbol: String
        let currentSymbolIndex: Int
        let totalSymbols: Int
        let candlesDownloaded: Int
        let isComplete: Bool
        let error: String?
    }

    /// Callback for progress updates.
    var onProgress: (@MainActor (DownloadProgress) -> Void)?

    init(marketClient: MarketDataClientProtocol, store: TradingStoreProtocol, config: AppConfig) {
        self.marketClient = marketClient
        self.store = store
        self.config = config
    }

    /// Download historical candles for all configured symbols.
    /// Downloads up to `hours` hours of data (default: 300 = ~12.5 days).
    /// Uses paged requests of 1000 candles each.
    func downloadHistory(hours: Int = 300) async {
        let symbols = config.tradingSymbols
        let intervalMs = intervalMilliseconds(for: config.timeFrame)
        let oneHourMs: Int64 = 3_600_000
        let pageSize = 1000

        for (symbolIndex, symbol) in symbols.enumerated() {
            var totalDownloaded = 0
            let endTime = Int64(Date().timeIntervalSince1970 * 1000)
            let startTime = endTime - Int64(hours) * oneHourMs
            var currentStart = startTime

            while currentStart < endTime {
                do {
                    let candles = try await marketClient.fetchKlines(
                        symbol: symbol,
                        interval: config.timeFrame,
                        limit: pageSize,
                        startTime: currentStart,
                        endTime: nil
                    )

                    guard !candles.isEmpty else { break }

                    try await store.upsertCandles(candles, timeframe: config.timeFrame)
                    totalDownloaded += candles.count

                    emitProgress(DownloadProgress(
                        symbol: symbol,
                        currentSymbolIndex: symbolIndex,
                        totalSymbols: symbols.count,
                        candlesDownloaded: totalDownloaded,
                        isComplete: false,
                        error: nil
                    ))

                    // Advance start time past the last candle
                    if let lastCandle = candles.last {
                        let lastOpenMs = Int64(lastCandle.openTime.timeIntervalSince1970 * 1000)
                        currentStart = lastOpenMs + intervalMs
                    } else {
                        break
                    }

                    // Small delay between pages to be respectful
                    if candles.count == pageSize {
                        try? await Task.sleep(nanoseconds: 200_000_000) // 200ms
                    }

                } catch is CancellationError {
                    return
                } catch {
                    AppLogger.warn("Download failed for \(symbol): \(error.localizedDescription)")
                    emitProgress(DownloadProgress(
                        symbol: symbol,
                        currentSymbolIndex: symbolIndex,
                        totalSymbols: symbols.count,
                        candlesDownloaded: totalDownloaded,
                        isComplete: false,
                        error: error.localizedDescription
                    ))
                    break // Move to next symbol
                }
            }
        }

        // Also download higher-timeframe candles for multi-TF analysis
        let htfInterval = MultiTimeframeAnalyzer.higherTimeframe(for: config.timeFrame)
        if htfInterval != config.timeFrame {
            for symbol in symbols {
                do {
                    let htfCandles = try await marketClient.fetchKlines(
                        symbol: symbol,
                        interval: htfInterval,
                        limit: 200,
                        startTime: nil,
                        endTime: nil
                    )
                    if !htfCandles.isEmpty {
                        try await store.upsertCandles(htfCandles, timeframe: htfInterval)
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                } catch is CancellationError {
                    return
                } catch {
                    AppLogger.warn("HTF download failed for \(symbol) (\(htfInterval)): \(error.localizedDescription)")
                }
            }
        }

        // Final completion
        emitProgress(DownloadProgress(
            symbol: "",
            currentSymbolIndex: symbols.count,
            totalSymbols: symbols.count,
            candlesDownloaded: 0,
            isComplete: true,
            error: nil
        ))
    }

    /// Download candles for a single symbol and return them directly.
    /// Useful for backtesting.
    func downloadForBacktest(symbol: String, hours: Int = 300) async throws -> [Candle] {
        let intervalMs = intervalMilliseconds(for: config.timeFrame)
        let oneHourMs: Int64 = 3_600_000
        let pageSize = 1000
        let endTime = Int64(Date().timeIntervalSince1970 * 1000)
        let startTime = endTime - Int64(hours) * oneHourMs
        var currentStart = startTime
        var allCandles: [Candle] = []

        while currentStart < endTime {
            let candles = try await marketClient.fetchKlines(
                symbol: symbol,
                interval: config.timeFrame,
                limit: pageSize,
                startTime: currentStart,
                endTime: nil
            )

            guard !candles.isEmpty else { break }
            allCandles.append(contentsOf: candles)

            if let lastCandle = candles.last {
                let lastOpenMs = Int64(lastCandle.openTime.timeIntervalSince1970 * 1000)
                currentStart = lastOpenMs + intervalMs
            } else {
                break
            }

            if candles.count == pageSize {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }

        return allCandles
    }

    private func emitProgress(_ progress: DownloadProgress) {
        guard let onProgress else { return }
        Task { @MainActor in
            onProgress(progress)
        }
    }

    private func intervalMilliseconds(for interval: String) -> Int64 {
        guard interval.count >= 2 else { return 3_600_000 }
        let unit = interval.last!
        let valueText = String(interval.dropLast())
        guard let value = Int64(valueText), value > 0 else { return 3_600_000 }

        switch unit {
        case "m":
            return value * 60_000
        case "h":
            return value * 3_600_000
        case "d":
            return value * 86_400_000
        case "w":
            return value * 604_800_000
        case "M":
            return value * 2_592_000_000 // Approximate month interval (~30 days) used by Binance for pagination.
        default:
            return 3_600_000
        }
    }
}
