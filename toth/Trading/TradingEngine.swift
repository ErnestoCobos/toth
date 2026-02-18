import Foundation

/// Unified protocol for paper and live trade execution.
/// Paper engine executes synchronously (simulated fills).
/// Real engine places orders on Binance and parses responses.
protocol TradingEngine {
    func executeTrade(order: Order, portfolio: Portfolio, lastPrice: Double, executedAt: Date) async throws -> (Portfolio, Trade)?
}

// MARK: - Paper Trading Engine wrapper

/// Wraps PaperTradingEngine's synchronous execute() in the async TradingEngine protocol.
struct PaperTradingEngineAdapter: TradingEngine {
    let paperEngine: PaperTradingEngine

    func executeTrade(order: Order, portfolio: Portfolio, lastPrice: Double, executedAt: Date) async throws -> (Portfolio, Trade)? {
        return paperEngine.execute(order: order, portfolio: portfolio, lastPrice: lastPrice, executedAt: executedAt)
    }
}

// MARK: - Real Trading Engine (Binance)

final class RealTradingEngine: TradingEngine {
    private let restClient: BinanceRESTClient
    private let riskManager: RiskManager

    init(restClient: BinanceRESTClient, riskManager: RiskManager) {
        self.restClient = restClient
        self.riskManager = riskManager
    }

    func executeTrade(order: Order, portfolio: Portfolio, lastPrice: Double, executedAt: Date) async throws -> (Portfolio, Trade)? {
        // Validate risk limits before placing on exchange
        guard riskManager.validateOrder(portfolio: portfolio, order: order, lastPrice: lastPrice) else {
            AppLogger.warn("RealTradingEngine: Risk rejected \(order.symbol) \(order.side.rawValue)")
            return nil
        }

        // Place order on Binance
        let responseData = try await restClient.placeOrder(
            symbol: order.symbol,
            side: order.side,
            type: order.type,
            quantity: order.quantity,
            price: order.type == .limit ? order.price : nil
        )

        // Parse response
        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let binanceResponse = BinanceOrderResponse.from(json: json) else {
            AppLogger.error("RealTradingEngine: Failed to parse Binance order response for \(order.symbol)")
            throw BinanceAPIError.invalidResponse
        }

        // Only process if order was filled or partially filled
        guard binanceResponse.executedQty > 0 else {
            AppLogger.info("RealTradingEngine: Order \(binanceResponse.orderId) not filled (status: \(binanceResponse.status))")
            return nil
        }

        // Compute fill price and fee from fills array
        let avgPrice: Double
        let totalFee: Double
        if !binanceResponse.fills.isEmpty {
            let totalQtyFromFills = binanceResponse.fills.reduce(0.0) { $0 + $1.qty }
            let weightedPrice = binanceResponse.fills.reduce(0.0) { $0 + ($1.price * $1.qty) }
            avgPrice = totalQtyFromFills > 0 ? weightedPrice / totalQtyFromFills : lastPrice
            totalFee = binanceResponse.fills.reduce(0.0) { $0 + $1.commission }
        } else {
            // Fallback: compute from cumulative
            avgPrice = binanceResponse.executedQty > 0 ? binanceResponse.cummulativeQuoteQty / binanceResponse.executedQty : lastPrice
            totalFee = 0
        }

        let executedQty = binanceResponse.executedQty

        // Update portfolio locally
        var updated = portfolio
        switch order.side {
        case .buy:
            let cost = Decimal(avgPrice * executedQty + totalFee)
            guard updated.cashUSDT >= cost else { return nil }
            updated.cashUSDT -= cost
            if let index = updated.positions.firstIndex(where: { $0.symbol == order.symbol }) {
                var pos = updated.positions[index]
                let totalQty = pos.quantity + executedQty
                let totalCost = pos.averagePrice * pos.quantity + avgPrice * executedQty
                pos.averagePrice = totalCost / totalQty
                pos.quantity = totalQty
                updated.positions[index] = pos
            } else {
                updated.positions.append(Position(symbol: order.symbol, quantity: executedQty, averagePrice: avgPrice))
            }
        case .sell:
            guard let index = updated.positions.firstIndex(where: { $0.symbol == order.symbol }) else { return nil }
            var pos = updated.positions[index]
            guard pos.quantity >= executedQty else { return nil }
            pos.quantity -= executedQty
            if pos.quantity < 1e-12 {
                updated.positions.remove(at: index)
            } else {
                updated.positions[index] = pos
            }
            updated.cashUSDT += Decimal(avgPrice * executedQty - totalFee)
        }

        let trade = Trade(
            symbol: order.symbol,
            side: order.side,
            quantity: executedQty,
            price: avgPrice,
            fee: totalFee,
            executedAt: executedAt
        )

        AppLogger.info("RealTradingEngine: Filled \(order.side.rawValue) \(String(format: "%.6f", executedQty)) \(order.symbol) @ \(String(format: "%.4f", avgPrice)) (fee: \(String(format: "%.6f", totalFee)))")
        AppLogger.audit(category: "live_trade", message: "Order filled on Binance", data: [
            "orderId": "\(binanceResponse.orderId)",
            "symbol": order.symbol,
            "side": order.side.rawValue,
            "executedQty": String(format: "%.6f", executedQty),
            "avgPrice": String(format: "%.6f", avgPrice),
            "fee": String(format: "%.6f", totalFee),
            "status": binanceResponse.status
        ])

        return (updated, trade)
    }
}
