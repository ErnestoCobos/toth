import Foundation

final class PaperTradingEngine {
    private let riskManager: RiskManager
    private let slippageBps: Decimal
    private let feeBps: Decimal

    init(riskManager: RiskManager, slippageBps: Decimal, feeBps: Decimal) {
        self.riskManager = riskManager
        self.slippageBps = slippageBps
        self.feeBps = feeBps
    }

    func execute(order: Order, portfolio: Portfolio, lastPrice: Double, executedAt: Date = Date()) -> (Portfolio, Trade)? {
        guard riskManager.validateOrder(portfolio: portfolio, order: order, lastPrice: lastPrice) else {
            return nil
        }
        let slip = (slippageBps as NSDecimalNumber).doubleValue / 10_000.0
        let price = order.side == .buy ? lastPrice * (1.0 + slip) : lastPrice * (1.0 - slip)
        let feeRate = (feeBps as NSDecimalNumber).doubleValue / 10_000.0
        let fee = price * order.quantity * feeRate

        var updated = portfolio
        let cost = Decimal(price * order.quantity + fee)

        switch order.side {
        case .buy:
            guard updated.cashUSDT >= cost else { return nil }
            updated.cashUSDT -= cost
            if let index = updated.positions.firstIndex(where: { $0.symbol == order.symbol }) {
                var pos = updated.positions[index]
                let totalQty = pos.quantity + order.quantity
                let totalCost = pos.averagePrice * pos.quantity + price * order.quantity
                pos.averagePrice = totalCost / totalQty
                pos.quantity = totalQty
                updated.positions[index] = pos
            } else {
                updated.positions.append(Position(symbol: order.symbol, quantity: order.quantity, averagePrice: price))
            }
        case .sell:
            guard let index = updated.positions.firstIndex(where: { $0.symbol == order.symbol }) else { return nil }
            var pos = updated.positions[index]
            guard pos.quantity >= order.quantity else { return nil }
            pos.quantity -= order.quantity
            if pos.quantity < 1e-12 {
                updated.positions.remove(at: index)
            } else {
                updated.positions[index] = pos
            }
            updated.cashUSDT += Decimal(price * order.quantity - fee)
        }

        let trade = Trade(symbol: order.symbol, side: order.side, quantity: order.quantity, price: price, fee: fee, executedAt: executedAt)
        return (updated, trade)
    }
}
