# PROMPT 02 — Bug Fixes + Stop-Loss/Take-Profit + Dashboard Polish

> Ejecutar con: `claude --dangerously-skip-permissions`

---

```
# TOTH — EXECUTE PROMPT 02: Bug Fixes, SL/TP Exits, Dashboard Polish

This is a continuation of the Toth Trading Terminal implementation. Prompt 01 is complete: WebSocket streaming, REST retry/backoff, circuit breakers, historical download, and all sidebar views (Positions, Orders, Risk, Model) are implemented.

## STEP 0: READ CURRENT STATE (mandatory)

Before making ANY changes, read these files to understand the current state:

- toth/Trading/TradingCoordinator.swift (the main trading loop)
- toth/Risk/RiskState.swift (circuit breaker actor)
- toth/Risk/RiskManager.swift (order validation + SL/TP methods)
- toth/Trading/PaperTradingEngine.swift (execution simulation)
- toth/Config/AppConfig.swift (stopLossPct=0.02, takeProfitPct=0.04)
- toth/Models/Portfolio.swift (Position struct, equityUSDT calculation)
- toth/Models/Candle.swift
- toth/App/AppState.swift (published properties, bindCoordinatorEvents)
- toth/App/DependencyContainer.swift (wiring)
- toth/App/StateExporter.swift (JSON export)
- toth/UI/DashboardView.swift (KPI tiles, engine card)
- toth/UI/PositionsView.swift
- toth/UI/BacktestView.swift
- toth/Trading/BacktestEngine.swift

## TASK 1: FIX BUGS (6 fixes)

### Bug 1.1: Portfolio equity uses averagePrice, not market price

Portfolio.equityUSDT likely sums cash + position values at averagePrice. This means equity is STALE — it doesn't reflect current market conditions. Fix:

- Add a method to Portfolio or AppState that computes market-value equity:
  ```swift
  func marketEquity(prices: [String: Double]) -> Decimal {
      var total = cashUSDT
      for pos in positions {
          let price = Decimal(prices[pos.symbol] ?? pos.averagePrice)
          total += Decimal(pos.quantity) * price
      }
      return total
  }
  ```
- In AppState, add `@Published var latestPrices: [String: Double] = [:]`
- Update latestPrices from:
  a) WebSocket candle closes (already have lastWebSocketCandle)
  b) Each trading cycle report (report contains spotPrice per decision)
- Use marketEquity for circuit breaker checks and KPI display

### Bug 1.2: Position unrealizedPnl is static, never updates

Position stores `unrealizedPnl` as a fixed value set at creation. PositionsView shows this stale value. Fix:

- In PositionsView, compute P&L dynamically:
  ```swift
  let currentPrice = appState.latestPrices[position.symbol] ?? position.averagePrice
  let pnl = (currentPrice - position.averagePrice) * position.quantity
  let pnlPct = position.averagePrice > 0 ? ((currentPrice - position.averagePrice) / position.averagePrice) * 100 : 0
  ```
- Display computed P&L instead of position.unrealizedPnl
- Add "Current Price" column to PositionsView table

### Bug 1.3: Circuit breaker flags clear too aggressively

In RiskState, if equity recovers above thresholds during the same session, both `dailyLossTripped` and `drawdownTripped` clear. Circuit breakers should be STICKY — once tripped, they require MANUAL reset. Check:

- The preflight() method should NOT clear isHalted automatically when equity recovers
- isHalted should only be cleared by explicit call to resetHalt()
- Verify this is the current behavior. If preflight() auto-clears, fix it.
- Daily loss flag should only reset on UTC midnight (via resetDailyIfNeeded), not on equity recovery

### Bug 1.4: BacktestEngine adds unexplained noise to equity curve

Check BacktestEngine.swift for any line that adds random noise to equity (e.g., multiplying by random(0.999, 1.001) or similar). If found:
- Remove the noise — backtests should be fully deterministic when using seeded RNG
- The seed exists for reproducibility; random noise defeats that purpose

### Bug 1.5: BacktestView should have symbol picker

BacktestView should let the user pick which symbol to backtest. Check current state:
- If it only downloads/backtests the first symbol (BTCUSDT), add a Picker:
  ```swift
  @State private var selectedSymbol: String
  // Initialize from config.tradingSymbols.first ?? "BTCUSDT"

  Picker("Symbol", selection: $selectedSymbol) {
      ForEach(config.tradingSymbols, id: \.self) { symbol in
          Text(symbol).tag(symbol)
      }
  }
  ```
- Wire the selected symbol into the data download and backtest execution

### Bug 1.6: HALTED banner not prominent in Dashboard

DashboardView should show a PROMINENT red banner when circuit breakers trip. Check current state. If it's subtle, add:
```swift
// At the very TOP of the main VStack, before KPI tiles:
if appState.dailyLossTripped || appState.drawdownTripped {
    HStack(spacing: 12) {
        Image(systemName: "exclamationmark.octagon.fill")
            .foregroundStyle(.white)
            .font(.title2)
        VStack(alignment: .leading, spacing: 2) {
            Text("TRADING HALTED")
                .font(.headline).bold().foregroundStyle(.white)
            if appState.dailyLossTripped {
                Text("Daily loss limit exceeded (\(Int(appState.container.config.maxDailyLossPct * 100))%)")
                    .font(.caption).foregroundStyle(.white.opacity(0.8))
            }
            if appState.drawdownTripped {
                Text("Max drawdown exceeded (\(Int(appState.container.config.maxDrawdownPct * 100))%)")
                    .font(.caption).foregroundStyle(.white.opacity(0.8))
            }
        }
        Spacer()
        Button("Reset") {
            appState.resetCircuitBreaker()
        }
        .buttonStyle(.bordered)
        .tint(.white)
    }
    .padding()
    .background(Color.red.gradient)
    .clipShape(RoundedRectangle(cornerRadius: 12))
}
```

Also add `resetCircuitBreaker()` to AppState if it doesn't exist:
```swift
func resetCircuitBreaker() {
    Task {
        await container.riskState.resetHalt()
        dailyLossTripped = false
        drawdownTripped = false
    }
}
```

After all bug fixes: run `swift build` and verify zero errors.

---

## TASK 2: STOP-LOSS / TAKE-PROFIT EXIT LOGIC (~100 lines)

This is the biggest missing piece in the trading loop. AppConfig defines stopLossPct=0.02 and takeProfitPct=0.04. RiskManager has stopLossPrice() and takeProfitPrice() methods. But the trading loop NEVER monitors open positions for exits.

### 2.1: Add position monitoring to TradingCoordinator.runOnce()

In runOnce(), AFTER the circuit breaker pre-flight check but BEFORE Phase 1 parallel analysis, add a new "Phase 0: Position Exit Monitoring" step:

```swift
// Phase 0: Check open positions for SL/TP exits
var exitOrders: [Order] = []
var exitTrades: [Trade] = []

for position in inMemoryPortfolio.positions where position.quantity > 0 {
    do {
        let ticker = try await marketClient.fetchPriceTicker(symbol: position.symbol)
        guard let currentPrice = Double(ticker.price), currentPrice > 0 else { continue }

        let slPrice = position.averagePrice * (1.0 - NSDecimalNumber(decimal: config.stopLossPct).doubleValue)
        let tpPrice = position.averagePrice * (1.0 + NSDecimalNumber(decimal: config.takeProfitPct).doubleValue)

        var exitReason: String?
        if currentPrice <= slPrice {
            exitReason = "Stop-loss triggered at \(String(format: "%.2f", currentPrice)) (SL: \(String(format: "%.2f", slPrice)))"
        } else if currentPrice >= tpPrice {
            exitReason = "Take-profit triggered at \(String(format: "%.2f", currentPrice)) (TP: \(String(format: "%.2f", tpPrice)))"
        }

        if let reason = exitReason {
            // Create exit order
            let filters = try await marketClient.fetchExchangeFilters(symbol: position.symbol)
            let exitQty = filters.normalizeQuantity(position.quantity)
            guard exitQty > 0 else { continue }

            var exitOrder = Order(
                symbol: position.symbol,
                side: .sell,
                type: .market,
                quantity: exitQty,
                price: currentPrice,
                status: .new,
                createdAt: now
            )

            if let execution = paperEngine.execute(
                order: exitOrder,
                portfolio: inMemoryPortfolio,
                lastPrice: currentPrice,
                executedAt: now
            ) {
                inMemoryPortfolio = execution.0
                exitOrder.status = .filled
                try? await store.upsertOrder(exitOrder)
                try? await store.insertTrade(execution.1)
                exitOrders.append(exitOrder)
                exitTrades.append(execution.1)

                // Add to decisions
                decisions.append(SymbolDecision(
                    symbol: position.symbol,
                    signal: .sell,
                    action: .executed,
                    reason: reason,
                    edgeBps: 0,
                    expectedCostBps: executionGate.expectedCostBps(),
                    netEdgeBps: 0,
                    quantity: exitQty,
                    price: currentPrice
                ))

                AppLogger.info("EXIT: \(position.symbol) — \(reason)")
            }
        }
    } catch {
        AppLogger.warn("SL/TP check failed for \(position.symbol): \(error.localizedDescription)")
    }
}

// Update risk state after exits
if let riskState, !exitTrades.isEmpty {
    await riskState.postTradeUpdate(currentEquity: inMemoryPortfolio.equityUSDT)
}
```

IMPORTANT: Move the `var decisions`, `var orders`, `var executedTrades` declarations to BEFORE Phase 0 so exits can append to them. Currently they're declared after the social data fetch — move them to right after the reentrancy guard.

### 2.2: Add SL/TP levels to PositionsView

In PositionsView, for each position show:
- Stop Loss level: averagePrice * (1 - stopLossPct)
- Take Profit level: averagePrice * (1 + takeProfitPct)
- Distance to SL: percentage from current price to SL
- Distance to TP: percentage from current price to TP

Example row enhancement:
```swift
HStack {
    // ... existing columns ...
    VStack(alignment: .trailing, spacing: 2) {
        Text("SL: \(slPrice, format: .number.precision(.fractionLength(2)))")
            .font(.caption2).foregroundStyle(TothTheme.loss)
        Text("TP: \(tpPrice, format: .number.precision(.fractionLength(2)))")
            .font(.caption2).foregroundStyle(TothTheme.profit)
    }
    .frame(width: 100)
}
```

### 2.3: Show exit type in decisions

In DashboardView's DecisionRow, when the reason contains "Stop-loss" or "Take-profit", show a special badge:
```swift
if decision.reason.contains("Stop-loss") {
    TBadge(text: "SL", color: TothTheme.loss)
} else if decision.reason.contains("Take-profit") {
    TBadge(text: "TP", color: TothTheme.profit)
}
```

### 2.4: Update StateExporter

Add SL/TP levels to the position DTO for the web dashboard:
```swift
struct PositionDTO: Codable {
    // ... existing fields ...
    let stopLossPrice: Double
    let takeProfitPrice: Double
}
```

---

## TASK 3: DAILY P&L AND DRAWDOWN KPI TILES (~30 lines)

### 3.1: Add daily P&L to DashboardView

The KPI strip currently shows: Equity, Return, Sharpe, Drawdown, Positions.
Add two more metrics using data from RiskState:

In AppState, add if not present:
```swift
@Published var dailyPnLPct: Double = 0.0
@Published var currentDrawdownPct: Double = 0.0
```

In bindCoordinatorEvents() .cycleCompleted handler, update these from riskState snapshot.

In DashboardView kpiStrip, add:
```swift
KPITile(
    label: "Daily P&L",
    value: String(format: "%+.2f%%", appState.dailyPnLPct),
    color: appState.dailyPnLPct >= 0 ? TothTheme.profit : TothTheme.loss
)
KPITile(
    label: "Live DD",
    value: String(format: "%.2f%%", appState.currentDrawdownPct),
    color: appState.currentDrawdownPct > 5 ? TothTheme.loss : appState.currentDrawdownPct > 2 ? TothTheme.warn : TothTheme.accent
)
```

---

## TASK 4: WEB DASHBOARD STATE UPDATES (~20 lines)

Update StateExporter to include ALL new data for the web dashboard at localhost:8420.

Add to the exported JSON:
```swift
// In the Engine DTO:
var isHalted: Bool
var haltReason: String?
var dailyPnLPct: Double
var currentDrawdownPct: Double

// In Position DTOs:
var currentPrice: Double  // from latestPrices
var marketPnl: Double     // computed from current price
var stopLossPrice: Double
var takeProfitPrice: Double
```

---

## VERIFICATION CHECKLIST

1. `swift build` — zero errors, zero warnings
2. All existing tests pass
3. Verify SL/TP logic: if a position at avgPrice=$100 with stopLossPct=0.02:
   - SL should trigger at $98.00
   - TP should trigger at $104.00
4. Verify circuit breaker banner appears when dailyLossTripped or drawdownTripped is true
5. Verify PositionsView shows current price, computed P&L, and SL/TP levels
6. Verify BacktestView has symbol picker
7. Verify equity calculation uses market prices not just averagePrice
8. `grep -r "TODO\|FIXME\|HACK\|STUB" toth/` — report count

## FINAL OUTPUT (REQUIRED)

Provide:
1. Complete list of every file created or modified
2. For each: what changed and why
3. Compilation errors encountered and resolutions
4. Any design decisions not specified
5. Current stub/TODO count
6. `swift build` final output
7. Recommendation for NEXT prompt (Phase 2: ML Pipeline, Regime Detection, Audit Logger, or Walk-Forward Validation)
```
