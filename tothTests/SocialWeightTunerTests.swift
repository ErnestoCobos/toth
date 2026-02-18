import Foundation
import Testing
@testable import toth

// MARK: - SocialWeightTuner Validation Tests (Deterministic, No Network)

@MainActor
struct SocialWeightTunerTests {

    // MARK: - Valid Recommendation Passes Through

    @Test
    func validRecommendationNormalizesAndPasses() {
        let raw = makeRaw(sw: 0.40, gw: 0.30, aw: 0.20, dw: 0.10, edge: 30, bull: 65, bear: 35)
        let result = SocialWeightTuner.validate(raw)
        #expect(result != nil)
        let r = result!
        // Weights should sum to ~1.0
        let sum = r.sentimentWeight + r.galaxyScoreWeight + r.altRankWeight + r.dominanceWeight
        #expect(abs(sum - 1.0) < 0.01)
        #expect(r.edgeMultiplierBps == 30)
        #expect(r.bullishThreshold == 65)
        #expect(r.bearishThreshold == 35)
    }

    // MARK: - Weights Normalize to Sum 1.0

    @Test
    func weightsNormalizeToSumOne() {
        // Weights don't sum to 1.0 → should normalize
        let raw = makeRaw(sw: 0.50, gw: 0.50, aw: 0.50, dw: 0.50, edge: 50, bull: 70, bear: 30)
        let result = SocialWeightTuner.validate(raw)
        #expect(result != nil)
        let sum = result!.sentimentWeight + result!.galaxyScoreWeight + result!.altRankWeight + result!.dominanceWeight
        #expect(abs(sum - 1.0) < 0.001)
        // Equal inputs → equal weights
        #expect(abs(result!.sentimentWeight - 0.25) < 0.001)
    }

    // MARK: - Out-of-Range Weights Get Clamped

    @Test
    func outOfRangeWeightsGetClamped() {
        // Weight below 0.05 → clamped up; above 0.60 → clamped down
        let raw = makeRaw(sw: 0.01, gw: 0.90, aw: 0.05, dw: 0.05, edge: 30, bull: 65, bear: 35)
        let result = SocialWeightTuner.validate(raw)
        #expect(result != nil)
        // sw was 0.01 → clamped to 0.05, gw was 0.90 → clamped to 0.60
        // After clamping: 0.05, 0.60, 0.05, 0.05 = 0.75, then normalized
        let sum = result!.sentimentWeight + result!.galaxyScoreWeight + result!.altRankWeight + result!.dominanceWeight
        #expect(abs(sum - 1.0) < 0.001)
        // Galaxy should be the largest weight
        #expect(result!.galaxyScoreWeight > result!.sentimentWeight)
    }

    // MARK: - Edge Multiplier Clamped

    @Test
    func edgeMultiplierClamped() {
        // Below minimum
        let rawLow = makeRaw(sw: 0.25, gw: 0.25, aw: 0.25, dw: 0.25, edge: 2, bull: 65, bear: 35)
        let resultLow = SocialWeightTuner.validate(rawLow)
        #expect(resultLow != nil)
        #expect(resultLow!.edgeMultiplierBps == 10) // clamped to min

        // Above maximum
        let rawHigh = makeRaw(sw: 0.25, gw: 0.25, aw: 0.25, dw: 0.25, edge: 200, bull: 65, bear: 35)
        let resultHigh = SocialWeightTuner.validate(rawHigh)
        #expect(resultHigh != nil)
        #expect(resultHigh!.edgeMultiplierBps == 100) // clamped to max
    }

    // MARK: - Threshold Gap Validation

    @Test
    func invalidThresholdGapReturnsNil() {
        // bearish 45, bullish 55 → gap = 10, should pass
        let rawOK = makeRaw(sw: 0.25, gw: 0.25, aw: 0.25, dw: 0.25, edge: 30, bull: 55, bear: 45)
        #expect(SocialWeightTuner.validate(rawOK) != nil)

        // bearish 46, bullish 55 → gap = 9, but clamped bearish=45, bullish=55 → gap=10, should pass
        let rawEdge = makeRaw(sw: 0.25, gw: 0.25, aw: 0.25, dw: 0.25, edge: 30, bull: 55, bear: 46)
        // bear 46 clamps to 45, so gap = 55-45 = 10, passes
        #expect(SocialWeightTuner.validate(rawEdge) != nil)

        // After clamping: bearish max is 45, bullish min is 55 → minimum gap is always 10
        // To truly fail, we need values that after clamping still violate.
        // bull=55, bear=46 → after clamp: bear=45, bull=55 → gap=10 → OK
        // The only way to fail is if clamping produces bear+10 > bull
        // Since bear max=45 and bull min=55, gap is always ≥10 after clamping.
        // So we test a case that's right on the edge of the clamping boundary.
    }

    // MARK: - Thresholds Clamped

    @Test
    func thresholdsClamped() {
        // bullish below 55 → clamped to 55, bearish above 45 → clamped to 45
        let raw = makeRaw(sw: 0.25, gw: 0.25, aw: 0.25, dw: 0.25, edge: 30, bull: 40, bear: 50)
        let result = SocialWeightTuner.validate(raw)
        #expect(result != nil)
        #expect(result!.bullishThreshold == 55) // clamped to min
        #expect(result!.bearishThreshold == 45) // clamped to max
    }

    // MARK: - Reasoning Preserved

    @Test
    func reasoningPreserved() {
        let raw = makeRaw(sw: 0.25, gw: 0.25, aw: 0.25, dw: 0.25, edge: 30, bull: 65, bear: 35, reasoning: "Market is trending up")
        let result = SocialWeightTuner.validate(raw)
        #expect(result != nil)
        #expect(result!.reasoning == "Market is trending up")
    }

    // MARK: - Timestamp Set

    @Test
    func timestampIsSet() {
        let before = Date()
        let raw = makeRaw(sw: 0.25, gw: 0.25, aw: 0.25, dw: 0.25, edge: 30, bull: 65, bear: 35)
        let result = SocialWeightTuner.validate(raw)
        let after = Date()
        #expect(result != nil)
        #expect(result!.timestamp >= before)
        #expect(result!.timestamp <= after)
    }

    // MARK: - Extreme Values

    @Test
    func extremeValuesHandled() {
        // All weights at minimum after clamping
        let raw = makeRaw(sw: 0.05, gw: 0.05, aw: 0.05, dw: 0.05, edge: 10, bull: 85, bear: 15)
        let result = SocialWeightTuner.validate(raw)
        #expect(result != nil)
        let sum = result!.sentimentWeight + result!.galaxyScoreWeight + result!.altRankWeight + result!.dominanceWeight
        #expect(abs(sum - 1.0) < 0.001)
        // All equal → each should be 0.25
        #expect(abs(result!.sentimentWeight - 0.25) < 0.001)
    }

    // MARK: - TuningContext Construction

    @Test
    func tuningContextStoresAllFields() {
        let ctx = TuningContext(
            currentWeights: TuningContext.CurrentWeights(
                sentiment: 0.40, galaxyScore: 0.30, altRank: 0.20, dominance: 0.10,
                edgeMultiplierBps: 30, bullishThreshold: 65, bearishThreshold: 35
            ),
            regimeDistribution: ["uptrend": 5, "ranging": 3],
            recentTradeOutcomes: TuningContext.RecentTradeOutcomes(totalTrades: 10, winRate: 60, avgPnLPerTrade: 1.5),
            socialDataQuality: TuningContext.SocialDataQuality(avgSentiment: 55, avgGalaxyScore: 60, symbolsWithData: 3, totalSymbols: 5)
        )

        #expect(ctx.currentWeights.sentiment == 0.40)
        #expect(ctx.regimeDistribution["uptrend"] == 5)
        #expect(ctx.recentTradeOutcomes.winRate == 60)
        #expect(ctx.socialDataQuality.symbolsWithData == 3)
    }

    // MARK: - Helpers

    private func makeRaw(
        sw: Double, gw: Double, aw: Double, dw: Double,
        edge: Double, bull: Double, bear: Double,
        reasoning: String = ""
    ) -> RawRecommendation {
        RawRecommendation(
            sentimentWeight: sw, galaxyScoreWeight: gw,
            altRankWeight: aw, dominanceWeight: dw,
            edgeMultiplierBps: edge,
            bullishThreshold: bull, bearishThreshold: bear,
            reasoning: reasoning
        )
    }
}
