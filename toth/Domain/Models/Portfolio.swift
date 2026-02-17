import Foundation

struct Portfolio: Hashable, Sendable {
    var cashUSDT: Decimal
    var positions: [Position]

    var equityUSDT: Decimal {
        let positionsValue = positions.reduce(Decimal.zero) { partial, position in
            partial + Decimal(position.quantity * position.averagePrice)
        }
        return cashUSDT + positionsValue
    }

    /// Market-value equity using live prices. Falls back to averagePrice when price unavailable.
    func marketEquity(prices: [String: Double]) -> Decimal {
        var total = cashUSDT
        for pos in positions {
            let price = Decimal(prices[pos.symbol] ?? pos.averagePrice)
            total += Decimal(pos.quantity) * price
        }
        return total
    }
}
