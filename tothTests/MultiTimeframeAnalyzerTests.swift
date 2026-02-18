import Foundation
import Testing
@testable import toth

struct MultiTimeframeAnalyzerTests {

    // MARK: - Helpers

    private func makeCandles(count: Int, trend: Trend = .flat, startPrice: Double = 100) -> [Candle] {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return (0..<count).map { i in
            let drift: Double
            switch trend {
            case .up:   drift = Double(i) * 0.5
            case .down: drift = -Double(i) * 0.5
            case .flat: drift = 0
            }
            let price = startPrice + drift
            let openTime = start.addingTimeInterval(Double(i) * 14_400) // 4h candles
            return Candle(
                symbol: "BTCUSDT",
                openTime: openTime,
                closeTime: openTime.addingTimeInterval(14_399),
                open: price * 0.999,
                high: price * 1.002,
                low: price * 0.998,
                close: price,
                volume: 1_000
            )
        }
    }

    private enum Trend { case up, down, flat }

    // MARK: - Insufficient Data

    @Test
    @MainActor
    func insufficientDataReturnsNeutralMultiplier() {
        let analyzer = MultiTimeframeAnalyzer(minCandlesRequired: 30)
        let candles = makeCandles(count: 10) // well below 30

        let result = analyzer.analyze(htfCandles: candles, ltfSignal: .buy, ltfRegime: .uptrend)

        #expect(result.multiplier == 1.0)
        #expect(result.htfTrend == .insufficientData)
    }

    // MARK: - Bullish HTF + Buy Signal → Confirms

    @Test
    @MainActor
    func bullishHTFConfirmsBuySignal() {
        let analyzer = MultiTimeframeAnalyzer(minCandlesRequired: 30)
        let candles = makeCandles(count: 50, trend: .up, startPrice: 80)

        let result = analyzer.analyze(htfCandles: candles, ltfSignal: .buy, ltfRegime: .uptrend)

        #expect(result.multiplier > 1.0)
        #expect(result.htfTrend == .bullish)
    }

    // MARK: - Bearish HTF + Buy Signal → Weakens

    @Test
    @MainActor
    func bearishHTFWeakensBuySignal() {
        let analyzer = MultiTimeframeAnalyzer(minCandlesRequired: 30)
        let candles = makeCandles(count: 50, trend: .down, startPrice: 120)

        let result = analyzer.analyze(htfCandles: candles, ltfSignal: .buy, ltfRegime: .ranging)

        #expect(result.multiplier < 1.0)
        #expect(result.htfTrend == .bearish)
    }

    // MARK: - Bearish HTF + Sell Signal → Confirms

    @Test
    @MainActor
    func bearishHTFConfirmsSellSignal() {
        let analyzer = MultiTimeframeAnalyzer(minCandlesRequired: 30)
        let candles = makeCandles(count: 50, trend: .down, startPrice: 120)

        let result = analyzer.analyze(htfCandles: candles, ltfSignal: .sell, ltfRegime: .downtrend)

        #expect(result.multiplier > 1.0)
        #expect(result.htfTrend == .bearish)
    }

    // MARK: - Bullish HTF + Sell Signal → Weakens

    @Test
    @MainActor
    func bullishHTFWeakensSellSignal() {
        let analyzer = MultiTimeframeAnalyzer(minCandlesRequired: 30)
        let candles = makeCandles(count: 50, trend: .up, startPrice: 80)

        let result = analyzer.analyze(htfCandles: candles, ltfSignal: .sell, ltfRegime: .ranging)

        #expect(result.multiplier < 1.0)
        #expect(result.htfTrend == .bullish)
    }

    // MARK: - Hold Signal → Neutral Multiplier

    @Test
    @MainActor
    func holdSignalReturnsNearNeutral() {
        let analyzer = MultiTimeframeAnalyzer(minCandlesRequired: 30)
        let candles = makeCandles(count: 50, trend: .up, startPrice: 80)

        let result = analyzer.analyze(htfCandles: candles, ltfSignal: .hold, ltfRegime: .ranging)

        // Hold signal produces minimal multiplier change (only regime bonus possible)
        #expect(result.multiplier >= 0.95 && result.multiplier <= 1.1)
    }

    // MARK: - Multiplier Clamping

    @Test
    @MainActor
    func multiplierIsClamped() {
        let analyzer = MultiTimeframeAnalyzer(minCandlesRequired: 30)

        // Strong bullish
        let upCandles = makeCandles(count: 50, trend: .up, startPrice: 50)
        let confirming = analyzer.analyze(htfCandles: upCandles, ltfSignal: .buy, ltfRegime: .uptrend)
        #expect(confirming.multiplier <= 1.5)
        #expect(confirming.multiplier >= 0.4)

        // Strong bearish against buy
        let downCandles = makeCandles(count: 50, trend: .down, startPrice: 150)
        let opposing = analyzer.analyze(htfCandles: downCandles, ltfSignal: .buy, ltfRegime: .downtrend)
        #expect(opposing.multiplier <= 1.5)
        #expect(opposing.multiplier >= 0.4)
    }

    // MARK: - Higher Timeframe Mapping

    @Test
    @MainActor
    func higherTimeframeMapping() {
        #expect(MultiTimeframeAnalyzer.higherTimeframe(for: "1m") == "15m")
        #expect(MultiTimeframeAnalyzer.higherTimeframe(for: "5m") == "15m")
        #expect(MultiTimeframeAnalyzer.higherTimeframe(for: "15m") == "1h")
        #expect(MultiTimeframeAnalyzer.higherTimeframe(for: "1h") == "4h")
        #expect(MultiTimeframeAnalyzer.higherTimeframe(for: "4h") == "12h")
        #expect(MultiTimeframeAnalyzer.higherTimeframe(for: "1d") == "1w")
        #expect(MultiTimeframeAnalyzer.higherTimeframe(for: "unknown") == "4h")
    }
}
