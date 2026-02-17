# PROMPT 08 — Order Management System · Portfolio Reconciliation · Trade Export · State Persistence

## Context
You are continuing work on **Toth Trading Terminal**, a macOS SwiftUI app for algorithmic Binance spot trading. The project has 58 Swift files, 11 test files, builds with 0 errors and 31/31 tests passing.

**CRITICAL:** Before writing ANY code, READ every file mentioned in the Current State section below. DO NOT rewrite existing working code. Only ADD new code or MODIFY specific sections as instructed.

## Current State (READ FIRST)

### Files you MUST read before starting:
```
toth/Trading/TradingEngine.swift            — Protocol + PaperTradingEngineAdapter + RealTradingEngine
toth/Trading/TradingCoordinator.swift       — Main trading loop, 3-phase cycle
toth/Trading/PaperTradingEngine.swift       — Paper trading execution
toth/Networking/BinanceRESTClient.swift     — REST client: placeOrder, fetchAccount, queryOrder, cancelOrder, fetchOpenOrders
toth/Storage/SQLiteStore.swift              — Actor, WAL mode, tables: candles, social_metrics_hourly, orders, trades
toth/App/AppState.swift                     — 35+ @Published, SSE server, coordinator binding
toth/App/DependencyContainer.swift          — Central wiring
toth/Config/AppConfig.swift                 — All config params with save()/load()
toth/Domain/Models/Order.swift              — Order model with binanceOrderId?, fills?
toth/Domain/Models/Trade.swift              — Trade model
toth/Domain/Models/Portfolio.swift          — Portfolio with cashUSDT, positions, equityUSDT, marketEquity(prices:)
toth/Domain/Models/Position.swift           — Position with HWM, entryATR
toth/Domain/Models/BinanceModels.swift      — BinanceAccountInfo, BinanceOrderResponse, BinanceFill
toth/Risk/RiskState.swift                   — Circuit breakers, sticky halt, UTC midnight reset
toth/UI/AnalyticsView.swift                 — Performance analytics tab
toth/Analysis/PerformanceAnalytics.swift    — PerformanceCalculator with FIFO round-trip matching
toth/Utilities/NotificationManager.swift    — Telegram + Discord + macOS notifications
toth/Utilities/AppLogger.swift              — AuditLogger actor, JSON-lines
```

### What already works:
- TradingEngine protocol with Paper and Real implementations
- RealTradingEngine places market orders via placeOrder(), parses fills
- BinanceRESTClient has queryOrder, cancelOrder, fetchOpenOrders, fetchAccount
- SQLiteStore persists orders (upsert) and trades (insert)
- AppState manages full lifecycle, SSE broadcasts, coordinator events
- AuditLogger logs all decisions and exits
- NotificationManager sends alerts to Telegram/Discord/macOS
- PerformanceCalculator computes round-trip P&L with FIFO matching

### What's missing (this prompt addresses):
1. **Order lifecycle management**: Orders are fire-and-forget — no tracking of pending orders, partial fills, or timeouts
2. **Portfolio reconciliation**: Live trading portfolio can drift from Binance actual balances
3. **Trade history export**: No way to export trade data from AnalyticsView
4. **State persistence**: Portfolio state lost on app restart (only in-memory)

---

## Task 1: Order Management System (OMS)

### Goal
Create a proper order lifecycle manager that tracks pending orders, handles partial fills, times out stale orders, and reconciles order state with Binance.

### 1A. OrderManager actor

**File: `toth/Trading/OrderManager.swift` (NEW)**

```swift
import Foundation

/// Manages order lifecycle: submission → tracking → fill/cancel/timeout.
/// For live trading, polls Binance for order status updates.
/// For paper trading, orders are instantly filled (pass-through).
actor OrderManager {
    private let restClient: BinanceRESTClient?
    private let store: TradingStoreProtocol
    private let notificationManager: NotificationManager?
    private var pendingOrders: [String: TrackedOrder] = [:]  // key: orderId or binanceOrderId
    private let orderTimeoutSeconds: TimeInterval
    private let pollIntervalSeconds: TimeInterval

    struct TrackedOrder {
        var order: Order
        let submittedAt: Date
        var lastCheckedAt: Date
        var binanceOrderId: Int64?
        var fillHistory: [OrderFill]
        var cumulativeFilledQty: Double
    }

    init(
        restClient: BinanceRESTClient? = nil,
        store: TradingStoreProtocol,
        notificationManager: NotificationManager? = nil,
        orderTimeoutSeconds: TimeInterval = 300,    // 5 min default
        pollIntervalSeconds: TimeInterval = 10
    ) { ... }

    // MARK: - Submit Order
    /// Submit an order and begin tracking it.
    /// For paper trading (restClient == nil), returns immediately as filled.
    /// For live trading, places the order on Binance and starts tracking.
    func submit(_ order: Order, portfolio: Portfolio, lastPrice: Double, engine: TradingEngine) async throws -> OrderResult { ... }

    // MARK: - Poll Pending Orders
    /// Check all pending orders against Binance. Called periodically by TradingCoordinator.
    /// Returns list of newly filled/cancelled orders.
    func pollPendingOrders() async -> [OrderUpdate] { ... }

    // MARK: - Cancel Stale Orders
    /// Cancel orders older than orderTimeoutSeconds.
    func cancelStaleOrders() async -> [OrderUpdate] { ... }

    // MARK: - Get Pending Count
    func pendingCount() -> Int { pendingOrders.count }

    // MARK: - Get All Pending
    func allPending() -> [TrackedOrder] { Array(pendingOrders.values) }
}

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
```

Implementation details:
- For `submit()` in paper mode (restClient == nil): delegate to engine.executeTrade() directly → return .filled
- For `submit()` in live mode: call restClient.placeOrder(), store binanceOrderId, add to pendingOrders → return .pending if status is NEW or PARTIALLY_FILLED, .filled if FILLED
- For `pollPendingOrders()`: iterate pendingOrders, call restClient.queryOrder() for each, update status. If FILLED → compute avg fill price from response, create Trade, remove from pending. If CANCELED/EXPIRED → remove from pending.
- For `cancelStaleOrders()`: iterate pendingOrders, if age > orderTimeoutSeconds → call restClient.cancelOrder(), log audit event
- Persist all state changes via store.upsertOrder()

### 1B. Integrate OrderManager into TradingCoordinator

**File: `toth/Trading/TradingCoordinator.swift` (MODIFY)**

Add OrderManager as a dependency. In the main trading loop:

1. **Before Phase 0**: Call `orderManager.pollPendingOrders()` to check for fills from previous cycle
2. **Before Phase 1**: Call `orderManager.cancelStaleOrders()` to clean up
3. **Phase 2 execution**: Replace direct engine.executeTrade() calls with `orderManager.submit()`. Handle .pending result by continuing to next symbol (don't wait for fill).
4. **Skip analysis** for symbols that have pending orders (avoid doubling up)

Add pending orders count to TradingCycleReport.

### 1C. Wire OrderManager in DependencyContainer

**File: `toth/App/DependencyContainer.swift` (MODIFY)**

Create OrderManager with restClient (for live) or nil (for paper), pass store and notificationManager.

---

## Task 2: Portfolio Reconciliation

### Goal
Periodically sync the in-memory portfolio with actual Binance balances to prevent drift during live trading.

### 2A. PortfolioReconciler

**File: `toth/Trading/PortfolioReconciler.swift` (NEW)**

```swift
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
    /// - Parameters:
    ///   - portfolio: Current in-memory portfolio
    ///   - restClient: Binance REST client to fetch account info
    ///   - tradingSymbols: List of symbols being traded (e.g., ["BTCUSDT", "ETHUSDT"])
    ///   - baseCurrency: Base currency (default "USDT")
    ///   - tolerancePct: Ignore discrepancies smaller than this % (default 0.5%)
    func reconcile(
        portfolio: Portfolio,
        restClient: BinanceRESTClient,
        tradingSymbols: [String],
        baseCurrency: String = "USDT",
        tolerancePct: Double = 0.5
    ) async throws -> ReconciliationResult { ... }
}
```

Implementation:
- Call restClient.fetchAccount() to get BinanceAccountInfo
- Extract USDT free balance → compare with portfolio.cashUSDT
- For each tradingSymbol, extract the asset (e.g., "BTC" from "BTCUSDT") → compare with position quantity
- If discrepancy > tolerancePct of position notional → flag it
- Return reconciled portfolio with actual Binance values + list of discrepancies
- Log all discrepancies via AuditLogger

### 2B. Integrate reconciliation into TradingCoordinator

**File: `toth/Trading/TradingCoordinator.swift` (MODIFY)**

Add a reconciliation step that runs:
- Every N cycles (configurable, default every 10 cycles = ~10 hours at 1h intervals)
- Only in live trading mode (skip for paper)
- After Phase 2 execution completes

If discrepancies found → log warning + send notification. If discrepancy > 5% → halt trading (circuit breaker).

### 2C. Add reconciliation config to AppConfig

**File: `toth/Config/AppConfig.swift` (MODIFY)**

Add:
```swift
var reconciliationIntervalCycles: Int = 10    // Reconcile every N cycles
var reconciliationTolerancePct: Double = 0.5  // Ignore <0.5% discrepancies
var reconciliationHaltThresholdPct: Double = 5.0  // Halt if >5% discrepancy
```

---

## Task 3: Trade Journal CSV Export

### Goal
Add export functionality to AnalyticsView — CSV and JSON export of trade history and performance summary.

### 3A. TradeExporter

**File: `toth/Utilities/TradeExporter.swift` (NEW)**

```swift
import Foundation

enum TradeExporter {

    /// Export trades as CSV string
    static func exportCSV(trades: [Trade]) -> String {
        // Header: Date,Symbol,Side,Quantity,Price,Fee,Total
        // One row per trade, ISO8601 date format
        // Total = quantity * price (for buys) or -(quantity * price) for sells
    }

    /// Export round-trip analysis as CSV
    static func exportRoundTripsCSV(trades: [Trade], startingCapital: Double) -> String {
        let roundTrips = PerformanceCalculator.buildRoundTrips(trades: trades)
        // Header: Symbol,EntryDate,ExitDate,EntryPrice,ExitPrice,Quantity,GrossPnL,Fees,NetPnL,HoldingPeriod,Win
        // One row per round-trip
    }

    /// Export performance summary as JSON
    static func exportSummaryJSON(analytics: PerformanceAnalytics) -> String {
        // Pretty-printed JSON with all KPIs
    }

    /// Save string to file and return URL
    static func saveToFile(content: String, filename: String) throws -> URL {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Toth", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
```

### 3B. Add export buttons to AnalyticsView

**File: `toth/UI/AnalyticsView.swift` (MODIFY)**

Add a toolbar or button row at the top of AnalyticsView:
- "Export Trades CSV" → calls TradeExporter.exportCSV, saves file, shows NSSavePanel or opens in Finder
- "Export Round Trips CSV" → calls TradeExporter.exportRoundTripsCSV
- "Export Summary JSON" → calls TradeExporter.exportSummaryJSON

Use `NSWorkspace.shared.open(url)` to reveal the exported file in Finder.

Show a small toast or status text confirming "Exported to ~/Downloads/Toth/trades_2026-02-16.csv".

---

## Task 4: State Persistence (Portfolio + Positions)

### Goal
Save portfolio state to SQLite on app quit and restore on launch, so live trading positions survive app restarts.

### 4A. Add portfolio_state table to SQLiteStore

**File: `toth/Storage/SQLiteStore.swift` (MODIFY)**

Add to performMigration():
```sql
CREATE TABLE IF NOT EXISTS portfolio_state (
    id TEXT PRIMARY KEY DEFAULT 'current',
    cash_usdt REAL NOT NULL,
    positions_json TEXT NOT NULL,
    saved_at REAL NOT NULL
);
```

Add methods:
```swift
func savePortfolioState(_ portfolio: Portfolio) throws {
    // Encode positions as JSON, upsert into portfolio_state
}

func loadPortfolioState() throws -> Portfolio? {
    // Read from portfolio_state, decode positions JSON, return Portfolio
    // Return nil if no saved state
}
```

### 4B. Save on app quit / coordinator stop

**File: `toth/App/AppState.swift` (MODIFY)**

Add a method `saveState()` that persists current portfolio to SQLite:
```swift
func saveState() {
    Task {
        try? await container.store.savePortfolioState(portfolio)
        AppLogger.info("Portfolio state saved")
    }
}
```

Call `saveState()` in:
- `stopPaperLoop()` — when user stops the engine
- Register for `NSApplication.willTerminateNotification` → call saveState() on app quit

### 4C. Restore on launch

**File: `toth/App/AppState.swift` (MODIFY)**

In init, after creating the portfolio from config, check for saved state:
```swift
// After: self.portfolio = Portfolio(cashUSDT: container.config.startingCapitalUSDT, positions: [])
if let savedPortfolio = try? await container.store.loadPortfolioState() {
    self.portfolio = savedPortfolio
    self.positions = savedPortfolio.positions
    AppLogger.info("Restored portfolio: \(savedPortfolio.positions.count) positions, cash: \(savedPortfolio.cashUSDT)")
}
```

Note: The init is not async, so you may need to use a synchronous load or a `Task` with a loading state flag.

### 4D. Wire portfolio restoration into TradingCoordinator

When TradingCoordinator is created in DependencyContainer, pass the restored portfolio so it uses the saved state instead of starting fresh.

### 4E. Add "Reset Portfolio" button to SettingsView

**File: `toth/UI/SettingsView.swift` (MODIFY)**

Add a button in the Trading Mode section:
```swift
Button("Reset Portfolio to Starting Capital") {
    // Confirm with user
    // Delete saved portfolio state
    // Reset in-memory portfolio to config.startingCapitalUSDT
}
```

With confirmation dialog to prevent accidental resets.

---

## Task 5: Tests & Verification

### 5A. OrderManagerTests

**File: `tothTests/OrderManagerTests.swift` (NEW)**

Test cases:
- Paper mode submit → instant fill, returns .filled
- Pending order tracking → pollPendingOrders returns empty initially
- Stale order cancellation → orders older than timeout are cancelled
- Pending count tracking → increments on submit, decrements on fill/cancel

### 5B. PortfolioReconcilerTests

**File: `tothTests/PortfolioReconcilerTests.swift` (NEW)**

Test cases:
- No discrepancies → empty discrepancies list
- Cash discrepancy above tolerance → flagged
- Position quantity discrepancy → flagged
- Small discrepancy below tolerance → ignored

Note: For these tests, you'll need to mock BinanceRESTClient's fetchAccount(). Create a simple MockRESTClient that conforms to a protocol or use the existing MarketDataClientProtocol pattern.

### 5C. TradeExporterTests

**File: `tothTests/TradeExporterTests.swift` (NEW)**

Test cases:
- Empty trades → valid CSV with header only
- 3 trades → correct CSV format with header + 3 rows
- Round-trip export → correct matching and P&L computation
- Summary JSON → valid JSON with all expected keys

### 5D. Build + run ALL tests

```bash
xcodebuild -scheme toth -destination 'platform=macOS' build 2>&1 | tail -20
xcodebuild -scheme toth -destination 'platform=macOS' test 2>&1 | tail -40
```

**Required outcome: BUILD SUCCEEDED, ALL tests pass (should be 34+ tests now), 0 stubs.**

---

## Constraints
- macOS 14+, Swift 5.9+
- Use only frameworks already in the project: Foundation, SQLite3, Network, Accelerate, SwiftUI, Charts
- Do NOT add any SPM / CocoaPods dependencies
- Do NOT rewrite files that already work — only add or modify specific sections
- All strings in English
- Maintain `Sendable` conformance on all models
- All new files must compile without warnings
- OrderManager must be an actor (thread-safe pending order state)

## Completion Checklist
```
[ ] Task 1: OrderManager actor with submit/poll/cancel lifecycle
[ ] Task 1: TradingCoordinator integrated with OrderManager (poll before cycle, submit instead of direct execute)
[ ] Task 1: DependencyContainer wires OrderManager
[ ] Task 2: PortfolioReconciler with discrepancy detection
[ ] Task 2: TradingCoordinator calls reconciliation every N cycles (live mode only)
[ ] Task 2: AppConfig has reconciliation params
[ ] Task 3: TradeExporter with CSV + JSON export
[ ] Task 3: AnalyticsView has export buttons
[ ] Task 4: SQLiteStore portfolio_state table + save/load methods
[ ] Task 4: AppState saves on stop/quit, restores on launch
[ ] Task 4: SettingsView has "Reset Portfolio" button
[ ] Task 5: OrderManagerTests pass
[ ] Task 5: PortfolioReconcilerTests pass
[ ] Task 5: TradeExporterTests pass
[ ] Task 5: BUILD SUCCEEDED, ALL tests pass, 0 stubs
```
