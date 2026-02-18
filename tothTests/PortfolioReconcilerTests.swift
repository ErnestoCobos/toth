import Foundation
import Testing
@testable import toth

/// Tests for portfolio state persistence (save/load/delete) which underpins the reconciliation flow.
/// The PortfolioReconciler.reconcile() itself requires a live BinanceRESTClient,
/// so we test the SQLiteStore portfolio_state methods that reconciliation depends on.

@MainActor
struct PortfolioReconcilerTests {

    private func uniqueTempDBURL() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("toth-reconciler-\(UUID().uuidString).sqlite")
    }

    // MARK: - Save and Load Portfolio State

    @Test
    func saveAndLoadPortfolioState() async throws {
        let store = SQLiteStore(databaseURL: uniqueTempDBURL())

        let portfolio = Portfolio(
            cashUSDT: 5_000,
            positions: [
                Position(symbol: "BTCUSDT", quantity: 0.05, averagePrice: 98_000),
                Position(symbol: "ETHUSDT", quantity: 1.5, averagePrice: 3_200)
            ]
        )

        try await store.savePortfolioState(portfolio)
        let loaded = try await store.loadPortfolioState()

        #expect(loaded != nil)
        guard let loaded else { return }
        #expect(loaded.cashUSDT == 5_000)
        #expect(loaded.positions.count == 2)
        #expect(loaded.positions[0].symbol == "BTCUSDT")
        #expect(abs(loaded.positions[0].quantity - 0.05) < 0.0001)
        #expect(abs(loaded.positions[0].averagePrice - 98_000) < 0.01)
        #expect(loaded.positions[1].symbol == "ETHUSDT")
        #expect(abs(loaded.positions[1].quantity - 1.5) < 0.0001)
    }

    // MARK: - Load Returns Nil When No Saved State

    @Test
    func loadReturnsNilWhenEmpty() async throws {
        let store = SQLiteStore(databaseURL: uniqueTempDBURL())

        let loaded = try await store.loadPortfolioState()
        #expect(loaded == nil)
    }

    // MARK: - Save Overwrites Previous State

    @Test
    func saveOverwritesPreviousState() async throws {
        let store = SQLiteStore(databaseURL: uniqueTempDBURL())

        let p1 = Portfolio(
            cashUSDT: 10_000,
            positions: [Position(symbol: "BTCUSDT", quantity: 1.0, averagePrice: 50_000)]
        )
        try await store.savePortfolioState(p1)

        let p2 = Portfolio(
            cashUSDT: 8_000,
            positions: [
                Position(symbol: "ETHUSDT", quantity: 2.0, averagePrice: 3_000),
                Position(symbol: "SOLUSDT", quantity: 10.0, averagePrice: 150)
            ]
        )
        try await store.savePortfolioState(p2)

        let loaded = try await store.loadPortfolioState()
        #expect(loaded != nil)
        guard let loaded else { return }
        #expect(loaded.cashUSDT == 8_000)
        #expect(loaded.positions.count == 2)
        #expect(loaded.positions[0].symbol == "ETHUSDT")
        #expect(loaded.positions[1].symbol == "SOLUSDT")
    }

    // MARK: - Delete Portfolio State

    @Test
    func deletePortfolioStateClearsStorage() async throws {
        let store = SQLiteStore(databaseURL: uniqueTempDBURL())

        let portfolio = Portfolio(cashUSDT: 5_000, positions: [])
        try await store.savePortfolioState(portfolio)

        // Verify saved
        let beforeDelete = try await store.loadPortfolioState()
        #expect(beforeDelete != nil)

        // Delete
        try await store.deletePortfolioState()

        // Verify deleted
        let afterDelete = try await store.loadPortfolioState()
        #expect(afterDelete == nil)
    }

    // MARK: - Empty Positions Saves Correctly

    @Test
    func emptyPositionsSaveAndLoad() async throws {
        let store = SQLiteStore(databaseURL: uniqueTempDBURL())

        let portfolio = Portfolio(cashUSDT: 12_345.67, positions: [])
        try await store.savePortfolioState(portfolio)

        let loaded = try await store.loadPortfolioState()
        #expect(loaded != nil)
        guard let loaded else { return }
        #expect(abs(NSDecimalNumber(decimal: loaded.cashUSDT).doubleValue - 12_345.67) < 0.01)
        #expect(loaded.positions.isEmpty)
    }

    // MARK: - Position Fields Preserved

    @Test
    func positionFieldsPreserved() async throws {
        let store = SQLiteStore(databaseURL: uniqueTempDBURL())

        let portfolio = Portfolio(
            cashUSDT: 1_000,
            positions: [
                Position(
                    symbol: "BTCUSDT",
                    quantity: 0.123456,
                    averagePrice: 97_654.32,
                    highWaterMark: 99_000.0,
                    entryATR: 1_500.0
                )
            ]
        )
        try await store.savePortfolioState(portfolio)

        let loaded = try await store.loadPortfolioState()
        #expect(loaded != nil)
        guard let loaded else { return }
        let pos = loaded.positions[0]
        #expect(pos.symbol == "BTCUSDT")
        #expect(abs(pos.quantity - 0.123456) < 0.000001)
        #expect(abs(pos.averagePrice - 97_654.32) < 0.01)
        #expect(abs(pos.highWaterMark - 99_000.0) < 0.01)
        #expect(abs(pos.entryATR - 1_500.0) < 0.01)
    }

    // MARK: - Reconciler Struct Instantiates

    @Test
    func reconcilerInstantiates() {
        let reconciler = PortfolioReconciler()
        // Just verify it can be created — actual reconciliation requires BinanceRESTClient
        _ = reconciler
    }
}
