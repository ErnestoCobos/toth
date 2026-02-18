import Foundation

struct FeatureVector: Hashable, Sendable {
    let values: ContiguousArray<Double>
}

struct FeatureEngineering {
    func computeFeatures(candles: [Candle]) -> [FeatureVector] {
        computeFeatures(candles: candles, socialSnapshots: [])
    }

    func computeFeatures(candles: [Candle], socialSnapshots: [SocialSignalSnapshot]) -> [FeatureVector] {
        guard candles.count > 1 else { return [] }
        let sortedSocial = socialSnapshots.sorted { $0.time < $1.time }
        let socialTimes = sortedSocial.map(\.time)
        let socialScores = sortedSocial.map { $0.normalizedCompositeScore() }

        // Bulk-extract price arrays once (no per-candle Array slicing)
        let closes = candles.map(\.close)
        let highs = candles.map(\.high)
        let lows = candles.map(\.low)

        // Compute all 4 technical series in bulk via Accelerate/vDSP
        let rets = TechnicalIndicators.returnSeries(closes: closes)         // length: n-1
        let vols = TechnicalIndicators.volatilitySeries(highs: highs, lows: lows, closes: closes) // length: n
        let rsis = TechnicalIndicators.rsiSeries(closes: closes, period: 14) // length: n
        let macds = TechnicalIndicators.macdSeries(closes: closes, fast: 12, slow: 26) // length: n

        // Single pass to assemble feature vectors (only social lookups remain per-candle)
        var result: [FeatureVector] = []
        result.reserveCapacity(candles.count - 1)
        let lookbackSeconds = TimeInterval(3 * 3600)
        var lagIndex = -1
        var windowStart = 0
        var windowEnd = -1
        var windowSum = 0.0

        for i in 1..<candles.count {
            let ret = rets[i - 1]
            let vol = vols[i]
            let rsi = rsis[i]
            let macd = macds[i]

            let lagTime = candles[i - 1].closeTime
            while lagIndex + 1 < socialTimes.count, socialTimes[lagIndex + 1] <= lagTime {
                lagIndex += 1
            }
            let socialLag1 = lagIndex >= 0 ? socialScores[lagIndex] : 0

            let currentTime = candles[i].closeTime
            while windowEnd + 1 < socialTimes.count, socialTimes[windowEnd + 1] <= currentTime {
                windowEnd += 1
                windowSum += socialScores[windowEnd]
            }
            let from = currentTime.addingTimeInterval(-lookbackSeconds)
            while windowStart <= windowEnd, socialTimes[windowStart] <= from {
                windowSum -= socialScores[windowStart]
                windowStart += 1
            }
            let windowCount = max(0, windowEnd - windowStart + 1)
            let socialLag3 = windowCount > 0 ? windowSum / Double(windowCount) : 0

            result.append(FeatureVector(values: ContiguousArray([ret, vol, rsi, macd, socialLag1, socialLag3])))
        }
        return result
    }
}
