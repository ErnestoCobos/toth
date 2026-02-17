import Foundation

struct Candle: Identifiable, Hashable, Sendable {
    let id: UUID
    let symbol: String
    let openTime: Date
    let closeTime: Date
    let open: Double
    let high: Double
    let low: Double
    let close: Double
    let volume: Double

    init(symbol: String, openTime: Date, closeTime: Date, open: Double, high: Double, low: Double, close: Double, volume: Double) {
        self.id = UUID()
        self.symbol = symbol
        self.openTime = openTime
        self.closeTime = closeTime
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = volume
    }
}
