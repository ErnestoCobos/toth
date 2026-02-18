import Foundation

/// Analyzes higher-timeframe candle data to confirm or weaken lower-TF signals.
/// Pure computation — no side effects, no persistence.
///
/// Usage:
///   let mtf = MultiTimeframeAnalyzer()
///   let confirmation = mtf.analyze(htfCandles: daily4hCandles, ltfSignal: .buy, ltfRegime: .uptrend)
///   let adjustedEdge = rawEdge * confirmation.multiplier
struct MultiTimeframeAnalyzer {

    let emaPeriodFast: Int
    let emaPeriodSlow: Int
    let rsiPeriod: Int
    let adxPeriod: Int
    let adxTrendThreshold: Double
    let rsiBullishThreshold: Double
    let rsiBearishThreshold: Double
    let minCandlesRequired: Int

    init(
        emaPeriodFast: Int = 8,
        emaPeriodSlow: Int = 21,
        rsiPeriod: Int = 14,
        adxPeriod: Int = 14,
        adxTrendThreshold: Double = 25,
        rsiBullishThreshold: Double = 55,
        rsiBearishThreshold: Double = 45,
        minCandlesRequired: Int = 30
    ) {
        self.emaPeriodFast = emaPeriodFast
        self.emaPeriodSlow = emaPeriodSlow
        self.rsiPeriod = rsiPeriod
        self.adxPeriod = adxPeriod
        self.adxTrendThreshold = adxTrendThreshold
        self.rsiBullishThreshold = rsiBullishThreshold
        self.rsiBearishThreshold = rsiBearishThreshold
        self.minCandlesRequired = minCandlesRequired
    }

    // MARK: - Public Result

    struct Confirmation: Sendable {
        /// Multiplier applied to edge: > 1.0 = confirming, < 1.0 = weakening, 1.0 = neutral
        let multiplier: Double
        /// Detected higher-timeframe trend direction
        let htfTrend: HTFTrend
        /// Human-readable reason
        let reason: String
    }

    enum HTFTrend: String, Sendable {
        case bullish
        case bearish
        case neutral
        case insufficientData
    }

    // MARK: - Analyze

    /// Analyze higher-timeframe candles to produce a confirmation multiplier for the lower-TF signal.
    ///
    /// - Parameters:
    ///   - htfCandles: Higher-timeframe candles (e.g., 4h candles for 1h trading)
    ///   - ltfSignal: The signal from the lower-timeframe analysis (.buy, .sell, .hold)
    ///   - ltfRegime: The market regime detected on the lower timeframe
    /// - Returns: A `Confirmation` with multiplier and reasoning
    func analyze(htfCandles: [Candle], ltfSignal: MLSignal, ltfRegime: MarketRegime) -> Confirmation {
        guard htfCandles.count >= minCandlesRequired else {
            return Confirmation(
                multiplier: 1.0,
                htfTrend: .insufficientData,
                reason: "HTF: \(htfCandles.count)/\(minCandlesRequired) candles (insufficient)"
            )
        }

        let closes = htfCandles.map(\.close)
        let highs = htfCandles.map(\.high)
        let lows = htfCandles.map(\.low)

        // Compute indicators on HTF
        let emaFast = TechnicalIndicators.emaSeries(closes, period: emaPeriodFast)
        let emaSlow = TechnicalIndicators.emaSeries(closes, period: emaPeriodSlow)
        let rsis = TechnicalIndicators.rsiSeries(closes: closes, period: rsiPeriod)
        let adxValues = TechnicalIndicators.adxSeries(highs: highs, lows: lows, closes: closes, period: adxPeriod)

        guard let lastFast = emaFast.last,
              let lastSlow = emaSlow.last,
              let lastRSI = rsis.last,
              let lastADX = adxValues.last else {
            return Confirmation(multiplier: 1.0, htfTrend: .insufficientData, reason: "HTF: indicator computation failed")
        }

        // Determine HTF trend
        let emaTrendBullish = lastFast > lastSlow
        let rsiBullish = lastRSI > rsiBullishThreshold
        let rsiBearish = lastRSI < rsiBearishThreshold
        let isTrending = lastADX >= adxTrendThreshold

        let htfTrend: HTFTrend
        if emaTrendBullish && rsiBullish {
            htfTrend = .bullish
        } else if !emaTrendBullish && rsiBearish {
            htfTrend = .bearish
        } else {
            htfTrend = .neutral
        }

        // Slope confirmation: recent EMA direction (last 3 bars)
        let slopeConfirming: Bool
        if emaFast.count >= 3 {
            let recentSlope = emaFast[emaFast.count - 1] - emaFast[emaFast.count - 3]
            slopeConfirming = (ltfSignal == .buy && recentSlope > 0) || (ltfSignal == .sell && recentSlope < 0)
        } else {
            slopeConfirming = false
        }

        // Compute confirmation multiplier
        var multiplier = 1.0
        var reasons: [String] = []

        switch ltfSignal {
        case .buy:
            if htfTrend == .bullish {
                multiplier += 0.20  // Strong HTF confirmation
                reasons.append("HTF bullish trend confirms buy")
            } else if htfTrend == .bearish {
                multiplier -= 0.30  // Against HTF trend
                reasons.append("HTF bearish trend opposes buy")
            }

            if isTrending && emaTrendBullish {
                multiplier += 0.10
                reasons.append("HTF trending (ADX=\(String(format: "%.1f", lastADX)))")
            }

            if slopeConfirming {
                multiplier += 0.05
                reasons.append("HTF EMA slope confirms")
            }

        case .sell:
            if htfTrend == .bearish {
                multiplier += 0.20
                reasons.append("HTF bearish trend confirms sell")
            } else if htfTrend == .bullish {
                multiplier -= 0.30
                reasons.append("HTF bullish trend opposes sell")
            }

            if isTrending && !emaTrendBullish {
                multiplier += 0.10
                reasons.append("HTF trending (ADX=\(String(format: "%.1f", lastADX)))")
            }

            if slopeConfirming {
                multiplier += 0.05
                reasons.append("HTF EMA slope confirms")
            }

        case .hold:
            break
        }

        // Regime alignment bonus
        if ltfRegime == .uptrend && htfTrend == .bullish {
            multiplier += 0.05
            reasons.append("LTF+HTF both bullish")
        } else if ltfRegime == .downtrend && htfTrend == .bearish {
            multiplier += 0.05
            reasons.append("LTF+HTF both bearish")
        }

        // Clamp multiplier
        multiplier = max(0.4, min(1.5, multiplier))

        let reason = reasons.isEmpty
            ? "HTF \(htfTrend.rawValue) (EMA=\(String(format: "%.1f", lastFast))/\(String(format: "%.1f", lastSlow)), RSI=\(String(format: "%.1f", lastRSI)), ADX=\(String(format: "%.1f", lastADX)))"
            : reasons.joined(separator: "; ")

        return Confirmation(
            multiplier: multiplier,
            htfTrend: htfTrend,
            reason: reason
        )
    }

    /// Map a lower timeframe to its higher-timeframe counterpart for confirmation.
    /// Returns the HTF interval string for Binance API.
    static func higherTimeframe(for ltfInterval: String) -> String {
        switch ltfInterval {
        case "1m", "3m", "5m": return "15m"
        case "15m":            return "1h"
        case "30m":            return "2h"
        case "1h":             return "4h"
        case "2h":             return "6h"
        case "4h":             return "12h"
        case "6h", "8h":      return "1d"
        case "12h":            return "3d"
        case "1d":             return "1w"
        default:               return "4h"
        }
    }
}
