import Foundation

struct PortfolioWeights: Hashable, Sendable {
    let weightsBySymbol: [String: Double]
}
