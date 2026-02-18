import Foundation

/// Reconciles in-memory portfolio with actual Binance account balances.
/// Only active during live trading mode.
struct PortfolioReconciler {
    struct ReconciliationResult: Sendable {
        let reconciledPortfolio: Portfolio
        let discrepancies: [Discrepancy]
        let timestamp: Date
    }

    struct Discrepancy: Sendable {
        let symbol: String        // e.g., "BTC" or "USDT"
        let field: String         // "quantity" or "cash"
        let expected: Double      // in-memory value
        let actual: Double        // Binance value
        let delta: Double         // actual - expected
    }

    /// Fetch actual Binance balances and reconcile with in-memory portfolio.
    func reconcile(
        portfolio: Portfolio,
        restClient: BinanceRESTClient,
        tradingSymbols: [String],
        baseCurrency: String = "USDT",
        tolerancePct: Double = 0.5
    ) async throws -> ReconciliationResult {
        let account = try await restClient.fetchAccount()
        var discrepancies: [Discrepancy] = []
        var reconciled = portfolio

        // 1. Reconcile cash (USDT balance)
        let expectedCash = NSDecimalNumber(decimal: portfolio.cashUSDT).doubleValue
        let actualCashBalance = account.balances.first(where: { $0.asset == baseCurrency })
        let actualCash = actualCashBalance?.free ?? 0

        if expectedCash > 0 {
            let cashDeltaPct = abs(actualCash - expectedCash) / expectedCash * 100
            if cashDeltaPct > tolerancePct {
                discrepancies.append(Discrepancy(
                    symbol: baseCurrency,
                    field: "cash",
                    expected: expectedCash,
                    actual: actualCash,
                    delta: actualCash - expectedCash
                ))
                reconciled.cashUSDT = Decimal(actualCash)
            }
        } else if actualCash > 1.0 {
            // We have 0 expected but actual cash exists
            discrepancies.append(Discrepancy(
                symbol: baseCurrency,
                field: "cash",
                expected: 0,
                actual: actualCash,
                delta: actualCash
            ))
            reconciled.cashUSDT = Decimal(actualCash)
        }

        // 2. Reconcile positions
        for posIdx in reconciled.positions.indices.reversed() {
            let position = reconciled.positions[posIdx]
            let baseAsset = extractBaseAsset(symbol: position.symbol, baseCurrency: baseCurrency)
            let actualBalance = account.balances.first(where: { $0.asset == baseAsset })
            let actualQty = actualBalance?.total ?? 0

            if position.quantity > 0 {
                let deltaQty = actualQty - position.quantity
                let deltaPct = abs(deltaQty) / position.quantity * 100
                if deltaPct > tolerancePct {
                    discrepancies.append(Discrepancy(
                        symbol: baseAsset,
                        field: "quantity",
                        expected: position.quantity,
                        actual: actualQty,
                        delta: deltaQty
                    ))
                    if actualQty < 1e-12 {
                        // Position disappeared from Binance
                        reconciled.positions.remove(at: posIdx)
                    } else {
                        reconciled.positions[posIdx].quantity = actualQty
                    }
                }
            }
        }

        // 3. Check for positions on Binance not tracked locally
        for symbol in tradingSymbols {
            let baseAsset = extractBaseAsset(symbol: symbol, baseCurrency: baseCurrency)
            let binanceBalance = account.balances.first(where: { $0.asset == baseAsset })
            let actualQty = binanceBalance?.total ?? 0

            let hasLocal = reconciled.positions.contains(where: { $0.symbol == symbol && $0.quantity > 1e-12 })
            if actualQty > 1e-8 && !hasLocal {
                discrepancies.append(Discrepancy(
                    symbol: baseAsset,
                    field: "quantity",
                    expected: 0,
                    actual: actualQty,
                    delta: actualQty
                ))
                // Don't auto-add untracked positions — just flag the discrepancy
            }
        }

        AppLogger.audit(category: "reconciliation", message: "Reconciliation completed", data: [
            "discrepancies": "\(discrepancies.count)",
            "tradingSymbols": "\(tradingSymbols.count)"
        ])

        return ReconciliationResult(
            reconciledPortfolio: reconciled,
            discrepancies: discrepancies,
            timestamp: Date()
        )
    }

    /// Extract base asset from a trading symbol (e.g., "BTCUSDT" → "BTC")
    private func extractBaseAsset(symbol: String, baseCurrency: String) -> String {
        let upper = symbol.uppercased()
        if upper.hasSuffix(baseCurrency) {
            return String(upper.dropLast(baseCurrency.count))
        }
        return upper
    }
}
