import Foundation

enum OrderSide: String, Codable, Sendable {
    case buy = "BUY"
    case sell = "SELL"
}

enum OrderType: String, Codable, Sendable {
    case market = "MARKET"
    case limit = "LIMIT"
}

enum OrderStatus: String, Codable, Sendable {
    case new = "NEW"
    case partiallyFilled = "PARTIALLY_FILLED"
    case filled = "FILLED"
    case canceled = "CANCELED"
    case rejected = "REJECTED"
    case expired = "EXPIRED"
}

struct Order: Identifiable, Hashable, Sendable {
    let id: UUID
    let symbol: String
    let side: OrderSide
    let type: OrderType
    let quantity: Double
    let price: Double
    var status: OrderStatus
    let createdAt: Date

    // Exchange metadata — optional for backward compat with paper trading
    var binanceOrderId: Int64?
    var clientOrderId: String?
    var executedQuantity: Double?
    var executedPrice: Double?
    var cumulativeQuoteQty: Double?
    var fills: [OrderFill]?

    init(
        symbol: String,
        side: OrderSide,
        type: OrderType,
        quantity: Double,
        price: Double,
        status: OrderStatus,
        createdAt: Date = Date(),
        binanceOrderId: Int64? = nil,
        clientOrderId: String? = nil,
        executedQuantity: Double? = nil,
        executedPrice: Double? = nil,
        cumulativeQuoteQty: Double? = nil,
        fills: [OrderFill]? = nil
    ) {
        self.id = UUID()
        self.symbol = symbol
        self.side = side
        self.type = type
        self.quantity = quantity
        self.price = price
        self.status = status
        self.createdAt = createdAt
        self.binanceOrderId = binanceOrderId
        self.clientOrderId = clientOrderId
        self.executedQuantity = executedQuantity
        self.executedPrice = executedPrice
        self.cumulativeQuoteQty = cumulativeQuoteQty
        self.fills = fills
    }

    /// Populate exchange metadata from a Binance order response.
    mutating func applyBinanceResponse(_ response: BinanceOrderResponse) {
        self.binanceOrderId = response.orderId
        self.clientOrderId = response.clientOrderId
        self.executedQuantity = response.executedQty
        self.cumulativeQuoteQty = response.cummulativeQuoteQty
        if response.executedQty > 0, response.cummulativeQuoteQty > 0 {
            self.executedPrice = response.cummulativeQuoteQty / response.executedQty
        }
        if let parsed = OrderStatus(rawValue: response.status) {
            self.status = parsed
        }
        self.fills = response.fills.map { f in
            OrderFill(price: f.price, quantity: f.qty, commission: f.commission, commissionAsset: f.commissionAsset)
        }
    }
}

struct OrderFill: Hashable, Sendable {
    let price: Double
    let quantity: Double
    let commission: Double
    let commissionAsset: String
}
