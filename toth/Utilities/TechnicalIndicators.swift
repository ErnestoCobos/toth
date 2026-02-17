import Foundation
import Accelerate

/// Vectorized technical indicator computation using Apple Accelerate (NEON SIMD on M4).
/// Shared utility for FeatureEngineering and HybridSignalStrategy.
struct TechnicalIndicators {

    // MARK: - Return Series

    /// Computes period-over-period returns: (close[i] - close[i-1]) / close[i-1].
    /// Returns array of length (closes.count - 1).
    static func returnSeries(closes: [Double]) -> [Double] {
        guard closes.count > 1 else { return [] }
        let n = closes.count - 1
        let previous = Array(closes.prefix(n))
        let current = Array(closes.suffix(n))
        var diff = [Double](repeating: 0, count: n)
        vDSP.subtract(previous, current, result: &diff) // previous - current (negative of what we want)
        // Negate to get current - previous
        var negOne = -1.0
        vDSP_vsmulD(diff, 1, &negOne, &diff, 1, vDSP_Length(n))
        // Divide by previous (safe division)
        var safePrev = previous
        let epsilon = 1e-10
        var eps = epsilon
        vDSP_vthrD(safePrev, 1, &eps, &safePrev, 1, vDSP_Length(n)) // clamp to >= epsilon
        var result = [Double](repeating: 0, count: n)
        vDSP_vdivD(safePrev, 1, diff, 1, &result, 1, vDSP_Length(n))
        return result
    }

    // MARK: - Volatility Series

    /// Computes abs(high - low) / close per bar.
    /// Returns array of same length as input.
    static func volatilitySeries(highs: [Double], lows: [Double], closes: [Double]) -> [Double] {
        let n = highs.count
        guard n > 0, lows.count == n, closes.count == n else { return [] }
        var range = [Double](repeating: 0, count: n)
        vDSP.subtract(lows, highs, result: &range) // lows - highs (negative)
        vDSP.absolute(range, result: &range) // abs(high - low)
        var safeCloses = closes
        let epsilon = 1e-10
        var eps = epsilon
        vDSP_vthrD(safeCloses, 1, &eps, &safeCloses, 1, vDSP_Length(n))
        var result = [Double](repeating: 0, count: n)
        vDSP_vdivD(safeCloses, 1, range, 1, &result, 1, vDSP_Length(n))
        return result
    }

    // MARK: - EMA Series

    /// Exponential Moving Average. Sequential dependency — pre-allocates output buffer.
    /// Returns array of same length as input.
    static func emaSeries(_ values: [Double], period: Int) -> [Double] {
        guard !values.isEmpty, period > 0 else { return [] }
        let k = 2.0 / Double(period + 1)
        let oneMinusK = 1.0 - k
        var result = ContiguousArray<Double>(repeating: 0, count: values.count)
        result[0] = values[0]
        for i in 1..<values.count {
            result[i] = values[i] * k + result[i - 1] * oneMinusK
        }
        return Array(result)
    }

    // MARK: - MACD Series

    /// MACD = EMA(fast) - EMA(slow). Vectorized subtraction after EMA computation.
    /// Returns array of same length as input.
    static func macdSeries(closes: [Double], fast: Int = 12, slow: Int = 26) -> [Double] {
        let emaFast = emaSeries(closes, period: fast)
        let emaSlow = emaSeries(closes, period: slow)
        guard emaFast.count == emaSlow.count, !emaFast.isEmpty else { return [] }
        var result = [Double](repeating: 0, count: emaFast.count)
        vDSP.subtract(emaSlow, emaFast, result: &result) // emaSlow - emaFast (negative of MACD)
        var negOne = -1.0
        vDSP_vsmulD(result, 1, &negOne, &result, 1, vDSP_Length(result.count))
        return result
    }

    // MARK: - RSI Series

    /// RSI series using vectorized diff + clip, then sequential Wilder's smoothing.
    /// Returns array of length (closes.count). First `period` values use simple average.
    static func rsiSeries(closes: [Double], period: Int = 14) -> [Double] {
        guard closes.count > 1 else { return closes.isEmpty ? [] : [50.0] }

        // 1. Compute diffs vectorized: diff[i] = closes[i+1] - closes[i]
        let n = closes.count - 1
        let prev = Array(closes.prefix(n))
        let curr = Array(closes.suffix(n))
        var diffs = [Double](repeating: 0, count: n)
        vDSP.subtract(prev, curr, result: &diffs)
        var negOne = -1.0
        vDSP_vsmulD(diffs, 1, &negOne, &diffs, 1, vDSP_Length(n))

        // 2. Separate gains and losses using vDSP clip
        var gains = [Double](repeating: 0, count: n)
        var losses = [Double](repeating: 0, count: n)
        var zero = 0.0
        var bigVal = Double.greatestFiniteMagnitude
        // gains = max(diffs, 0)
        vDSP_vclipD(diffs, 1, &zero, &bigVal, &gains, 1, vDSP_Length(n))
        // losses = max(-diffs, 0)
        var negDiffs = [Double](repeating: 0, count: n)
        vDSP_vnegD(diffs, 1, &negDiffs, 1, vDSP_Length(n))
        vDSP_vclipD(negDiffs, 1, &zero, &bigVal, &losses, 1, vDSP_Length(n))

        // 3. Build RSI series with simple average for first window, then output per position
        var rsiResult = [Double](repeating: 50.0, count: closes.count)

        // For positions before we have enough data, return 50 (neutral)
        guard n >= period else {
            return rsiResult
        }

        // Initial average gain/loss over first `period` diffs
        var avgGain = 0.0
        var avgLoss = 0.0
        for i in 0..<period {
            avgGain += gains[i]
            avgLoss += losses[i]
        }
        avgGain /= Double(period)
        avgLoss /= Double(period)

        // RSI at index period (the first valid RSI)
        if avgLoss == 0 {
            rsiResult[period] = 100
        } else {
            let rs = avgGain / avgLoss
            rsiResult[period] = 100 - (100 / (1 + rs))
        }

        // Subsequent RSI values using Wilder's smoothing
        for i in period..<n {
            avgGain = (avgGain * Double(period - 1) + gains[i]) / Double(period)
            avgLoss = (avgLoss * Double(period - 1) + losses[i]) / Double(period)
            if avgLoss == 0 {
                rsiResult[i + 1] = 100
            } else {
                let rs = avgGain / avgLoss
                rsiResult[i + 1] = 100 - (100 / (1 + rs))
            }
        }

        return rsiResult
    }

    // MARK: - Realized Volatility

    /// Standard deviation of returns over a lookback window.
    /// Returns array of same length as closes (early values are 0).
    static func realizedVolatilitySeries(closes: [Double], lookback: Int) -> [Double] {
        guard closes.count > lookback, lookback > 1 else {
            return [Double](repeating: 0, count: closes.count)
        }
        let returns = returnSeries(closes: closes)
        var result = [Double](repeating: 0, count: closes.count)

        for i in lookback..<returns.count {
            let window = Array(returns[(i - lookback)..<i])
            var mean: Double = 0
            var stddev: Double = 0
            vDSP_normalizeD(window, 1, nil, 1, &mean, &stddev, vDSP_Length(lookback))
            result[i + 1] = stddev.isNaN ? 0 : stddev
        }
        return result
    }

    // MARK: - Sharpe Ratio (vectorized)

    /// Single-pass mean + stddev using vDSP_normalize.
    static func sharpeRatio(returns: [Double]) -> Double {
        guard returns.count > 1 else { return 0 }
        var mean: Double = 0
        var stddev: Double = 0
        vDSP_normalizeD(returns, 1, nil, 1, &mean, &stddev, vDSP_Length(returns.count))
        guard stddev > 0, !stddev.isNaN else { return 0 }
        return (mean / stddev) * sqrt(Double(returns.count))
    }

    // MARK: - Max Drawdown (vectorized subtract/divide)

    /// Computes max drawdown from an equity curve.
    static func maxDrawdown(equityCurve: [Double]) -> Double {
        guard let first = equityCurve.first, equityCurve.count > 1 else { return 0 }

        // Running max (sequential dependency)
        var runningMax = [Double](repeating: 0, count: equityCurve.count)
        runningMax[0] = first
        for i in 1..<equityCurve.count {
            runningMax[i] = max(runningMax[i - 1], equityCurve[i])
        }

        // drawdown = (runningMax - equity) / runningMax (vectorized)
        let n = vDSP_Length(equityCurve.count)
        var numerator = [Double](repeating: 0, count: equityCurve.count)
        vDSP.subtract(equityCurve, runningMax, result: &numerator) // equity - runningMax (negative)
        var negOne = -1.0
        vDSP_vsmulD(numerator, 1, &negOne, &numerator, 1, n) // runningMax - equity (positive)

        var safeMax = runningMax
        var eps = 1e-10
        vDSP_vthrD(safeMax, 1, &eps, &safeMax, 1, n) // avoid division by zero

        var drawdowns = [Double](repeating: 0, count: equityCurve.count)
        vDSP_vdivD(safeMax, 1, numerator, 1, &drawdowns, 1, n) // numerator / safeMax

        var maxDD: Double = 0
        vDSP_maxvD(drawdowns, 1, &maxDD, n)
        return maxDD
    }

    // MARK: - Equity Returns (vectorized)

    /// Computes period returns from equity curve: (eq[i] - eq[i-1]) / eq[i-1].
    static func equityReturns(equityCurve: [Double]) -> [Double] {
        return returnSeries(closes: equityCurve)
    }

    // MARK: - True Range Series

    /// True Range = max(high-low, |high-prevClose|, |low-prevClose|).
    /// Returns array of same length as input. First element uses high-low only.
    static func trueRangeSeries(highs: [Double], lows: [Double], closes: [Double]) -> [Double] {
        let n = highs.count
        guard n > 0, lows.count == n, closes.count == n else { return [] }

        var tr = [Double](repeating: 0, count: n)
        tr[0] = highs[0] - lows[0]

        for i in 1..<n {
            let hl = highs[i] - lows[i]
            let hpc = abs(highs[i] - closes[i - 1])
            let lpc = abs(lows[i] - closes[i - 1])
            tr[i] = max(hl, max(hpc, lpc))
        }
        return tr
    }

    // MARK: - Wilder Smoothing

    /// Wilder's smoothing (used for ATR and ADX):
    /// smooth[i] = smooth[i-1] - smooth[i-1]/period + value[i]/period.
    /// First `period` values use simple average as seed.
    /// Returns array of same length as input. Values before `period` are 0.
    static func wilderSmooth(_ values: [Double], period: Int) -> [Double] {
        let n = values.count
        guard n >= period, period > 0 else { return [Double](repeating: 0, count: n) }

        var result = [Double](repeating: 0, count: n)

        // Seed: simple average of first `period` values
        var sum = 0.0
        for i in 0..<period {
            sum += values[i]
        }
        result[period - 1] = sum / Double(period)

        // Wilder's smoothing for remaining values
        let pf = Double(period)
        for i in period..<n {
            result[i] = result[i - 1] - result[i - 1] / pf + values[i] / pf
        }
        return result
    }

    // MARK: - ATR Series

    /// Average True Range using Wilder's smoothing.
    /// Returns array of same length as input. Values before `period` are 0.
    static func atrSeries(highs: [Double], lows: [Double], closes: [Double], period: Int = 14) -> [Double] {
        let tr = trueRangeSeries(highs: highs, lows: lows, closes: closes)
        return wilderSmooth(tr, period: period)
    }

    // MARK: - ADX Series

    /// Average Directional Index.
    /// Computes +DI, -DI, DX, then smooths DX with Wilder's method.
    /// Returns array of same length as input. Values before 2*period are 0.
    static func adxSeries(highs: [Double], lows: [Double], closes: [Double], period: Int = 14) -> [Double] {
        let n = highs.count
        guard n > 1, lows.count == n, closes.count == n, period > 0 else {
            return [Double](repeating: 0, count: n)
        }
        guard n >= period else {
            return [Double](repeating: 0, count: n)
        }

        // Step 1: Compute +DM and -DM
        var plusDM = [Double](repeating: 0, count: n)
        var minusDM = [Double](repeating: 0, count: n)

        for i in 1..<n {
            let upMove = highs[i] - highs[i - 1]
            let downMove = lows[i - 1] - lows[i]
            if upMove > downMove && upMove > 0 {
                plusDM[i] = upMove
            }
            if downMove > upMove && downMove > 0 {
                minusDM[i] = downMove
            }
        }

        // Step 2: Wilder-smooth +DM, -DM, and TR
        let tr = trueRangeSeries(highs: highs, lows: lows, closes: closes)
        let smoothedPlusDM = wilderSmooth(plusDM, period: period)
        let smoothedMinusDM = wilderSmooth(minusDM, period: period)
        let smoothedTR = wilderSmooth(tr, period: period)

        // Step 3: +DI, -DI, DX
        var dx = [Double](repeating: 0, count: n)
        for i in (period - 1)..<n {
            let atr = smoothedTR[i]
            guard atr > 1e-10 else { continue }
            let pdi = (smoothedPlusDM[i] / atr) * 100
            let mdi = (smoothedMinusDM[i] / atr) * 100
            let diSum = pdi + mdi
            guard diSum > 1e-10 else { continue }
            dx[i] = (abs(pdi - mdi) / diSum) * 100
        }

        // Step 4: Smooth DX to get ADX
        let adx = wilderSmooth(dx, period: period)
        return adx
    }
}
