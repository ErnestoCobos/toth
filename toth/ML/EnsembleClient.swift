import Foundation

/// Ensemble ML client combining XGBoost (primary) and DeepSeek (secondary).
/// Runs both in parallel, applies weighted combination with agreement boost / disagreement penalty.
struct EnsembleClient: MLInferenceClient {
    let primary: MLInferenceClient      // XGBoost / Python service
    let secondary: MLInferenceClient    // DeepSeek LLM
    let primaryWeight: Double
    let secondaryWeight: Double

    init(primary: MLInferenceClient, secondary: MLInferenceClient, primaryWeight: Double = 0.65, secondaryWeight: Double = 0.35) {
        self.primary = primary
        self.secondary = secondary
        self.primaryWeight = primaryWeight
        self.secondaryWeight = secondaryWeight
    }

    nonisolated func predict(features: FeatureVector) async throws -> MLPrediction {
        // Run both models in parallel
        async let primaryResult = safePrimary(features: features)
        async let secondaryResult = safeSecondary(features: features)

        let p = await primaryResult
        let s = await secondaryResult

        return combine(primary: p, secondary: s)
    }

    /// Full predict with MarketContext — passes context to DeepSeek while
    /// still using FeatureVector for XGBoost.
    nonisolated func predict(features: FeatureVector, context: MarketContext) async throws -> MLPrediction {
        async let primaryResult = safePrimary(features: features)
        async let secondaryResult = safeSecondaryWithContext(context: context)

        let p = await primaryResult
        let s = await secondaryResult

        return combine(primary: p, secondary: s)
    }

    // MARK: - Safe wrappers (no throw propagation — degrade to hold)

    private nonisolated func safePrimary(features: FeatureVector) async -> MLPrediction {
        do {
            return try await primary.predict(features: features)
        } catch {
            AppLogger.warn("Ensemble: primary (XGBoost) failed: \(error.localizedDescription)")
            return MLPrediction(signal: .hold, confidence: 0)
        }
    }

    private nonisolated func safeSecondary(features: FeatureVector) async -> MLPrediction {
        do {
            return try await secondary.predict(features: features)
        } catch {
            AppLogger.warn("Ensemble: secondary (DeepSeek) failed: \(error.localizedDescription)")
            return MLPrediction(signal: .hold, confidence: 0)
        }
    }

    private nonisolated func safeSecondaryWithContext(context: MarketContext) async -> MLPrediction {
        if let ds = secondary as? DeepSeekSignalClient {
            do {
                return try await ds.predict(context: context)
            } catch {
                AppLogger.warn("Ensemble: secondary (DeepSeek) context predict failed: \(error.localizedDescription)")
                return MLPrediction(signal: .hold, confidence: 0)
            }
        }
        // Fallback to feature-based predict (shouldn't happen with correct wiring)
        return MLPrediction(signal: .hold, confidence: 0)
    }

    // MARK: - Combination Logic

    private nonisolated func combine(primary p: MLPrediction, secondary s: MLPrediction) -> MLPrediction {
        // Both hold → hold
        if p.signal == .hold && s.signal == .hold {
            return MLPrediction(signal: .hold, confidence: 0)
        }

        // Agreement boost: both models agree on direction
        if p.signal == s.signal {
            let boostedConfidence = min(1.0, (p.confidence * primaryWeight + s.confidence * secondaryWeight) * 1.2)
            AppLogger.info("Ensemble: AGREEMENT on \(p.signal.rawValue) — boosted confidence \(String(format: "%.2f", boostedConfidence))")
            return MLPrediction(signal: p.signal, confidence: boostedConfidence)
        }

        // Disagreement: one hold, one directional → use the directional one with penalty
        if p.signal == .hold {
            let penalized = s.confidence * secondaryWeight * 0.7
            AppLogger.info("Ensemble: primary=hold, secondary=\(s.signal.rawValue) — penalized confidence \(String(format: "%.2f", penalized))")
            return MLPrediction(signal: s.signal, confidence: penalized)
        }
        if s.signal == .hold {
            let penalized = p.confidence * primaryWeight * 0.85
            AppLogger.info("Ensemble: primary=\(p.signal.rawValue), secondary=hold — penalized confidence \(String(format: "%.2f", penalized))")
            return MLPrediction(signal: p.signal, confidence: penalized)
        }

        // Conflict: opposite signals (buy vs sell) → defer to primary with heavy penalty
        let conflictConfidence = p.confidence * primaryWeight * 0.5
        AppLogger.info("Ensemble: CONFLICT primary=\(p.signal.rawValue) vs secondary=\(s.signal.rawValue) — heavy penalty confidence \(String(format: "%.2f", conflictConfidence))")
        return MLPrediction(signal: p.signal, confidence: conflictConfidence)
    }
}
