import Foundation

/// Sentiment classification for social signals.
enum SentimentSignal: String, Sendable {
    case bullish
    case neutral
    case bearish
}

/// Richer social signal analysis with configurable weights.
struct SocialAnalysisResult: Sendable {
    let compositeScore: Double          // Weighted composite in [-1, 1]
    let sentimentSignal: SentimentSignal
    let isHighEngagement: Bool
    let confidenceBoost: Double         // 0.0 - 0.15 boost for ML confidence
    let edgeContributionBps: Double     // Directed edge in bps
}

/// Analyzes LunarCrush social signals with configurable weights and thresholds.
struct SocialSignalAnalyzer {
    let sentimentWeight: Double
    let galaxyScoreWeight: Double
    let altRankWeight: Double
    let dominanceWeight: Double
    let edgeMultiplierBps: Double
    let bullishThreshold: Double
    let bearishThreshold: Double

    init(config: AppConfig) {
        self.sentimentWeight = config.socialSentimentWeight
        self.galaxyScoreWeight = config.socialGalaxyScoreWeight
        self.altRankWeight = config.socialAltRankWeight
        self.dominanceWeight = config.socialDominanceWeight
        self.edgeMultiplierBps = config.socialEdgeMultiplierBps
        self.bullishThreshold = config.socialBullishSentimentThreshold
        self.bearishThreshold = config.socialBearishSentimentThreshold
    }

    /// Analyze a social snapshot with configurable weights.
    func analyze(snapshot: SocialSignalSnapshot, signal: MLSignal) -> SocialAnalysisResult {
        // Normalize components to [-1, 1]
        let sentimentNorm = (snapshot.sentiment - 50.0) / 50.0       // 0-100 → [-1, 1]
        let galaxyNorm = (snapshot.galaxyScore - 50.0) / 50.0        // 0-100 → [-1, 1]
        let altRankNorm = 1.0 - (snapshot.altRank / 100.0)           // Lower rank = better → invert
        let dominanceNorm = min(snapshot.socialDominance / 10.0, 1.0) // 0-10% → [0, 1]

        // Weighted composite
        let composite = (sentimentWeight * sentimentNorm.clamped(to: -1...1))
            + (galaxyScoreWeight * galaxyNorm.clamped(to: -1...1))
            + (altRankWeight * altRankNorm.clamped(to: -1...1))
            + (dominanceWeight * dominanceNorm.clamped(to: -1...1))

        // Sentiment classification
        let sentimentSignal: SentimentSignal
        if snapshot.sentiment >= bullishThreshold {
            sentimentSignal = .bullish
        } else if snapshot.sentiment <= bearishThreshold {
            sentimentSignal = .bearish
        } else {
            sentimentSignal = .neutral
        }

        // High engagement: interactions > 50K and galaxy score > 60
        let isHighEngagement = snapshot.interactions24h > 50_000 && snapshot.galaxyScore > 60

        // Confidence boost: strong sentiment alignment with signal gives a small ML confidence boost
        let confidenceBoost: Double
        let signalAligned = (signal == .buy && sentimentSignal == .bullish) || (signal == .sell && sentimentSignal == .bearish)
        let signalContradicts = (signal == .buy && sentimentSignal == .bearish) || (signal == .sell && sentimentSignal == .bullish)

        if signalAligned && isHighEngagement {
            confidenceBoost = 0.12 // Strong alignment + high engagement
        } else if signalAligned {
            confidenceBoost = 0.06 // Aligned but moderate engagement
        } else if signalContradicts {
            confidenceBoost = -0.05 // Contradiction penalty
        } else {
            confidenceBoost = 0.0
        }

        // Edge contribution: directed by signal, scaled by composite strength
        let directedComposite = signal == .buy ? composite : -composite
        let edgeContribution = directedComposite * edgeMultiplierBps

        // Additional alignment bonus/penalty
        let alignmentMultiplier: Double
        if signalAligned {
            alignmentMultiplier = 1.3  // 30% boost for social alignment
        } else if signalContradicts {
            alignmentMultiplier = 0.5  // 50% penalty for social contradiction
        } else {
            alignmentMultiplier = 1.0
        }

        return SocialAnalysisResult(
            compositeScore: composite.clamped(to: -1...1),
            sentimentSignal: sentimentSignal,
            isHighEngagement: isHighEngagement,
            confidenceBoost: confidenceBoost.clamped(to: -0.1...0.15),
            edgeContributionBps: (edgeContribution * alignmentMultiplier).clamped(to: -100...100)
        )
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
