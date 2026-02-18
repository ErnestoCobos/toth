# PROMPT 07 — SSE Web Dashboard · Multi-Timeframe Confirmation · Performance Analytics View

## Context
You are continuing work on **Toth Trading Terminal**, a macOS SwiftUI app for algorithmic Binance spot trading. The project has 51 Swift files, 9 test files, builds with 0 errors and 12/12 tests passing.

**CRITICAL:** Before writing ANY code, READ every file mentioned in the Current State section below. DO NOT rewrite existing working code. Only ADD new code or MODIFY specific sections as instructed.

## Current State (READ FIRST)

### Files you MUST read before starting:
```
toth/App/StateExporter.swift          — Exports JSON to ~/.toth-state.json (209 lines)
toth/App/AppState.swift               — 25+ @Published properties, binds coordinator events
toth/App/DependencyContainer.swift    — Central wiring, all dependencies
toth/Trading/TradingCoordinator.swift — Main trading loop, 3-phase cycle
toth/Storage/SQLiteStore.swift        — Actor, WAL mode, candles/social/orders/trades tables
toth/Networking/BinanceRESTClient.swift — REST client with retry/backoff
toth/Features/RegimeDetector.swift    — ADX/ATR regime classification
toth/Utilities/TechnicalIndicators.swift — Vectorized via Accelerate/vDSP
toth/UI/DashboardView.swift           — Current dashboard
toth/UI/BacktestView.swift            — Backtest + walk-forward views
toth/Config/AppConfig.swift           — All config params with save()/load()
toth-server.py                        — Current polling HTTP server (port 8420)
toth-web-preview.html                 — Current web dashboard HTML
toth/Domain/Models/Candle.swift
toth/Domain/Models/Trade.swift
toth/Domain/Models/Metrics.swift
```

### What already works:
- StateExporter writes JSON snapshot to ~/.toth-state.json on every cycle
- toth-server.py serves /api/state (polling, reads file each request)
- toth-web-preview.html fetches /api/state on timer and renders
- SQLiteStore has tables: candles, social_metrics_hourly, orders, trades
- TradingCoordinator runs 3-phase cycle: Phase 0 (SL/TP exits), Phase 1 (parallel analysis), Phase 2 (sequential execution)
- RegimeDetector classifies using ADX + ATR (5 regimes)
- TechnicalIndicators has: EMA, RSI, MACD, ATR, ADX, volatility, Sharpe, maxDrawdown
- AppConfig has timeFrame = "1h", loopIntervalSeconds = 3600

---

## Task 1: SSE Web Dashboard (replace file polling)

### 1A. Swift-side SSE endpoint via StateExporter

**Goal:** Instead of writing JSON to a file, add an embedded HTTP server inside the macOS app that streams SSE events to browser clients.

**File: `toth/App/EmbeddedSSEServer.swift` (NEW)**

Create a lightweight SSE server using `NWListener` (Network.framework — already available on macOS, no dependencies):

```swift
import Foundation
import Network

actor EmbeddedSSEServer {
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private let port: UInt16
    private let queue = DispatchQueue(label: "toth.sse.server")

    init(port: UInt16 = 8421) {
        self.port = port
    }

    func start() throws { ... }  // Create NWListener on TCP port
    func stop() { ... }          // Cancel listener + all connections

    // Called by AppState whenever state changes
    func broadcast(_ snapshot: StateExporter.Snapshot) { ... }
    // Encode snapshot to JSON, write as SSE "data: {json}\n\n" to all connections

    // Handle incoming HTTP requests:
    // GET /events → SSE stream (Content-Type: text/event-stream, Connection: keep-alive)
    // GET /api/state → single JSON response (backward compat with polling)
    // GET / or GET /dashboard → serve the HTML inline or redirect
    // Add CORS headers: Access-Control-Allow-Origin: *
}
```

Implementation details:
- Parse minimal HTTP request (just need method + path from first line)
- For SSE: send headers, keep connection open, push events on broadcast()
- For /api/state: send JSON response, close connection
- Remove dead connections on write failure
- Use `nw_listener_set_new_connection_handler` pattern
- Port 8421 (avoids conflict with existing toth-server.py on 8420)

### 1B. Wire into AppState

**File: `toth/App/AppState.swift` (MODIFY)**

Add property:
```swift
let sseServer: EmbeddedSSEServer
```

In init or setup, start the server. On every state change (in `bindCoordinatorEvents` and `bindWebSocket`), call:
```swift
Task { await sseServer.broadcast(StateExporter.buildSnapshot(from: self)) }
```

### 1C. Refactor StateExporter.export() to return Snapshot

**File: `toth/App/StateExporter.swift` (MODIFY)**

Extract the snapshot-building logic into a static method:
```swift
@MainActor
static func buildSnapshot(from appState: AppState) -> Snapshot { ... }

@MainActor
static func export(_ appState: AppState) {
    let snapshot = buildSnapshot(from: appState)
    // ... existing file-write logic (keep for backward compat)
}
```

### 1D. Update web dashboard for SSE

**File: `toth-web-preview.html` (MODIFY)**

Replace the polling timer with EventSource:
```javascript
const evtSource = new EventSource('http://localhost:8421/events');
evtSource.onmessage = (event) => {
    const state = JSON.parse(event.data);
    updateDashboard(state);
};
evtSource.onerror = () => {
    // Fallback to polling /api/state every 5s
};
```

Keep backward compatibility: if SSE fails, fall back to polling the old endpoint.

---

## Task 2: Multi-Timeframe Trend Confirmation

### Goal
Add a higher-timeframe (4h or 1d) trend filter that the TradingCoordinator checks before executing trades. If the higher TF trend contradicts the signal, reduce confidence or skip the trade.

### 2A. MultiTimeframeAnalyzer

**File: `toth/Features/MultiTimeframeAnalyzer.swift` (NEW)**

```swift
import Foundation

struct TimeframeTrend: Sendable {
    let timeframe: String        // "4h" or "1d"
    let trend: TrendDirection    // .bullish, .bearish, .neutral
    let strength: Double         // 0.0 - 1.0
    let ema20: Double
    let ema50: Double
    let rsi: Double
    let regime: MarketRegime
}

enum TrendDirection: String, Sendable {
    case bullish, bearish, neutral
}

struct MultiTimeframeAnalyzer: Sendable {
    /// Analyze higher timeframe candles to determine trend direction
    func analyzeTrend(candles: [Candle]) -> TimeframeTrend {
        // Requirements:
        // 1. Compute EMA-20 and EMA-50 from closes
        // 2. If EMA-20 > EMA-50 → bullish, EMA-20 < EMA-50 → bearish, else neutral
        // 3. Strength = abs(EMA-20 - EMA-50) / EMA-50, clamped to [0, 1]
        // 4. Also compute RSI-14 for overbought/oversold filter
        // 5. Use RegimeDetector for regime on higher TF
        // Return TimeframeTrend
    }

    /// Check if a signal aligns with higher timeframe trend
    func confirmationMultiplier(signal: MLSignal, higherTFTrend: TimeframeTrend) -> Double {
        // Buy + bullish HTF → 1.2 (boost)
        // Buy + bearish HTF → 0.5 (penalty)
        // Sell + bearish HTF → 1.2
        // Sell + bullish HTF → 0.5
        // Neutral HTF → 1.0
        // If RSI > 80 and buy → 0.6 (overbought)
        // If RSI < 20 and sell → 0.6 (oversold)
    }
}
```

### 2B. Integrate into TradingCoordinator

**File: `toth/Trading/TradingCoordinator.swift` (MODIFY)**

In `analyzeSymbol()`, after loading the primary candles (1h), also load higher-timeframe candles:

```swift
// After: let candles = try await store.loadCandles(symbol: symbol, timeframe: config.timeFrame, limit: 300)

// Load higher TF candles for trend confirmation
let htfTimeframe = higherTimeframe(for: config.timeFrame)  // "1h" → "4h", "4h" → "1d"
let htfCandles = try await store.loadCandles(symbol: symbol, timeframe: htfTimeframe, limit: 100)

var htfConfirmation = 1.0
if htfCandles.count >= 55 {
    let mtfAnalyzer = MultiTimeframeAnalyzer()
    let htfTrend = mtfAnalyzer.analyzeTrend(candles: htfCandles)
    htfConfirmation = mtfAnalyzer.confirmationMultiplier(signal: prediction.signal, higherTFTrend: htfTrend)
}
```

Apply `htfConfirmation` as an additional multiplier on `edgeBps`:
```swift
let edgeBps = rawEdge * confidenceMultiplier * htfConfirmation
```

Add helper:
```swift
private func higherTimeframe(for tf: String) -> String {
    switch tf {
    case "1m": return "5m"
    case "5m": return "15m"
    case "15m": return "1h"
    case "1h": return "4h"
    case "4h": return "1d"
    default: return "1d"
    }
}
```

### 2C. Fetch higher-timeframe candles in DataDownloadManager

**File: `toth/Trading/DataDownloadManager.swift` (MODIFY)**

When downloading historical data, also download the higher timeframe. Add to the download loop:

```swift
let htfTimeframe = higherTimeframe(for: config.timeFrame)
// Also fetch htfTimeframe candles for each symbol
```

### 2D. Add HTF trend to SymbolAnalysis and StateExporter

Include the `TimeframeTrend` in `SymbolAnalysis` so it gets logged in audit and exported to the dashboard.

---

## Task 3: Performance Analytics View (SwiftUI)

### Goal
Add a new "Analytics" tab showing detailed trading performance: cumulative P&L chart, trade history table, win/loss breakdown, performance by regime, and daily returns heatmap.

### 3A. PerformanceAnalytics model

**File: `toth/Domain/Models/PerformanceAnalytics.swift` (NEW)**

```swift
import Foundation

struct PerformanceAnalytics: Sendable {
    let totalTrades: Int
    let winCount: Int
    let lossCount: Int
    let winRate: Double
    let averageWinPct: Double
    let averageLossPct: Double
    let profitFactor: Double       // totalGains / totalLosses
    let expectancy: Double         // (winRate * avgWin) - (lossRate * avgLoss)
    let largestWin: Double
    let largestLoss: Double
    let averageHoldingPeriod: TimeInterval
    let tradesPerDay: Double
    let dailyReturns: [(date: String, returnPct: Double)]
    let cumulativeReturns: [(date: String, equityUSDT: Double)]
    let regimePerformance: [MarketRegime: RegimePerf]
    let symbolPerformance: [String: SymbolPerf]
}

struct RegimePerf: Sendable {
    let trades: Int
    let winRate: Double
    let totalReturnPct: Double
}

struct SymbolPerf: Sendable {
    let trades: Int
    let winRate: Double
    let totalReturnPct: Double
    let averageEdgeBps: Double
}
```

### 3B. PerformanceCalculator

**File: `toth/Features/PerformanceCalculator.swift` (NEW)**

```swift
struct PerformanceCalculator {
    /// Compute analytics from trade history
    /// Match buy→sell pairs to compute per-trade P&L
    /// Group by day for daily returns
    /// Group by regime for regime performance (use RegimeDetector on candle windows)
    func compute(
        trades: [Trade],
        candles: [String: [Candle]],
        startingCapital: Decimal
    ) -> PerformanceAnalytics { ... }
}
```

Implementation:
- Match trades into round-trip pairs (buy then sell for same symbol)
- Compute per-pair P&L as (sellPrice - buyPrice) / buyPrice * 100
- Holding period = sell.executedAt - buy.executedAt
- Daily returns from equity curve
- Profit factor = sum(wins) / abs(sum(losses)), or ∞ if no losses
- Expectancy = (winRate * avgWin) + ((1-winRate) * avgLoss)  [avgLoss is negative]

### 3C. AnalyticsView

**File: `toth/UI/AnalyticsView.swift` (NEW)**

SwiftUI view with 4 sections:

1. **KPI Header Row** — Total trades, win rate, profit factor, expectancy, Sharpe, max DD
2. **Cumulative Equity Chart** — Line chart using the same chart approach as BacktestView
3. **Trade History Table** — Sortable by date, symbol, side, quantity, price, P&L%, holding time
4. **Regime Performance Grid** — 5 regimes, each showing trade count, win rate, return%
5. **Per-Symbol Breakdown** — Table with symbol, trades, win rate, return%, avg edge

Load data from SQLiteStore.loadTrades() + candles on appear. Show loading spinner while computing.

### 3D. Wire into ContentView

**File: `toth/ContentView.swift` (MODIFY)**

Add "Analytics" tab in the sidebar/tab bar, routing to AnalyticsView. Pass AppState so it can access store and config.

### 3E. Add loadAllTrades to SQLiteStore

**File: `toth/Storage/SQLiteStore.swift` (MODIFY)**

Add method:
```swift
func loadAllTrades(limit: Int = 10000) throws -> [Trade] {
    // SELECT * FROM trades ORDER BY executed_at DESC LIMIT ?
}
```

---

## Task 4: Tests & Verification

### 4A. MultiTimeframeAnalyzerTests

**File: `tothTests/MultiTimeframeAnalyzerTests.swift` (NEW)**

Test cases:
- Bullish trend (EMA-20 > EMA-50) returns .bullish with positive strength
- Bearish trend returns .bearish
- Flat EMAs return .neutral
- Buy signal + bullish HTF → multiplier > 1.0
- Buy signal + bearish HTF → multiplier < 1.0
- Overbought RSI + buy → reduced multiplier

### 4B. PerformanceCalculatorTests

**File: `tothTests/PerformanceCalculatorTests.swift` (NEW)**

Test cases:
- 3 winning trades + 1 losing trade → correct win rate, profit factor
- Empty trade list → sensible defaults (0 trades, 0 win rate)
- Single buy without matching sell → excluded from round-trip analysis

### 4C. Build + run ALL tests

```bash
xcodebuild -scheme toth -destination 'platform=macOS' build 2>&1 | tail -20
xcodebuild -scheme toth -destination 'platform=macOS' test 2>&1 | tail -40
```

**Required outcome: BUILD SUCCEEDED, ALL tests pass (should be 14+ tests now), 0 stubs.**

---

## Constraints
- macOS 14+, Swift 5.9+
- Use only frameworks already in the project: Foundation, SQLite3, Network, Accelerate, SwiftUI, Charts
- Do NOT add any SPM / CocoaPods dependencies
- Do NOT rewrite files that already work — only add or modify specific sections
- All strings in English
- Maintain `Sendable` conformance on all models
- All new files must compile without warnings

## Completion Checklist
```
[ ] Task 1: EmbeddedSSEServer.swift created and wired into AppState
[ ] Task 1: StateExporter refactored with buildSnapshot()
[ ] Task 1: toth-web-preview.html uses EventSource with polling fallback
[ ] Task 2: MultiTimeframeAnalyzer.swift with trend analysis + confirmation multiplier
[ ] Task 2: TradingCoordinator uses HTF confirmation in analyzeSymbol()
[ ] Task 2: DataDownloadManager fetches higher TF candles
[ ] Task 3: PerformanceAnalytics model + PerformanceCalculator
[ ] Task 3: AnalyticsView with 5 sections
[ ] Task 3: ContentView updated with Analytics tab
[ ] Task 3: SQLiteStore.loadAllTrades() added
[ ] Task 4: MultiTimeframeAnalyzerTests pass
[ ] Task 4: PerformanceCalculatorTests pass
[ ] Task 4: BUILD SUCCEEDED, ALL tests pass, 0 stubs
```
