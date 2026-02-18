import Foundation

struct Trade: Identifiable, Hashable, Sendable {
    let id: UUID
    let symbol: String
    let side: OrderSide
    let quantity: Double
    let price: Double
    let fee: Double
    let executedAt: Date

    init(symbol: String, side: OrderSide, quantity: Double, price: Double, fee: Double, executedAt: Date = Date()) {
        self.id = UUID()
        self.symbol = symbol
        self.side = side
        self.quantity = quantity
        self.price = price
        self.fee = fee
        self.executedAt = executedAt
    }
}
