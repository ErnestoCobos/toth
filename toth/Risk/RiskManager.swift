import Foundation

struct RiskLimits: Sendable {
    let maxPositionPct: Decimal
    let maxDailyLossPct: Decimal
    let maxDrawdownPct: Decimal
    let perTradeRiskPct: Decimal
    let stopLossPct: Decimal
    let takeProfitPct: Decimal
    let minNotionalUSDT: Decimal
}

final class RiskManager {
    private let limits: RiskLimits

    init(limits: RiskLimits) {
        self.limits = limits
    }

    func validateOrder(portfolio: Portfolio, order: Order, lastPrice: Double) -> Bool {
        guard lastPrice > 0, order.quantity > 0, !lastPrice.isNaN, !lastPrice.isInfinite else {
            return false
        }
        let notional = Decimal(order.quantity) * Decimal(lastPrice)
        if notional < limits.minNotionalUSDT {
            return false
        }
        if order.side == .buy {
            let equity = portfolio.equityUSDT
            let maxPosition = equity * limits.maxPositionPct
            if notional > maxPosition {
                return false
            }
        }
        return true
    }

    func positionSize(equityUSDT: Decimal, entryPrice: Double, stopPrice: Double) -> Double {
        guard entryPrice > 0, stopPrice > 0, !entryPrice.isNaN, !stopPrice.isNaN else { return 0 }
        let riskPerTrade = equityUSDT * limits.perTradeRiskPct
        let riskPerUnit = abs(entryPrice - stopPrice)
        guard riskPerUnit > 1e-10 else { return 0 }
        let size = (riskPerTrade as NSDecimalNumber).doubleValue / riskPerUnit
        guard size.isFinite else { return 0 }
        return size
    }

    func stopLossPrice(entryPrice: Double, side: OrderSide) -> Double {
        guard entryPrice > 0, !entryPrice.isNaN else { return 0 }
        let pct = (limits.stopLossPct as NSDecimalNumber).doubleValue
        switch side {
        case .buy:
            return entryPrice * (1.0 - pct)
        case .sell:
            return entryPrice * (1.0 + pct)
        }
    }

    func takeProfitPrice(entryPrice: Double, side: OrderSide) -> Double {
        guard entryPrice > 0, !entryPrice.isNaN else { return 0 }
        let pct = (limits.takeProfitPct as NSDecimalNumber).doubleValue
        switch side {
        case .buy:
            return entryPrice * (1.0 + pct)
        case .sell:
            return entryPrice * (1.0 - pct)
        }
    }
}
