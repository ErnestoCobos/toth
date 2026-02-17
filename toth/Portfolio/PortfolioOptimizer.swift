import Foundation
import Accelerate

protocol PortfolioOptimizer {
    func optimize(returns: [[Double]], symbols: [String]) -> PortfolioWeights
}

// MARK: - Mean-Variance Optimizer (Inverse-Variance Weighting)

/// Allocates higher weight to lower-variance assets, capped by maxPositionPct.
/// Falls back to equal weights when insufficient data (< 30 return observations per asset).
struct MeanVarianceOptimizer: PortfolioOptimizer {
    let maxPositionPct: Decimal

    func optimize(returns: [[Double]], symbols: [String]) -> PortfolioWeights {
        guard !symbols.isEmpty else { return PortfolioWeights(weightsBySymbol: [:]) }
        guard symbols.count == returns.count else { return equalWeights(symbols) }

        let maxWeight = (maxPositionPct as NSDecimalNumber).doubleValue

        // Check minimum data: need at least 30 return observations per asset
        let hasEnoughData = returns.allSatisfy { $0.count >= 30 }
        guard hasEnoughData else { return equalWeights(symbols) }

        // Compute variance for each asset using vDSP
        var variances: [Double] = []
        for assetReturns in returns {
            let variance = computeVariance(assetReturns)
            variances.append(variance)
        }

        // Check for zero or near-zero variance (degenerate case)
        let allNearZero = variances.allSatisfy { $0 < 1e-12 }
        guard !allNearZero else { return equalWeights(symbols) }

        // Inverse-variance weighting: w_i = (1/var_i) / sum(1/var_j)
        var inverseVars: [Double] = variances.map { v in
            v > 1e-12 ? 1.0 / v : 0
        }

        let sumInvVar = inverseVars.reduce(0.0, +)
        guard sumInvVar > 1e-12 else { return equalWeights(symbols) }

        // Normalize to sum to 1
        for i in inverseVars.indices {
            inverseVars[i] /= sumInvVar
        }

        // Cap at maxPositionPct and renormalize
        var weights: [String: Double] = [:]
        for (i, symbol) in symbols.enumerated() {
            weights[symbol] = min(inverseVars[i], maxWeight)
        }

        let totalWeight = weights.values.reduce(0.0, +)
        if totalWeight > 0, abs(totalWeight - 1.0) > 1e-9 {
            let scale = 1.0 / totalWeight
            for symbol in symbols {
                weights[symbol] = (weights[symbol] ?? 0) * scale
            }
        }

        return PortfolioWeights(weightsBySymbol: weights)
    }

    private func equalWeights(_ symbols: [String]) -> PortfolioWeights {
        let maxWeight = (maxPositionPct as NSDecimalNumber).doubleValue
        var weights: [String: Double] = [:]
        let equalWeight = 1.0 / Double(symbols.count)
        for symbol in symbols {
            weights[symbol] = min(equalWeight, maxWeight)
        }
        let totalWeight = weights.values.reduce(0.0, +)
        if totalWeight > 0, abs(totalWeight - 1.0) > 1e-9 {
            let scale = 1.0 / totalWeight
            for symbol in symbols {
                weights[symbol] = (weights[symbol] ?? 0) * scale
            }
        }
        return PortfolioWeights(weightsBySymbol: weights)
    }

    /// Computes sample variance using vDSP for mean + manual sum-of-squared-deviations.
    private func computeVariance(_ values: [Double]) -> Double {
        let n = values.count
        guard n > 1 else { return 0 }

        var mean: Double = 0
        vDSP_meanvD(values, 1, &mean, vDSP_Length(n))

        // Sum of squared deviations: sum((x_i - mean)^2)
        var deviations = [Double](repeating: 0, count: n)
        var negMean = -mean
        vDSP_vsaddD(values, 1, &negMean, &deviations, 1, vDSP_Length(n))
        var sumSq: Double = 0
        vDSP_dotprD(deviations, 1, deviations, 1, &sumSq, vDSP_Length(n))

        return sumSq / Double(n - 1) // Sample variance
    }
}

// MARK: - Risk Parity Optimizer (Inverse-Volatility Weighting)

/// Allocates weights inversely proportional to volatility (standard deviation of returns).
/// Falls back to equal weights when insufficient data (< 30 return observations per asset).
struct RiskParityOptimizer: PortfolioOptimizer {
    func optimize(returns: [[Double]], symbols: [String]) -> PortfolioWeights {
        guard !symbols.isEmpty else { return PortfolioWeights(weightsBySymbol: [:]) }
        guard symbols.count == returns.count else { return equalWeights(symbols) }

        // Check minimum data
        let hasEnoughData = returns.allSatisfy { $0.count >= 30 }
        guard hasEnoughData else { return equalWeights(symbols) }

        // Compute volatility (stddev) for each asset
        var volatilities: [Double] = []
        for assetReturns in returns {
            let vol = computeStdDev(assetReturns)
            volatilities.append(vol)
        }

        // Check for zero volatility
        let allNearZero = volatilities.allSatisfy { $0 < 1e-12 }
        guard !allNearZero else { return equalWeights(symbols) }

        // Inverse-volatility weighting: w_i = (1/vol_i) / sum(1/vol_j)
        var inverseVols: [Double] = volatilities.map { v in
            v > 1e-12 ? 1.0 / v : 0
        }

        let sumInvVol = inverseVols.reduce(0.0, +)
        guard sumInvVol > 1e-12 else { return equalWeights(symbols) }

        // Normalize
        for i in inverseVols.indices {
            inverseVols[i] /= sumInvVol
        }

        var weights: [String: Double] = [:]
        for (i, symbol) in symbols.enumerated() {
            weights[symbol] = inverseVols[i]
        }

        return PortfolioWeights(weightsBySymbol: weights)
    }

    private func equalWeights(_ symbols: [String]) -> PortfolioWeights {
        let equalWeight = 1.0 / Double(symbols.count)
        var weights: [String: Double] = [:]
        for symbol in symbols {
            weights[symbol] = equalWeight
        }
        return PortfolioWeights(weightsBySymbol: weights)
    }

    /// Computes sample standard deviation using vDSP_normalizeD.
    private func computeStdDev(_ values: [Double]) -> Double {
        let n = values.count
        guard n > 1 else { return 0 }

        var mean: Double = 0
        var stddev: Double = 0
        vDSP_normalizeD(values, 1, nil, 1, &mean, &stddev, vDSP_Length(n))
        return stddev.isNaN ? 0 : stddev
    }
}
