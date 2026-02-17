import Foundation

/// Classifies market regime from OHLCV candle data using ADX and ATR.
/// Pure computation — no side effects, no persistence.
struct RegimeDetector {

    let adxPeriod: Int
    let atrPeriod: Int
    let adxTrendThreshold: Double
    let atrHighVolMultiplier: Double

    init(
        adxPeriod: Int = 14,
        atrPeriod: Int = 14,
        adxTrendThreshold: Double = 25,
        atrHighVolMultiplier: Double = 1.5
    ) {
        self.adxPeriod = adxPeriod
        self.atrPeriod = atrPeriod
        self.adxTrendThreshold = adxTrendThreshold
        self.atrHighVolMultiplier = atrHighVolMultiplier
    }

    /// Classify a single regime from the latest candle data.
    /// Requires at least `2 * max(adxPeriod, atrPeriod) + 1` candles.
    func classify(candles: [Candle]) -> MarketRegime {
        let regimes = classifySeries(candles: candles)
        return regimes.last ?? .transitioning
    }

    /// Classify regime for every candle. Returns array of same length as input.
    /// Early values (insufficient lookback) default to `.transitioning`.
    func classifySeries(candles: [Candle]) -> [MarketRegime] {
        let n = candles.count
        guard n > 1 else { return [MarketRegime](repeating: .transitioning, count: n) }

        let highs = candles.map(\.high)
        let lows = candles.map(\.low)
        let closes = candles.map(\.close)

        let adxValues = TechnicalIndicators.adxSeries(highs: highs, lows: lows, closes: closes, period: adxPeriod)
        let atrValues = TechnicalIndicators.atrSeries(highs: highs, lows: lows, closes: closes, period: atrPeriod)

        // Compute median ATR for high-volatility threshold (rolling window of 50 or all available)
        let lookback = min(50, n)

        var regimes = [MarketRegime](repeating: .transitioning, count: n)
        let minBars = 2 * max(adxPeriod, atrPeriod)

        for i in 0..<n {
            guard i >= minBars else { continue }

            let adx = adxValues[i]
            let atr = atrValues[i]

            // Compute median ATR over trailing window for volatility baseline
            let windowStart = max(0, i - lookback + 1)
            let atrWindow = Array(atrValues[windowStart...i]).filter { $0 > 0 }
            let medianATR = median(atrWindow)

            // High volatility: ATR is significantly above its median
            if medianATR > 0 && atr > medianATR * atrHighVolMultiplier {
                regimes[i] = .highVolatility
                continue
            }

            // ADX-based trend vs ranging classification
            if adx >= adxTrendThreshold {
                // Trending — determine direction from price slope (EMA fast vs slow)
                let fastEMA = TechnicalIndicators.emaSeries(closes, period: max(1, adxPeriod / 2))
                let slowEMA = TechnicalIndicators.emaSeries(closes, period: adxPeriod)
                if fastEMA[i] > slowEMA[i] {
                    regimes[i] = .uptrend
                } else {
                    regimes[i] = .downtrend
                }
            } else if adx < adxTrendThreshold * 0.7 {
                // Clearly ranging (ADX well below threshold)
                regimes[i] = .ranging
            } else {
                // ADX in between — transitioning
                regimes[i] = .transitioning
            }
        }

        return regimes
    }

    private func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        } else {
            return sorted[mid]
        }
    }
}
