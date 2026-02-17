# PROMPT 01 — MVP Foundation: WebSocket + Retry + Circuit Breakers + Historical Data

> **Ejecutar con**: `claude --dangerously-skip-permissions`
> **Pegar TODO el bloque de abajo**

---

```
# TOTH TRADING TERMINAL — PROMPT 01: MVP FOUNDATION

You are completing the Toth Trading Terminal, a macOS SwiftUI app for algorithmic crypto trading on Binance.

## STEP 1: RESEARCH (mandatory — do NOT skip)

Before writing ANY code, read and understand the entire codebase. This is critical because changes are interdependent.

### 1A. Read all documentation files:
- README.md
- docs/ARCHITECTURE.md
- docs/MVP_V1_SCOPE.md
- docs/RESEARCH_BASE.md
- docs/ROADMAP_ISSUES.md

### 1B. Read ALL Swift source files (every single one in toth/):

**Core architecture — read these first and understand the dependency graph:**
- toth/Config/AppConfig.swift → all config parameters, defaults, validation rules
- toth/App/DependencyContainer.swift → how everything is wired together
- toth/App/AppState.swift → @MainActor ObservableObject, state management, loop control, StateExporter binding

**Trading loop — understand the 2-phase architecture:**
- toth/Trading/TradingCoordinator.swift → parallel analysis (TaskGroup) → sequential execution (portfolio mutation)
- toth/Trading/PaperTradingEngine.swift → slippage + fee simulation
- toth/Trading/ExecutionGate.swift → cost-aware gating: netEdge = edgeBps - (feeBps + slippageBps)

**Risk — note what IS and IS NOT enforced:**
- toth/Risk/RiskManager.swift → validateOrder() only checks price/notional/position. maxDailyLossPct and maxDrawdownPct are DEFINED but NEVER enforced. stopLossPct and takeProfitPct are DEFINED but NEVER used.

**Networking — note the stubs and gaps:**
- toth/Networking/BinanceRESTClient.swift → HMAC signing works, but NO retry/backoff for HTTP 429/418
- toth/Networking/BinanceWebSocketClient.swift → BARE STUB: connects but discards ALL messages
- toth/Networking/LunarCrushClient.swift → functional, parallel fetch with freshness resolution

**Data & ML:**
- toth/Storage/SQLiteStore.swift → actor-based, WAL mode, statement caching, 4 tables
- toth/Features/FeatureEngineering.swift → 6 features via Accelerate/vDSP
- toth/Utilities/TechnicalIndicators.swift → vectorized RSI, EMA, MACD, volatility
- toth/ML/MLInferenceClient.swift → protocol + CoreML stub (.hold) + PythonServiceClient (localhost:8000)

**Portfolio:**
- toth/Portfolio/PortfolioOptimizer.swift → BOTH optimizers are stubs returning equal weights

**UI — understand existing patterns (TCard, TBadge, TStatRow, KPITile):**
- toth/UI/ContentView.swift → NavigationSplitView, sidebar items
- toth/UI/DashboardView.swift → the main view with KPIs, engine controls, decisions
- toth/UI/BacktestView.swift → equity curve + trades table, uses SYNTHETIC sampleCandles()
- toth/UI/SettingsView.swift → API keys with Keychain, paper toggle

**Models:**
- toth/Models/Candle.swift
- toth/Models/Portfolio.swift
- toth/Models/SocialSignal.swift

**Web:**
- toth-server.py → Python HTTP server on port 8420
- toth-web-preview.html → reads /api/state (from ~/.toth-state.json)

**State Export:**
- toth/App/StateExporter.swift → DTO mapping, JSON to ~/.toth-state.json

### 1C. Research Binance API docs (web search):

Search for and understand:
1. **Kline WebSocket format**: the exact JSON payload structure for wss://stream.binance.com:9443/ws/btcusdt@kline_1h — specifically the "e", "k" nested object with fields: t, T, s, i, o, h, l, c, v, x (is candle closed)
2. **Combined streams**: the /stream?streams=stream1/stream2 endpoint format
3. **Testnet WebSocket URL**: wss://testnet.binance.vision/ws vs mainnet wss://stream.binance.com:9443/ws
4. **GET /api/v3/klines**: parameters (symbol, interval, limit max 1000, startTime, endTime in milliseconds), response format (array of arrays), rate limit weight (2 for <=500, 5 for 501-1000)
5. **Rate limit headers**: X-MBX-USED-WEIGHT-1M, X-MBX-ORDER-COUNT-1M, what the limits are (1200 weight/min for spot)
6. **HTTP 429 handling**: Retry-After header, backoff requirements
7. **HTTP 418 handling**: IP ban, how long, consequences

### 1D. Create implementation plan

After reading everything, create a file at docs/IMPLEMENTATION_PLAN_01.md with:
- Summary of every gap you found
- Dependency graph between the 4 tasks in this prompt
- File-by-file change list
- Risk assessment (what could break)
- Estimated complexity per task

Then proceed to implementation.

## STEP 2: IMPLEMENT (in this exact order)

### TASK 1: WebSocket Kline Streaming
**Why first**: Everything else needs real-time price data. Currently the app polls REST every 3600s.

**File: toth/Networking/BinanceWebSocketClient.swift**

Current code is a stub:
```swift
private func receive() {
    task?.receive { [weak self] result in
        switch result {
        case .success:
            self?.receive()  // ← DISCARDS the message entirely
        case .failure(let error):
            AppLogger.warn("WebSocket receive error: \(error.localizedDescription)")
        }
    }
}
```

Replace with full implementation:

a) Define `BinanceKlineEvent` as a Codable struct:
   - Match the exact Binance kline WebSocket payload structure
   - The main message has an "e" (event type = "kline") and "k" (kline data) object
   - The "k" object contains: t (openTime), T (closeTime), s (symbol), i (interval), o (open), h (high), l (low), c (close), v (volume), x (is closed boolean)
   - All price fields come as Strings from Binance — parse to Double

b) Add a Combine publisher:
   ```swift
   import Combine
   let klineSubject = PassthroughSubject<BinanceKlineEvent, Never>()
   var klinePublisher: AnyPublisher<BinanceKlineEvent, Never> { klineSubject.eraseToAnyPublisher() }
   ```

c) Implement message parsing in receive():
   - On .success(.string(let text)): decode JSON → BinanceKlineEvent → publish on subject
   - On .success(.data(let data)): same decode path
   - On .failure: trigger reconnection (see below)
   - Always call receive() again after success

d) Exponential backoff reconnection:
   - Private var reconnectAttempt: Int = 0
   - On connection failure: wait delay = min(pow(2, attempt) seconds, 60s), then reconnect
   - On successful message: reset reconnectAttempt = 0
   - Log each reconnection attempt via AppLogger.info

e) Combined streams support:
   ```swift
   func subscribeMultipleStreams(symbols: [String], interval: String) {
       let streams = symbols.map { "\($0.lowercased())@kline_\(interval)" }.joined(separator: "/")
       let base = config.environment == .testnet ? "wss://testnet.binance.vision" : "wss://stream.binance.com:9443"
       let urlString = "\(base)/stream?streams=\(streams)"
       // ... connect
   }
   ```
   When using combined streams, the payload is wrapped: {"stream":"btcusdt@kline_1h","data":{...the kline event...}}
   Handle both single-stream and combined-stream formats.

f) Lifecycle management:
   - Add `isConnected: Bool` property
   - On disconnect: cancel task, nil it out, stop reconnection
   - Make class @Sendable safe (careful with mutable state)

**File: toth/Trading/TradingCoordinator.swift**

Wire the WebSocket:
- Add optional property: `private var klineCancellable: AnyCancellable?`
- In init or a new `subscribeToKlines(client:)` method:
  - Subscribe to klinePublisher
  - Filter for closed candles (event.isClosed == true)
  - On closed candle: persist via store.upsertCandles(), optionally trigger analysis for that symbol
- Don't break existing REST-based flow — WebSocket supplements it

**File: toth/App/AppState.swift**

- Add connect/disconnect calls tied to engine state
- When coordinator starts → connect WebSocket
- When coordinator stops → disconnect WebSocket
- Access the webSocketClient from DependencyContainer

**Verify**: `swift build` must compile with zero errors.

---

### TASK 2: REST Client Retry/Backoff
**Why second**: Historical download (Task 4) will hammer the REST API. Without retry logic, we'll get IP banned.

**File: toth/Networking/BinanceRESTClient.swift**

a) Add RetryPolicy struct (can be inside the file or a separate small file):
   ```swift
   struct RetryPolicy {
       var maxRetries: Int = 3
       var baseDelayMs: Int = 500
       var maxDelayMs: Int = 30_000
       var jitterFactor: Double = 0.1

       func delay(attempt: Int) -> UInt64 {
           let base = Double(baseDelayMs) * pow(2.0, Double(attempt))
           let jitter = Double.random(in: 0...(Double(baseDelayMs) * jitterFactor))
           let ms = min(base + jitter, Double(maxDelayMs))
           return UInt64(ms * 1_000_000) // nanoseconds
       }
   }
   ```

b) Create a private generic retry wrapper method:
   ```swift
   private func performWithRetry<T>(
       operation: String,
       retryPolicy: RetryPolicy = RetryPolicy(),
       block: () async throws -> (Data, HTTPURLResponse)
   ) async throws -> (Data, HTTPURLResponse) {
       // Implementation: try block(), on failure check status code:
       // - 429: read Retry-After header (seconds), wait, retry
       // - 418: log CRITICAL, throw a specific IPBanError (do NOT retry)
       // - 5xx: retry with backoff
       // - 4xx (other): throw immediately, no retry
       // - Network error (URLError): retry with backoff
       // After maxRetries exhausted: throw last error
   }
   ```

c) Wrap ALL existing HTTP calls through this retry wrapper:
   - fetchPriceTicker
   - placeOrder
   - fetchExchangeFilters
   - (and the new fetchKlines you'll add in Task 4)

d) Parse rate limit headers after every successful response:
   ```swift
   if let weightStr = response.value(forHTTPHeaderField: "X-MBX-USED-WEIGHT-1M"),
      let weight = Int(weightStr) {
       rateLimiter.updateUsedWeight(weight)
   }
   ```

e) Update RateLimiter to preemptively throttle:
   - Track usedWeight from headers
   - If usedWeight > 960 (80% of 1200 limit): add artificial 1-second delay before next request
   - If usedWeight > 1100 (91%): add 5-second delay
   - Add circuit breaker: 3 consecutive 429s in 5 minutes → pause ALL requests for 60 seconds

f) Define specific error types:
   ```swift
   enum BinanceAPIError: Error {
       case rateLimited(retryAfterSeconds: Int?)
       case ipBanned
       case serverError(statusCode: Int, body: String)
       case invalidResponse(statusCode: Int)
   }
   ```

**Verify**: `swift build` must compile with zero errors.

---

### TASK 3: Runtime Circuit Breakers
**Why third**: Before we can safely run more trades (with WebSocket data), we need the safety net.

**Current problem in toth/Risk/RiskManager.swift:**
```swift
struct RiskLimits {
    var maxDailyLossPct: Decimal = 0.02   // ← DEFINED
    var maxDrawdownPct: Decimal = 0.10     // ← DEFINED
    // But validateOrder() NEVER checks these!
}
```

a) Create `RiskState` (actor for thread safety):
   ```swift
   // New file: toth/Risk/RiskState.swift
   actor RiskState {
       private(set) var dailyStartEquity: Decimal
       private(set) var peakEquity: Decimal
       private(set) var isHalted: Bool = false
       private(set) var haltReason: String?
       private(set) var haltedAt: Date?

       init(initialEquity: Decimal) {
           self.dailyStartEquity = initialEquity
           self.peakEquity = initialEquity
       }

       func updateEquity(_ equity: Decimal) { peakEquity = max(peakEquity, equity) }
       func resetDaily(_ equity: Decimal) { dailyStartEquity = equity }
       func halt(reason: String) { isHalted = true; haltReason = reason; haltedAt = Date() }
       func reset() { isHalted = false; haltReason = nil; haltedAt = nil }

       func checkDailyLoss(currentEquity: Decimal, maxLossPct: Decimal) -> Bool {
           guard dailyStartEquity > 0 else { return false }
           let lossPct = (dailyStartEquity - currentEquity) / dailyStartEquity
           return lossPct >= maxLossPct
       }

       func checkDrawdown(currentEquity: Decimal, maxDrawdownPct: Decimal) -> Bool {
           guard peakEquity > 0 else { return false }
           let drawdownPct = (peakEquity - currentEquity) / peakEquity
           return drawdownPct >= maxDrawdownPct
       }
   }
   ```

b) Wire into TradingCoordinator:
   - Add `private let riskState: RiskState` property, initialize in init with starting equity
   - At the TOP of runOnce(), BEFORE any analysis:
     ```swift
     // Pre-flight risk check
     let currentEquity = inMemoryPortfolio.equityUSDT
     await riskState.updateEquity(currentEquity)

     if await riskState.isHalted {
         emit(.cycleFailed("Trading halted: \(await riskState.haltReason ?? "unknown")"))
         return fallback
     }

     if await riskState.checkDailyLoss(currentEquity: currentEquity, maxLossPct: config.maxDailyLossPct) {
         await riskState.halt(reason: "Daily loss limit breached (\(config.maxDailyLossPct * 100)%)")
         emit(.cycleFailed("CIRCUIT BREAKER: Daily loss limit"))
         return fallback
     }

     if await riskState.checkDrawdown(currentEquity: currentEquity, maxDrawdownPct: config.maxDrawdownPct) {
         await riskState.halt(reason: "Max drawdown breached (\(config.maxDrawdownPct * 100)%)")
         emit(.cycleFailed("CIRCUIT BREAKER: Max drawdown"))
         return fallback
     }
     ```
   - After EACH trade in executeAnalysis(): re-check thresholds

c) Daily equity reset:
   - Track lastDailyResetDate: Date? in RiskState
   - In runOnce(): if calendar day (UTC) changed since last reset → call riskState.resetDaily(currentEquity)

d) AppState integration:
   - Add @Published var isHalted: Bool = false
   - Add @Published var haltReason: String? = nil
   - Add resetCircuitBreaker() method that calls riskState.reset()
   - Update from coordinator events

e) DashboardView:
   - Show "HALTED" TBadge (red) in Engine Status card when isHalted
   - Add "Reset Circuit Breaker" button (only visible when halted, use .destructive style)
   - Show daily P&L percentage near KPI tiles

f) StateExporter:
   - Add to Snapshot DTO: isHalted, haltReason, dailyPnLPct, drawdownPct

**Verify**: `swift build` must compile with zero errors.

---

### TASK 4: Historical Candle Download
**Why fourth**: After retry logic is in place, we can safely make many API calls. This enables real backtesting.

**File: toth/Networking/BinanceRESTClient.swift**

a) Add klines endpoint:
   ```swift
   func fetchKlines(
       symbol: String,
       interval: String,
       limit: Int = 1000,
       startTime: Date? = nil,
       endTime: Date? = nil
   ) async throws -> [Candle] {
       // GET /api/v3/klines
       // params: symbol, interval, limit (max 1000), startTime (ms), endTime (ms)
       // Response is array of arrays:
       // [[openTime, open, high, low, close, volume, closeTime, ...], ...]
       // Parse each inner array: index 0=openTime(ms), 1=open(string), 2=high(string),
       //   3=low(string), 4=close(string), 5=volume(string), 6=closeTime(ms)
       // Convert to Candle objects
       // Use performWithRetry wrapper
   }
   ```

b) Add batch download method:
   ```swift
   func downloadHistory(
       symbol: String,
       interval: String,
       days: Int,
       onProgress: @Sendable (Int, Int) -> Void = { _, _ in }
   ) async throws -> [Candle] {
       // Calculate start = now - days, end = now
       // Batch in chunks of 1000 candles
       // For each batch: fetchKlines with endTime = previous batch's first openTime - 1ms
       // Add 200ms delay between batches (rate limiting)
       // Return all candles sorted by openTime
   }
   ```

**New file: toth/Trading/DataDownloadManager.swift**

```swift
final class DataDownloadManager: ObservableObject {
    @Published var progress: [String: Double] = [:]
    @Published var isDownloading: Bool = false
    @Published var error: String?

    private let restClient: BinanceRESTClient
    private let store: SQLiteStore

    func downloadAll(symbols: [String], interval: String, days: Int) async {
        // Sequential per symbol to avoid rate limits
        // Update progress per symbol
        // Persist each batch via store.upsertCandles
        // Handle errors per-symbol (don't fail all if one fails)
    }
}
```

**File: toth/App/DependencyContainer.swift**
- Add DataDownloadManager to the container
- Wire restClient and store

**File: toth/App/AppState.swift**
- Add `@Published var downloadManager: DataDownloadManager`
- Add `startHistoricalDownload(days: Int)` convenience method

**File: toth/UI/DashboardView.swift**
- Add "Download History" button in the engine controls area
- Show per-symbol progress bars when downloading
- Disable button while engine is running or already downloading
- Default: 90 days, 1h interval, for all config.tradingSymbols

**File: toth/UI/BacktestView.swift**
- Replace `sampleCandles()` usage:
  - Try to load from SQLiteStore first
  - If no data available, show message: "No historical data. Download from Dashboard first."
  - Keep sampleCandles() only as demo fallback with a "Using demo data" label
- Add symbol picker dropdown (from config.tradingSymbols)
- Add date range inputs (start/end, default: last 30 days)

**Verify**: `swift build` must compile with zero errors.

---

## STEP 3: INTEGRATION VERIFICATION

After all 4 tasks are complete, verify:

1. Run `swift build` — must compile with ZERO errors and ZERO warnings
2. Check that all new files have proper `import` statements
3. Check that DependencyContainer correctly wires all new dependencies
4. Check that AppState properly initializes and publishes new state
5. Verify TradingCoordinator.runOnce() flow:
   a. Pre-flight circuit breaker check ← NEW
   b. Social data fetch (existing)
   c. Check open positions for SL/TP (not in this prompt, noted for future)
   d. Phase 1: Parallel analysis with TaskGroup (existing)
   e. Phase 2: Sequential execution (existing)
   f. Post-trade risk state update ← NEW
   g. Emit cycle report (existing)
6. Run `grep -r "TODO\|FIXME\|HACK\|STUB" toth/` and report any remaining stubs

## STEP 4: FINAL OUTPUT

When done, provide:
1. A complete list of every file you created or modified
2. For each file: what changed and why
3. Any compilation errors encountered and how you resolved them
4. Any design decisions you made that weren't specified
5. Any concerns or risks you identified
6. What should be implemented NEXT (your recommendation)
7. Run `swift build` one final time and paste the output

This output is critical — it will be used to generate the next implementation prompt.
```
