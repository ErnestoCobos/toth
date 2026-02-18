import Foundation

/// Manages order lifecycle: submission → tracking → fill/cancel/timeout.
/// For live trading, polls Binance for order status updates.
/// For paper trading, orders are instantly filled (pass-through).
actor OrderManager {
    private static let defaultOrderTimeoutSeconds: TimeInterval = 300
    private static let defaultPollIntervalSeconds: TimeInterval = 10
    private let restClient: BinanceRESTClient?
    private let store: TradingStoreProtocol
    private let notificationManager: NotificationManager?
    private var pendingOrders: [String: TrackedOrder] = [:]  // key: orderId (UUID string) or binanceOrderId
    private let orderTimeoutSeconds: TimeInterval
    private let pollIntervalSeconds: TimeInterval

    struct TrackedOrder: Sendable {
        var order: Order
        let submittedAt: Date
        var lastCheckedAt: Date
        var binanceOrderId: Int64?
        var cumulativeFilledQty: Double
    }

    init(
        restClient: BinanceRESTClient? = nil,
        store: TradingStoreProtocol,
        notificationManager: NotificationManager? = nil,
        orderTimeoutSeconds: TimeInterval = OrderManager.defaultOrderTimeoutSeconds,
        pollIntervalSeconds: TimeInterval = OrderManager.defaultPollIntervalSeconds
    ) {
        self.restClient = restClient
        self.store = store
        self.notificationManager = notificationManager
        self.orderTimeoutSeconds = orderTimeoutSeconds
        self.pollIntervalSeconds = pollIntervalSeconds
    }

    // MARK: - Submit Order

    /// Submit an order and begin tracking it.
    /// For paper trading (restClient == nil), delegates to engine directly → returns .filled.
    /// For live trading, places the order on Binance and starts tracking.
    func submit(
        _ order: Order,
        portfolio: Portfolio,
        lastPrice: Double,
        engine: TradingEngine,
        referenceTime: Date = Date()
    ) async throws -> OrderResult {
        // Paper mode: delegate directly to engine for instant fill
        guard let restClient else {
            if let execution = try await engine.executeTrade(
                order: order,
                portfolio: portfolio,
                lastPrice: lastPrice,
                executedAt: referenceTime
            ) {
                var filledOrder = order
                filledOrder.status = .filled
                try? await store.upsertOrder(filledOrder)
                try? await store.insertTrade(execution.1)
                return .filled(portfolio: execution.0, trade: execution.1)
            }
            return .rejected(reason: "Paper engine rejected order")
        }

        // Live mode: place order on Binance
        let responseData = try await restClient.placeOrder(
            symbol: order.symbol,
            side: order.side,
            type: order.type,
            quantity: order.quantity,
            price: order.type == .limit ? order.price : nil
        )

        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let binanceResponse = BinanceOrderResponse.from(json: json) else {
            AppLogger.error("OrderManager: Failed to parse Binance response for \(order.symbol)")
            return .rejected(reason: "Invalid Binance response")
        }

        var submittedOrder = order
        submittedOrder.applyBinanceResponse(binanceResponse)

        // Check if immediately filled
        if binanceResponse.status == "FILLED" {
            let avgPrice: Double
            let totalFee: Double
            if !binanceResponse.fills.isEmpty {
                let totalQty = binanceResponse.fills.reduce(0.0) { $0 + $1.qty }
                let weighted = binanceResponse.fills.reduce(0.0) { $0 + ($1.price * $1.qty) }
                avgPrice = totalQty > 0 ? weighted / totalQty : lastPrice
                totalFee = binanceResponse.fills.reduce(0.0) { $0 + $1.commission }
            } else {
                avgPrice = binanceResponse.executedQty > 0 ? binanceResponse.cummulativeQuoteQty / binanceResponse.executedQty : lastPrice
                totalFee = 0
            }

            let trade = Trade(
                symbol: order.symbol,
                side: order.side,
                quantity: binanceResponse.executedQty,
                price: avgPrice,
                fee: totalFee,
                executedAt: referenceTime
            )

            submittedOrder.status = .filled
            try? await store.upsertOrder(submittedOrder)
            try? await store.insertTrade(trade)

            // Update portfolio from fills
            let updatedPortfolio = applyFillToPortfolio(
                portfolio: portfolio,
                order: order,
                executedQty: binanceResponse.executedQty,
                avgPrice: avgPrice,
                totalFee: totalFee
            )

            AppLogger.audit(category: "oms", message: "Order immediately filled", data: [
                "symbol": order.symbol,
                "orderId": "\(binanceResponse.orderId)",
                "executedQty": String(format: "%.6f", binanceResponse.executedQty),
                "avgPrice": String(format: "%.4f", avgPrice)
            ])

            return .filled(portfolio: updatedPortfolio, trade: trade)
        }

        // Order is NEW or PARTIALLY_FILLED → track it
        let tracked = TrackedOrder(
            order: submittedOrder,
            submittedAt: referenceTime,
            lastCheckedAt: referenceTime,
            binanceOrderId: binanceResponse.orderId,
            cumulativeFilledQty: binanceResponse.executedQty
        )
        let key = "\(binanceResponse.orderId)"
        pendingOrders[key] = tracked
        try? await store.upsertOrder(submittedOrder)

        AppLogger.audit(category: "oms", message: "Order pending", data: [
            "symbol": order.symbol,
            "binanceOrderId": key,
            "status": binanceResponse.status
        ])

        return .pending(order: submittedOrder, binanceOrderId: binanceResponse.orderId)
    }

    // MARK: - Poll Pending Orders

    /// Check all pending orders against Binance. Called periodically by TradingCoordinator.
    /// Returns list of newly filled/cancelled orders.
    func pollPendingOrders(portfolio: Portfolio, referenceTime: Date = Date()) async -> (updates: [OrderUpdate], portfolio: Portfolio) {
        guard let restClient, !pendingOrders.isEmpty else {
            return (updates: [], portfolio: portfolio)
        }

        var updates: [OrderUpdate] = []
        var currentPortfolio = portfolio
        let snapshot = Array(pendingOrders)

        for (key, tracked) in snapshot {
            guard let binanceOrderId = tracked.binanceOrderId else { continue }

            do {
                let response = try await restClient.queryOrder(
                    symbol: tracked.order.symbol,
                    orderId: binanceOrderId
                )

                switch response.status {
                case "FILLED":
                    let avgPrice: Double
                    let totalFee: Double
                    if response.cummulativeQuoteQty > 0, response.executedQty > 0 {
                        avgPrice = response.cummulativeQuoteQty / response.executedQty
                    } else {
                        avgPrice = tracked.order.price
                    }
                    totalFee = 0 // Fills not available in queryOrder; fee calculated separately

                    let trade = Trade(
                        symbol: tracked.order.symbol,
                        side: tracked.order.side,
                        quantity: response.executedQty,
                        price: avgPrice,
                        fee: totalFee,
                        executedAt: referenceTime
                    )

                    currentPortfolio = applyFillToPortfolio(
                        portfolio: currentPortfolio,
                        order: tracked.order,
                        executedQty: response.executedQty,
                        avgPrice: avgPrice,
                        totalFee: totalFee
                    )

                    var filledOrder = tracked.order
                    filledOrder.status = .filled
                    try? await store.upsertOrder(filledOrder)
                    try? await store.insertTrade(trade)
                    pendingOrders.removeValue(forKey: key)

                    updates.append(OrderUpdate(
                        order: filledOrder,
                        status: .filled,
                        filledQuantity: response.executedQty,
                        filledPrice: avgPrice,
                        reason: "Order filled on Binance"
                    ))

                    AppLogger.audit(category: "oms", message: "Pending order filled", data: [
                        "symbol": tracked.order.symbol,
                        "binanceOrderId": key,
                        "executedQty": String(format: "%.6f", response.executedQty)
                    ])

                case "CANCELED", "EXPIRED", "REJECTED":
                    var cancelledOrder = tracked.order
                    cancelledOrder.status = OrderStatus(rawValue: response.status) ?? .canceled
                    try? await store.upsertOrder(cancelledOrder)
                    pendingOrders.removeValue(forKey: key)

                    let updateStatus: OrderUpdateStatus
                    switch response.status {
                    case "CANCELED": updateStatus = .cancelled
                    case "EXPIRED": updateStatus = .expired
                    default: updateStatus = .cancelled
                    }

                    updates.append(OrderUpdate(
                        order: cancelledOrder,
                        status: updateStatus,
                        filledQuantity: response.executedQty,
                        filledPrice: 0,
                        reason: "Order \(response.status.lowercased()) on Binance"
                    ))

                    AppLogger.audit(category: "oms", message: "Pending order \(response.status.lowercased())", data: [
                        "symbol": tracked.order.symbol,
                        "binanceOrderId": key
                    ])

                case "PARTIALLY_FILLED":
                    // Update tracking but don't remove from pending
                    var updated = tracked
                    updated.lastCheckedAt = referenceTime
                    updated.cumulativeFilledQty = response.executedQty
                    pendingOrders[key] = updated

                    if response.executedQty > tracked.cumulativeFilledQty {
                        updates.append(OrderUpdate(
                            order: tracked.order,
                            status: .partiallyFilled,
                            filledQuantity: response.executedQty,
                            filledPrice: (response.executedQty > 0 && response.cummulativeQuoteQty > 0) ? response.cummulativeQuoteQty / response.executedQty : tracked.order.price,
                            reason: "Partial fill: \(String(format: "%.6f", response.executedQty)) / \(String(format: "%.6f", tracked.order.quantity))"
                        ))
                    }

                default:
                    // NEW or unknown — just update lastCheckedAt
                    var updated = tracked
                    updated.lastCheckedAt = referenceTime
                    pendingOrders[key] = updated
                }
            } catch {
                AppLogger.warn("OrderManager: Failed to query order \(key): \(error.localizedDescription)")
            }
        }

        return (updates: updates, portfolio: currentPortfolio)
    }

    // MARK: - Cancel Stale Orders

    /// Cancel orders older than orderTimeoutSeconds.
    func cancelStaleOrders(referenceTime: Date = Date()) async -> [OrderUpdate] {
        guard let restClient else { return [] }

        var updates: [OrderUpdate] = []
        let snapshot = Array(pendingOrders)

        for (key, tracked) in snapshot {
            let age = referenceTime.timeIntervalSince(tracked.submittedAt)
            guard age > orderTimeoutSeconds else { continue }
            guard let binanceOrderId = tracked.binanceOrderId else { continue }

            do {
                _ = try await restClient.cancelOrder(
                    symbol: tracked.order.symbol,
                    orderId: binanceOrderId
                )

                var cancelledOrder = tracked.order
                cancelledOrder.status = .canceled
                try? await store.upsertOrder(cancelledOrder)
                pendingOrders.removeValue(forKey: key)

                updates.append(OrderUpdate(
                    order: cancelledOrder,
                    status: .timedOut,
                    filledQuantity: tracked.cumulativeFilledQty,
                    filledPrice: 0,
                    reason: "Order timed out after \(Int(age))s (limit: \(Int(orderTimeoutSeconds))s)"
                ))

                AppLogger.audit(category: "oms", message: "Stale order cancelled", data: [
                    "symbol": tracked.order.symbol,
                    "binanceOrderId": key,
                    "age": "\(Int(age))s"
                ])

                if let nm = notificationManager {
                    let sym = tracked.order.symbol
                    Task {
                        await nm.send(NotificationManager.NotificationEvent(
                            type: .error,
                            title: "Order Timed Out",
                            message: "\(sym) order cancelled after \(Int(age))s",
                            severity: .warning
                        ))
                    }
                }
            } catch {
                AppLogger.warn("OrderManager: Failed to cancel stale order \(key): \(error.localizedDescription)")
            }
        }

        return updates
    }

    // MARK: - State Queries

    func pendingCount() -> Int { pendingOrders.count }
    func allPending() -> [TrackedOrder] { Array(pendingOrders.values) }

    func hasPendingOrder(for symbol: String) -> Bool {
        pendingOrders.values.contains { $0.order.symbol == symbol }
    }

    // MARK: - Portfolio Update Helper

    private func applyFillToPortfolio(
        portfolio: Portfolio,
        order: Order,
        executedQty: Double,
        avgPrice: Double,
        totalFee: Double
    ) -> Portfolio {
        var updated = portfolio
        switch order.side {
        case .buy:
            let cost = Decimal(avgPrice * executedQty + totalFee)
            guard updated.cashUSDT >= cost else { return portfolio }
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
            guard let index = updated.positions.firstIndex(where: { $0.symbol == order.symbol }) else {
                return portfolio
            }
            var pos = updated.positions[index]
            guard pos.quantity >= executedQty else { return portfolio }
            pos.quantity -= executedQty
            if pos.quantity < 1e-12 {
                updated.positions.remove(at: index)
            } else {
                updated.positions[index] = pos
            }
            updated.cashUSDT += Decimal(avgPrice * executedQty - totalFee)
        }
        return updated
    }
}

// MARK: - Result Types

enum OrderResult: Sendable {
    case filled(portfolio: Portfolio, trade: Trade)
    case pending(order: Order, binanceOrderId: Int64)
    case rejected(reason: String)
}

struct OrderUpdate: Sendable {
    let order: Order
    let status: OrderUpdateStatus
    let filledQuantity: Double
    let filledPrice: Double
    let reason: String
}

enum OrderUpdateStatus: String, Sendable {
    case filled
    case partiallyFilled
    case cancelled
    case timedOut
    case expired
}
