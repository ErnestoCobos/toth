import Foundation

/// Classifies the current market environment for regime-aware trading and backtesting.
enum MarketRegime: String, Hashable, Sendable, CaseIterable {
    case uptrend
    case downtrend
    case ranging
    case highVolatility
    case transitioning
}
