# IMPLEMENTATION PLAN 01 — MVP Foundation

**Date:** 2026-02-15
**Scope:** WebSocket streaming, REST retry/backoff, runtime circuit breakers, historical candle download

---

## 1. Gap Analysis

### GAP 1: WebSocket Client is a Stub
- **File:** `BinanceWebSocketClient.swift`
- **Problem:** `receive()` discards all messages (no payload decoding). Only connects single-symbol streams. No reconnection logic. Wrong testnet URL (`wss://testnet.binance.vision` should be `wss://stream.testnet.binance.vision`).
- **Impact:** TradingCoordinator has zero real-time price data; relies entirely on REST polling every `loopIntervalSeconds` (3600s default).

### GAP 2: REST Client Has No Retry/Backoff
- **File:** `BinanceRESTClient.swift`
- **Problem:** Every HTTP call is fire-once. No retry on transient failures (5xx, timeouts). No 429 handling. No rate-limit header parsing (`X-MBX-USED-WEIGHT-1M`). BinanceAPIError enum lacks `rateLimited` and `ipBanned` cases.
- **Impact:** A single network blip kills an entire trading cycle. 429 responses could escalate to IP bans (HTTP 418).

### GAP 3: RiskManager Never Checks Daily Loss or Drawdown
- **File:** `RiskManager.swift`
- **Problem:** `validateOrder()` only checks position size and min notional. `maxDailyLossPct` and `maxDrawdownPct` from config are stored in `RiskLimits` but never used at runtime. No tracking of starting-of-day equity or peak equity.
- **Impact:** The app cannot enforce its own risk limits. Unlimited losses possible.

### GAP 4: No Historical Candle Download
- **File:** `BinanceRESTClient.swift`
- **Problem:** No `fetchKlines()` endpoint. BacktestView uses synthetic `sampleCandles()`. No batch download orchestrator. TradingCoordinator builds candles one-at-a-time from REST ticker prices.
- **Impact:** Backtests run on fake data. TradingCoordinator requires 35+ cycles (35+ hours at default interval) before it has enough candles for analysis.

### GAP 5: Spanish Strings in TradingCoordinator
- **File:** `TradingCoordinator.swift` lines 157, 174, 184, 354, 383, 399
- **Problem:** Status messages and decision reasons are in Spanish ("Sin datos sociales", "Social deshabilitado", etc.)
- **Impact:** Inconsistent with English UI. Will fix during Task 1/2/3 as we touch these files.

---

## 2. Dependency Graph

```
TASK 1: WebSocket Kline Streaming
    └── No dependencies (foundational)
    └── Produces: Real-time Candle stream via Combine publisher

TASK 2: REST Client Retry/Backoff
    └── No dependencies (foundational)
    └── Produces: Resilient HTTP layer for all REST calls
    └── Note: Shares RateLimiter awareness with Task 1 (headers)

TASK 3: Runtime Circuit Breakers
    └── Depends on: Task 2 (REST resilience for portfolio queries)
    └── Produces: RiskState actor, daily loss/drawdown enforcement

TASK 4: Historical Candle Download
    └── Depends on: Task 2 (retry/backoff for klines endpoint)
    └── Produces: fetchKlines(), DataDownloadManager, real backtest data
```

Tasks 1 and 2 are independent and could theoretically be parallel, but implementing them sequentially avoids merge conflicts in shared files (BinanceRESTClient, DependencyContainer).

---

## 3. File-by-File Change List

### TASK 1: WebSocket Kline Streaming

| File | Action | Changes |
|------|--------|---------|
| `Networking/BinanceWebSocketClient.swift` | **REWRITE** | Combined stream URL, JSON decoding of kline payload, Combine `PassthroughSubject<Candle, Never>`, exponential backoff reconnection (1s→2s→4s→...→60s cap), proper testnet URL |
| `Trading/TradingCoordinator.swift` | MODIFY | Subscribe to WebSocket candle stream, update `persistHourlyCandle` to use WS data when available, add `subscribeToCandleStream()` |
| `App/DependencyContainer.swift` | MODIFY | Wire updated WebSocketClient |
| `App/AppState.swift` | MODIFY | Add `@Published var lastWebSocketCandle: Candle?`, expose WS connection status |
| `UI/DashboardView.swift` | MODIFY | Show WS connection indicator |
| `App/StateExporter.swift` | MODIFY | Export WS status in Engine DTO |

### TASK 2: REST Client Retry/Backoff

| File | Action | Changes |
|------|--------|---------|
| `Networking/BinanceRESTClient.swift` | MODIFY | Add `performWithRetry()` wrapper, parse `X-MBX-USED-WEIGHT-1M`/`Retry-After` headers, add `rateLimited`/`ipBanned`/`timeout` error cases, wrap all 3 existing methods |
| `Utilities/RateLimiter.swift` | MODIFY | Add `updateFromServer(usedWeight:)` method to sync with actual Binance usage |
| `Networking/BinanceWebSocketClient.swift` | NO CHANGE | Already using URLSession directly |

### TASK 3: Runtime Circuit Breakers

| File | Action | Changes |
|------|--------|---------|
| `Risk/RiskState.swift` | **NEW** | `actor RiskState` tracking `startOfDayEquity`, `peakEquity`, `dailyLossTripped`, `drawdownTripped`, daily reset logic |
| `Risk/RiskManager.swift` | MODIFY | Add `checkCircuitBreakers(riskState:portfolio:) -> (allowed:Bool, reason:String)` |
| `Trading/TradingCoordinator.swift` | MODIFY | Call `checkCircuitBreakers()` at top of `runOnce()`, skip execution if tripped |
| `App/DependencyContainer.swift` | MODIFY | Create and inject `RiskState` |
| `App/AppState.swift` | MODIFY | Add `@Published var dailyLossTripped: Bool`, `@Published var drawdownTripped: Bool` |
| `UI/DashboardView.swift` | MODIFY | Show circuit breaker status in Engine card |
| `App/StateExporter.swift` | MODIFY | Export circuit breaker status |

### TASK 4: Historical Candle Download

| File | Action | Changes |
|------|--------|---------|
| `Networking/BinanceRESTClient.swift` | MODIFY | Add `fetchKlines(symbol:interval:limit:startTime:endTime:)` method |
| `Trading/DataDownloadManager.swift` | **NEW** | Batch download orchestrator: fetches N×1000 candle pages, respects rate limits, persists to SQLiteStore |
| `App/DependencyContainer.swift` | MODIFY | Create DataDownloadManager |
| `App/AppState.swift` | MODIFY | Add `@Published var downloadProgress: DownloadProgress?` |
| `UI/BacktestView.swift` | MODIFY | Replace `sampleCandles()` with real data download button, show download progress |
| `App/StateExporter.swift` | MODIFY | Export download progress |
| `Trading/TradingCoordinator.swift` | MODIFY | On startup, check if symbols have <35 candles and trigger download |

---

## 4. Risk Assessment

| Risk | Severity | Mitigation |
|------|----------|------------|
| WebSocket testnet may be unstable | Medium | Exponential backoff + fallback to REST polling |
| Rate limit exceeded during candle download | High | Batch with sleep, parse X-MBX-USED-WEIGHT-1M, abort on 429 |
| Circuit breaker false triggers on first launch | Low | Default `startOfDayEquity` to current equity on init |
| `-default-isolation MainActor` conflicts with new actor types | Medium | Mark `RiskState` as `actor` (not MainActor), use `nonisolated` where needed |
| Combine publisher memory leaks | Low | Use `AnyCancellable` bags, weak self in sinks |
| Compiler type-check timeouts | Medium | Break complex closures into sub-expressions with explicit types |

---

## 5. Complexity Estimates

| Task | New Files | Modified Files | Est. Lines | Complexity |
|------|-----------|---------------|------------|------------|
| Task 1: WebSocket | 0 | 6 | ~250 | Medium-High |
| Task 2: REST Retry | 0 | 2 | ~150 | Medium |
| Task 3: Circuit Breakers | 1 | 5 | ~180 | Medium |
| Task 4: Candle Download | 1 | 5 | ~200 | Medium |
| **Total** | **2** | **~12 unique** | **~780** | |

---

## 6. Implementation Order

1. **TASK 1** — WebSocket (everything else needs real-time price data)
2. **TASK 2** — REST Retry (candle download needs resilient HTTP)
3. **TASK 3** — Circuit Breakers (needs portfolio data flowing from Tasks 1+2)
4. **TASK 4** — Historical Download (needs retry from Task 2, backtest needs candles)

Each task will be verified with `xcodebuild build` (0 errors) before proceeding.
