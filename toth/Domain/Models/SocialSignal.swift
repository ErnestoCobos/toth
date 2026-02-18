import Foundation

enum SocialSource: String, Sendable {
    case lunarCrush = "LUNAR_CRUSH"
}

struct SocialSignalSnapshot: Identifiable, Hashable, Sendable {
    let id: UUID
    let symbol: String
    let time: Date
    let sentiment: Double
    let galaxyScore: Double
    let altRank: Double
    let socialDominance: Double
    let interactions24h: Double
    let generatedAt: Date
    let source: SocialSource

    let cachedCompositeScore: Double

    init(
        symbol: String,
        time: Date,
        sentiment: Double,
        galaxyScore: Double,
        altRank: Double,
        socialDominance: Double,
        interactions24h: Double,
        generatedAt: Date,
        source: SocialSource = .lunarCrush
    ) {
        self.id = UUID()
        self.symbol = symbol
        self.time = time
        self.sentiment = sentiment
        self.galaxyScore = galaxyScore
        self.altRank = altRank
        self.socialDominance = socialDominance
        self.interactions24h = interactions24h
        self.generatedAt = generatedAt
        self.source = source

        let sentimentNorm = min(max((sentiment - 50.0) / 50.0, -1), 1)
        let galaxyNorm = min(max((galaxyScore - 50.0) / 50.0, -1), 1)
        let altRankNorm = min(max(1.0 - (altRank / 100.0), -1), 1)
        let dominanceNorm = min(max(socialDominance / 10.0, -1), 1)
        self.cachedCompositeScore = (0.40 * sentimentNorm) + (0.30 * galaxyNorm) + (0.20 * altRankNorm) + (0.10 * dominanceNorm)
    }

    func stalenessSeconds(reference: Date = Date()) -> TimeInterval {
        max(0, reference.timeIntervalSince(generatedAt))
    }

    func normalizedCompositeScore() -> Double {
        cachedCompositeScore
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
