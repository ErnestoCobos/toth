import Foundation

struct Position: Identifiable, Hashable, Sendable {
    let id: UUID
    let symbol: String
    var quantity: Double
    var averagePrice: Double
    var unrealizedPnl: Double

    // Trailing stop-loss fields (in-memory only, not persisted to SQLite)
    var highWaterMark: Double   // Tracks highest price since entry
    var entryATR: Double        // ATR at time of entry, for trailing offset

    init(symbol: String, quantity: Double, averagePrice: Double, unrealizedPnl: Double = 0, highWaterMark: Double? = nil, entryATR: Double = 0) {
        self.id = UUID()
        self.symbol = symbol
        self.quantity = quantity
        self.averagePrice = averagePrice
        self.unrealizedPnl = unrealizedPnl
        self.highWaterMark = highWaterMark ?? averagePrice
        self.entryATR = entryATR
    }
}
