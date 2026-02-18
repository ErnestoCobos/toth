import Foundation
import Testing
@testable import toth

// MARK: - Mock Store for OrderManager Tests

private actor MockOMStore: TradingStoreProtocol {
    var orders: [Order] = []
    var trades: [Trade] = []

    nonisolated func upsertCandles(_ candles: [Candle], timeframe: String) async throws {}
    nonisolated func loadCandles(symbol: String, timeframe: String, limit: Int) async throws -> [Candle] { [] }
    nonisolated func upsertSocialMetrics(_ snapshots: [SocialSignalSnapshot]) async throws {}
    nonisolated func loadLatestSocialMetric(symbol: String) async throws -> SocialSignalSnapshot? { nil }
    nonisolated func loadSocialMetrics(symbol: String, limit: Int) async throws -> [SocialSignalSnapshot] { [] }

    func upsertOrder(_ order: Order) async throws {
        orders.append(order)
    }

    func insertTrade(_ trade: Trade) async throws {
        trades.append(trade)
    }

    func getOrders() -> [Order] { orders }
    func getTrades() -> [Trade] { trades }
}

// MARK: - Mock Engine for OrderManager Tests

private struct MockOMEngine: TradingEngine {
    nonisolated(unsafe) var shouldReject: Bool = false

    nonisolated func executeTrade(
        order: Order,
        portfolio: Portfolio,
        lastPrice: Double,
        executedAt: Date
    ) async throws -> (Portfolio, Trade)? {
        if shouldReject { return nil }
        var updatedPortfolio = portfolio
        let trade = Trade(
            symbol: order.symbol,
            side: order.side,
            quantity: order.quantity,
            price: lastPrice,
            fee: 0.01,
            executedAt: executedAt
        )
        switch order.side {
        case .buy:
            let cost = Decimal(lastPrice * order.quantity + 0.01)
            updatedPortfolio.cashUSDT -= cost
            updatedPortfolio.positions.append(Position(symbol: order.symbol, quantity: order.quantity, averagePrice: lastPrice))
        case .sell:
            if let idx = updatedPortfolio.positions.firstIndex(where: { $0.symbol == order.symbol }) {
                updatedPortfolio.positions[idx].quantity -= order.quantity
                if updatedPortfolio.positions[idx].quantity < 1e-12 {
                    updatedPortfolio.positions.remove(at: idx)
                }
            }
            updatedPortfolio.cashUSDT += Decimal(lastPrice * order.quantity - 0.01)
        }
        return (updatedPortfolio, trade)
    }
}

// MARK: - Tests

@MainActor
struct OrderManagerTests {

    // MARK: - Paper Mode: Submit Fills Instantly

    @Test
    func paperSubmitFillsInstantly() async throws {
        let store = MockOMStore()
        let engine = MockOMEngine()
        let orderManager = OrderManager(restClient: nil, store: store)
        let portfolio = Portfolio(cashUSDT: 10_000, positions: [])
        let order = Order(
            symbol: "BTCUSDT", side: .buy, type: .market,
            quantity: 0.1, price: 100.0, status: .new
        )

        let result = try await orderManager.submit(
            order, portfolio: portfolio, lastPrice: 100.0,
            engine: engine
        )

        switch result {
        case .filled(let updatedPortfolio, let trade):
            #expect(trade.symbol == "BTCUSDT")
            #expect(trade.side == .buy)
            #expect(abs(trade.quantity - 0.1) < 0.001)
            #expect(updatedPortfolio.positions.count == 1)
            #expect(updatedPortfolio.positions[0].symbol == "BTCUSDT")
        case .pending, .rejected:
            Issue.record("Expected .filled, got \(result)")
        }

        // Verify store was updated
        let storedOrders = await store.getOrders()
        let storedTrades = await store.getTrades()
        #expect(storedOrders.count == 1)
        #expect(storedTrades.count == 1)
    }

    // MARK: - Paper Mode: Rejected Order

    @Test
    func paperSubmitRejectsWhenEngineDenies() async throws {
        let store = MockOMStore()
        var engine = MockOMEngine()
        engine.shouldReject = true
        let orderManager = OrderManager(restClient: nil, store: store)
        let portfolio = Portfolio(cashUSDT: 10_000, positions: [])
        let order = Order(
            symbol: "BTCUSDT", side: .buy, type: .market,
            quantity: 0.1, price: 100.0, status: .new
        )

        let result = try await orderManager.submit(
            order, portfolio: portfolio, lastPrice: 100.0,
            engine: engine
        )

        switch result {
        case .rejected(let reason):
            #expect(reason.contains("rejected"))
        case .filled, .pending:
            Issue.record("Expected .rejected, got \(result)")
        }
    }

    // MARK: - Pending Count Tracking

    @Test
    func pendingCountStartsAtZero() async {
        let store = MockOMStore()
        let orderManager = OrderManager(restClient: nil, store: store)

        let count = await orderManager.pendingCount()
        #expect(count == 0)
    }

    // MARK: - Has Pending Order

    @Test
    func hasPendingOrderReturnsFalseInPaperMode() async throws {
        let store = MockOMStore()
        let orderManager = OrderManager(restClient: nil, store: store)

        // Paper mode fills instantly, so no pending orders
        let hasPending = await orderManager.hasPendingOrder(for: "BTCUSDT")
        #expect(hasPending == false)
    }

    // MARK: - Multiple Paper Fills

    @Test
    func multiplePaperFillsUpdatePortfolioCorrectly() async throws {
        let store = MockOMStore()
        let engine = MockOMEngine()
        let orderManager = OrderManager(restClient: nil, store: store)
        var portfolio = Portfolio(cashUSDT: 10_000, positions: [])

        // Buy
        let buyOrder = Order(
            symbol: "ETHUSDT", side: .buy, type: .market,
            quantity: 1.0, price: 3000.0, status: .new
        )
        let buyResult = try await orderManager.submit(
            buyOrder, portfolio: portfolio, lastPrice: 3000.0,
            engine: engine
        )
        if case .filled(let p, _) = buyResult {
            portfolio = p
        }

        // Sell
        let sellOrder = Order(
            symbol: "ETHUSDT", side: .sell, type: .market,
            quantity: 1.0, price: 3100.0, status: .new
        )
        let sellResult = try await orderManager.submit(
            sellOrder, portfolio: portfolio, lastPrice: 3100.0,
            engine: engine
        )
        if case .filled(let p, _) = sellResult {
            portfolio = p
        }

        #expect(portfolio.positions.isEmpty)
        let storedTrades = await store.getTrades()
        #expect(storedTrades.count == 2)
    }

    // MARK: - Stale Cancel Returns Empty In Paper Mode

    @Test
    func staleCancelReturnsEmptyInPaperMode() async {
        let store = MockOMStore()
        let orderManager = OrderManager(restClient: nil, store: store)

        let updates = await orderManager.cancelStaleOrders()
        #expect(updates.isEmpty)
    }

    // MARK: - Poll Returns Empty In Paper Mode

    @Test
    func pollPendingReturnsEmptyInPaperMode() async {
        let store = MockOMStore()
        let orderManager = OrderManager(restClient: nil, store: store)
        let portfolio = Portfolio(cashUSDT: 10_000, positions: [])

        let result = await orderManager.pollPendingOrders(portfolio: portfolio)
        #expect(result.updates.isEmpty)
    }
}
