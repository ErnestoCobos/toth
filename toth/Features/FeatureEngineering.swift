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
        for i in 1..<candles.count {
            let ret = rets[i - 1]
            let vol = vols[i]
            let rsi = rsis[i]
            let macd = macds[i]
            let socialLag1 = socialComposite(at: candles[i - 1].closeTime, social: sortedSocial)
            let socialLag3 = averageSocialComposite(
                to: candles[i].closeTime,
                lookbackHours: 3,
                social: sortedSocial
            )
            result.append(FeatureVector(values: ContiguousArray([ret, vol, rsi, macd, socialLag1, socialLag3])))
        }
        return result
    }

    private func socialComposite(at time: Date, social: [SocialSignalSnapshot]) -> Double {
        guard let latest = social.last(where: { $0.time <= time }) else {
            return 0
        }
        return latest.normalizedCompositeScore()
    }

    private func averageSocialComposite(to time: Date, lookbackHours: Int, social: [SocialSignalSnapshot]) -> Double {
        let from = time.addingTimeInterval(-Double(lookbackHours) * 3600)
        let bucket = social.filter { $0.time > from && $0.time <= time }
        guard !bucket.isEmpty else { return 0 }
        let sum = bucket.reduce(0.0) { partial, snapshot in
            partial + snapshot.normalizedCompositeScore()
        }
        return sum / Double(bucket.count)
    }
}
