import Foundation

struct PriceTicker: Codable, Sendable {
    let symbol: String
    let price: String
}

struct ExchangeSymbolFilters: Hashable, Sendable {
    let symbol: String
    let minNotional: Double
    let stepSize: Double
    let tickSize: Double

    init(symbol: String, minNotional: Double, stepSize: Double, tickSize: Double) {
        self.symbol = symbol
        self.minNotional = minNotional
        self.stepSize = stepSize
        self.tickSize = tickSize
    }

    func normalizeQuantity(_ quantity: Double) -> Double {
        guard stepSize > 0 else { return quantity }
        let steps = floor(quantity / stepSize)
        return max(0, steps * stepSize)
    }

    func normalizePrice(_ price: Double) -> Double {
        guard tickSize > 0 else { return price }
        let ticks = floor(price / tickSize)
        return max(0, ticks * tickSize)
    }

    func isTradable(quantity: Double, price: Double) -> Bool {
        let normalizedQty = normalizeQuantity(quantity)
        let normalizedPrice = normalizePrice(price)
        guard normalizedQty > 0, normalizedPrice > 0 else { return false }
        return (normalizedQty * normalizedPrice) >= minNotional
    }
}
