# PROMPT 01 — EXECUTE: Complete MVP Foundation

> Ejecutar con: `claude --dangerously-skip-permissions`

---

```
# TOTH — EXECUTE PROMPT 01: Complete MVP Foundation

You have already read the codebase and generated an implementation plan. Now execute it, but with these CRITICAL corrections.

## IMPORTANT: TASKS 1 & 2 ARE ALREADY PARTIALLY DONE

Before implementing, READ the current state of these files because they have ALREADY been modified:

1. READ toth/Networking/BinanceWebSocketClient.swift — this is ALREADY fully implemented (231 lines) with:
   - Combined streams, Combine PassthroughSubject<Candle, Never>, exponential backoff reconnection
   - URLSessionWebSocketDelegate, CombinedStreamWrapper/KlineEvent/KlinePayload Codable structs
   - connect(symbols:), disconnect(), handleMessage(), scheduleReconnect()
   - DO NOT REWRITE THIS FILE. It is complete.

2. READ toth/Networking/BinanceRESTClient.swift — this ALREADY has:
   - performWithRetry() with exponential backoff for 429/5xx/network errors
   - HTTP 418 IP ban handling (throws immediately, no retry)
   - placeOrder with maxRetries: 0 (POST = no retry)
   - parseRateLimitHeaders() reading X-MBX-USED-WEIGHT-1M
   - BinanceAPIError with .rateLimited, .ipBanned, .isRetryable
   - DO NOT REWRITE the retry logic. Only ADD what's missing.

3. READ toth/Utilities/RateLimiter.swift — this ALREADY has:
   - actor RateLimiter with token bucket and updateFromServer(usedWeight:)
   - DO NOT REWRITE. Only add preemptive throttling.

4. READ toth/App/AppState.swift — this ALREADY has:
   - webSocketConnected, lastWebSocketCandle published properties
   - bindWebSocket() subscribing to connectionStatusSubject and candleSubject
   - startPaperLoop() connecting WebSocket, stopPaperLoop() disconnecting
   - DO NOT REWRITE. Only add new properties for risk halt and download.

5. READ toth/App/DependencyContainer.swift — note the current wiring.

## TASK A: Fix WebSocket → SQLite persistence gap (~20 lines)

The WebSocket is fully implemented BUT nobody persists closed candles to SQLite. The candleSubject emits ALL candles (open and closed). The KlinePayload has field `x: Bool` (is closed) but it's not exposed outside BinanceWebSocketClient.

Options (pick one):
a) In BinanceWebSocketClient.handleMessage(): only publish candles where k.x == true (simplest)
b) Add a separate closedCandleSubject that only emits closed candles
c) Add an `isClosed` field to Candle model

The recommended approach is (a): only publish closed candles, since that's what the trading loop needs. Open candles change every second and would flood SQLite.

Then in TradingCoordinator, add a method to subscribe to the WebSocket and persist:
```swift
private var klineCancellable: AnyCancellable?

func subscribeToWebSocket(_ wsClient: BinanceWebSocketClient) {
    klineCancellable = wsClient.candleSubject
        .sink { [weak self] candle in
            guard let self else { return }
            Task {
                try? await self.store.upsertCandles([candle], timeframe: self.config.timeFrame)
            }
        }
}
```

Call this from AppState when starting the paper loop, or from DependencyContainer during init.

## TASK B: Add preemptive throttling & circuit breaker to RateLimiter (~30 lines)

The existing RateLimiter works but is missing:

1. Preemptive throttling — when Binance reports high weight usage via headers:
   ```swift
   // In RateLimiter actor, add:
   private var serverReportedWeight: Int = 0
   private let weightLimit: Int = 1200 // Binance spot limit

   func acquire(cost: Int = 1) async {
       refillIfNeeded()
       // ADD preemptive delay based on server-reported weight
       if serverReportedWeight > weightLimit * 80 / 100 {  // >80%
           try? await Task.sleep(nanoseconds: 500_000_000) // 500ms
       }
       if serverReportedWeight > weightLimit * 91 / 100 {  // >91%
           try? await Task.sleep(nanoseconds: 2_000_000_000) // 2s extra
       }
       // existing token wait loop...
   }
   ```

2. FIX: DependencyContainer creates RateLimiter with maxTokens=6000 but Binance spot weight limit is 1200/min. Change to:
   ```swift
   let rateLimiter = RateLimiter(maxTokens: 1200, refillIntervalSeconds: 60)
   ```

3. Add jitter to BinanceRESTClient retry delay (currently pure exponential, no jitter):
   ```swift
   let jitter = Double.random(in: 0...(Self.baseRetryDelay * 0.25))
   let delay = Self.baseRetryDelay * pow(2.0, Double(attempt)) + jitter
   ```

## TASK C: Runtime Circuit Breakers (NEW — ~150 lines total)

This is completely new. Create and wire everything.

### C.1: Create toth/Risk/RiskState.swift (new file, ~100 lines)

```swift
import Foundation

/// Tracks session-level risk metrics for circuit breaker enforcement.
/// Actor-isolated for safe cross-task access from TradingCoordinator.
actor RiskState {
    // Configuration (immutable after init)
    private let maxDailyLossPct: Decimal
    private let maxDrawdownPct: Decimal

    // Mutable state
    private(set) var dailyStartEquity: Decimal
    private(set) var peakEquity: Decimal
    private(set) var isHalted: Bool = false
    private(set) var haltReason: String?
    private(set) var haltedAt: Date?
    private var lastDailyResetDate: Date?

    init(maxDailyLossPct: Decimal, maxDrawdownPct: Decimal, initialEquity: Decimal) {
        self.maxDailyLossPct = maxDailyLossPct
        self.maxDrawdownPct = maxDrawdownPct
        self.dailyStartEquity = initialEquity
        self.peakEquity = initialEquity
    }

    /// Pre-flight check before each trading cycle.
    /// Returns true if trading is allowed, false if halted.
    func preflight(currentEquity: Decimal, referenceTime: Date) -> Bool {
        // Reset daily equity on UTC day change
        resetDailyIfNeeded(currentEquity: currentEquity, referenceTime: referenceTime)

        // Update peak
        if currentEquity > peakEquity { peakEquity = currentEquity }

        // Already halted?
        if isHalted { return false }

        // Check daily loss
        if dailyStartEquity > 0 {
            let dailyLossPct = (dailyStartEquity - currentEquity) / dailyStartEquity
            if dailyLossPct >= maxDailyLossPct {
                halt(reason: "Daily loss limit breached: \(nf(dailyLossPct * 100))% >= \(nf(maxDailyLossPct * 100))%")
                return false
            }
        }

        // Check max drawdown
        if peakEquity > 0 {
            let drawdownPct = (peakEquity - currentEquity) / peakEquity
            if drawdownPct >= maxDrawdownPct {
                halt(reason: "Max drawdown breached: \(nf(drawdownPct * 100))% >= \(nf(maxDrawdownPct * 100))%")
                return false
            }
        }

        return true
    }

    /// Call after each trade to update equity tracking.
    func postTradeUpdate(currentEquity: Decimal) {
        if currentEquity > peakEquity { peakEquity = currentEquity }
    }

    /// Manual reset by operator (requires explicit action).
    func resetHalt() {
        isHalted = false
        haltReason = nil
        haltedAt = nil
    }

    func currentDailyPnLPct(currentEquity: Decimal) -> Double {
        guard dailyStartEquity > 0 else { return 0 }
        let pct = (currentEquity - dailyStartEquity) / dailyStartEquity
        return NSDecimalNumber(decimal: pct * 100).doubleValue
    }

    func currentDrawdownPct(currentEquity: Decimal) -> Double {
        guard peakEquity > 0 else { return 0 }
        let dd = (peakEquity - currentEquity) / peakEquity
        return max(0, NSDecimalNumber(decimal: dd * 100).doubleValue)
    }

    // MARK: - Private

    private func halt(reason: String) {
        isHalted = true
        haltReason = reason
        haltedAt = Date()
        AppLogger.error("CIRCUIT BREAKER: \(reason)")
    }

    private func resetDailyIfNeeded(currentEquity: Decimal, referenceTime: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let today = calendar.startOfDay(for: referenceTime)

        if let lastReset = lastDailyResetDate, calendar.isDate(lastReset, inSameDayAs: referenceTime) {
            return // Already reset today
        }
        dailyStartEquity = currentEquity
        lastDailyResetDate = today
    }

    private func nf(_ value: Decimal) -> String {
        String(format: "%.2f", NSDecimalNumber(decimal: value).doubleValue)
    }
}
```

### C.2: Modify TradingCoordinator.swift (~30 lines)

Add riskState parameter to init:
```swift
private let riskState: RiskState?

init(
    config: AppConfig,
    marketClient: MarketDataClientProtocol,
    socialClient: SocialDataClientProtocol?,
    mlClient: MLInferenceClient,
    store: TradingStoreProtocol,
    paperEngine: PaperTradingEngine,
    featureEngineering: FeatureEngineering = FeatureEngineering(),
    portfolio: Portfolio? = nil,
    riskState: RiskState? = nil  // NEW — defaults nil for backward compat
) {
    // ... existing init code ...
    self.riskState = riskState
}
```

At the TOP of runOnce(), after the reentrancy guard, BEFORE social data fetch:
```swift
// Circuit breaker pre-flight check
if let riskState {
    let currentEquity = inMemoryPortfolio.equityUSDT
    let allowed = await riskState.preflight(currentEquity: currentEquity, referenceTime: now)
    if !allowed {
        let reason = await riskState.haltReason ?? "Risk limit breached"
        emit(.cycleFailed("CIRCUIT BREAKER: \(reason)"))
        return fallback
    }
}
```

After each trade in the Phase 2 loop (inside the `if let execution` block):
```swift
if let riskState {
    await riskState.postTradeUpdate(currentEquity: inMemoryPortfolio.equityUSDT)
}
```

### C.3: Modify DependencyContainer.swift (~5 lines)

Add riskState creation and pass to coordinator:
```swift
let riskState: RiskState  // ADD as property

// In init(), after paperEngine creation:
self.riskState = RiskState(
    maxDailyLossPct: config.maxDailyLossPct,
    maxDrawdownPct: config.maxDrawdownPct,
    initialEquity: config.startingCapitalUSDT
)

// In tradingCoordinator creation, add parameter:
self.tradingCoordinator = TradingCoordinator(
    config: config,
    marketClient: restClient,
    socialClient: lunarCrushClient,
    mlClient: mlClient,
    store: store,
    paperEngine: paperEngine,
    riskState: riskState  // ADD THIS
)
```

### C.4: Modify AppState.swift (~25 lines)

Add published properties:
```swift
@Published var isRiskHalted: Bool = false
@Published var haltReason: String?
@Published var dailyPnLPct: Double = 0
@Published var drawdownPct: Double = 0
```

Add resetCircuitBreaker():
```swift
func resetCircuitBreaker() {
    Task {
        await container.riskState.resetHalt()
        isRiskHalted = false
        haltReason = nil
    }
}
```

In bindCoordinatorEvents(), update the .cycleFailed handler:
```swift
case .cycleFailed(let message):
    self.lastErrorMessage = message
    if message.contains("CIRCUIT BREAKER") {
        self.isRiskHalted = true
        self.haltReason = message
    }
```

In .cycleCompleted handler, add:
```swift
Task {
    let equity = report.portfolio.equityUSDT
    self.dailyPnLPct = await self.container.riskState.currentDailyPnLPct(currentEquity: equity)
    self.drawdownPct = await self.container.riskState.currentDrawdownPct(currentEquity: equity)
    self.isRiskHalted = await self.container.riskState.isHalted
}
```

CRITICAL: In reloadCoordinatorAfterSettingsUpdate(), pass riskState:
```swift
tradingCoordinator = TradingCoordinator(
    config: container.config,
    marketClient: container.restClient,
    socialClient: lunarClient,
    mlClient: container.mlClient,
    store: container.store,
    paperEngine: container.paperEngine,
    portfolio: portfolio,
    riskState: container.riskState  // ADD THIS — currently missing
)
```

### C.5: Modify DashboardView.swift (~30 lines)

Add HALTED banner at top of main VStack:
```swift
if appState.isRiskHalted {
    TCard {
        HStack {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.title2)
            VStack(alignment: .leading) {
                Text("TRADING HALTED")
                    .font(.headline).foregroundStyle(.red)
                Text(appState.haltReason ?? "Risk limit breached")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Reset") { appState.resetCircuitBreaker() }
                .buttonStyle(.bordered).tint(.red)
        }
    }
}
```

Add Daily P&L and Drawdown KPITiles to the kpiStrip:
```swift
KPITile(label: "Daily P&L", value: String(format: "%+.2f%%", appState.dailyPnLPct),
        color: appState.dailyPnLPct >= 0 ? TothTheme.profit : TothTheme.loss)
KPITile(label: "Drawdown", value: String(format: "%.2f%%", appState.drawdownPct),
        color: appState.drawdownPct > 5 ? TothTheme.loss : TothTheme.warn)
```

### C.6: Modify StateExporter.swift

Add to the Engine DTO struct:
```swift
var isHalted: Bool
var haltReason: String?
var dailyPnLPct: Double
var drawdownPct: Double
```

Populate in export() from appState.

## TASK D: Historical Candle Download (NEW — ~200 lines total)

### D.1: Add fetchKlines to BinanceRESTClient.swift (~60 lines)

Add this method to the existing BinanceRESTClient class:
```swift
/// Downloads historical klines from Binance.
/// Response is array of arrays: [[openTime, open, high, low, close, volume, closeTime, ...], ...]
func fetchKlines(
    symbol: String,
    interval: String,
    limit: Int = 1000,
    startTime: Date? = nil,
    endTime: Date? = nil
) async throws -> [Candle] {
    let endpoint = "/api/v3/klines"
    var params = ["symbol=\(symbol)", "interval=\(interval)", "limit=\(min(limit, 1000))"]
    if let startTime {
        params.append("startTime=\(Int64(startTime.timeIntervalSince1970 * 1000))")
    }
    if let endTime {
        params.append("endTime=\(Int64(endTime.timeIntervalSince1970 * 1000))")
    }
    let query = params.joined(separator: "&")
    let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: false)

    // Weight: 2 for limit<=500, 5 for 501-1000
    let cost = limit > 500 ? 5 : 2
    let (data, _) = try await performWithRetry(request: request, rateLimitCost: cost)

    // Parse array-of-arrays response using JSONSerialization
    guard let arrays = try JSONSerialization.jsonObject(with: data) as? [[Any]] else {
        throw BinanceAPIError.invalidResponse
    }

    return arrays.compactMap { arr -> Candle? in
        guard arr.count >= 7,
              let openTimeMs = arr[0] as? Int64 ?? (arr[0] as? Double).map({ Int64($0) }),
              let openStr = arr[1] as? String, let openVal = Double(openStr),
              let highStr = arr[2] as? String, let highVal = Double(highStr),
              let lowStr = arr[3] as? String, let lowVal = Double(lowStr),
              let closeStr = arr[4] as? String, let closeVal = Double(closeStr),
              let volStr = arr[5] as? String, let volVal = Double(volStr),
              let closeTimeMs = arr[6] as? Int64 ?? (arr[6] as? Double).map({ Int64($0) })
        else { return nil }

        return Candle(
            symbol: symbol,
            openTime: Date(timeIntervalSince1970: Double(openTimeMs) / 1000.0),
            closeTime: Date(timeIntervalSince1970: Double(closeTimeMs) / 1000.0),
            open: openVal, high: highVal, low: lowVal, close: closeVal, volume: volVal
        )
    }
}
```

### D.2: Create toth/App/DataDownloadManager.swift (new file, ~90 lines)

```swift
import Foundation
import Combine

struct SymbolDownloadProgress: Identifiable {
    let id: String  // symbol
    var status: Status
    var progress: Double // 0.0 to 1.0
    var candlesDownloaded: Int

    enum Status: String {
        case pending, downloading, completed, failed
    }
}

@MainActor
final class DataDownloadManager: ObservableObject {
    @Published var isDownloading = false
    @Published var progress: [SymbolDownloadProgress] = []
    @Published var lastError: String?

    private let restClient: BinanceRESTClient
    private let store: SQLiteStore
    private var downloadTask: Task<Void, Never>?

    init(restClient: BinanceRESTClient, store: SQLiteStore) {
        self.restClient = restClient
        self.store = store
    }

    func downloadHistory(symbols: [String], interval: String, days: Int) {
        guard !isDownloading else { return }
        isDownloading = true
        lastError = nil
        progress = symbols.map { SymbolDownloadProgress(id: $0, status: .pending, progress: 0, candlesDownloaded: 0) }

        downloadTask = Task {
            for i in symbols.indices {
                guard !Task.isCancelled else { break }
                progress[i].status = .downloading

                do {
                    let now = Date()
                    let start = now.addingTimeInterval(-Double(days) * 86400)
                    var cursor = start
                    var totalCandles = 0
                    let totalExpected = days * (interval == "1h" ? 24 : 1) // rough estimate

                    while cursor < now, !Task.isCancelled {
                        let batch = try await restClient.fetchKlines(
                            symbol: symbols[i],
                            interval: interval,
                            limit: 1000,
                            startTime: cursor,
                            endTime: now
                        )

                        guard !batch.isEmpty else { break }

                        try await store.upsertCandles(batch, timeframe: interval)
                        totalCandles += batch.count

                        // Advance cursor past last candle
                        if let lastCandle = batch.last {
                            cursor = lastCandle.closeTime.addingTimeInterval(0.001)
                        } else {
                            break
                        }

                        progress[i].candlesDownloaded = totalCandles
                        progress[i].progress = min(1.0, Double(totalCandles) / Double(max(1, totalExpected)))

                        // Rate limiting courtesy delay
                        try? await Task.sleep(nanoseconds: 200_000_000) // 200ms
                    }

                    progress[i].status = .completed
                    progress[i].progress = 1.0
                } catch {
                    progress[i].status = .failed
                    lastError = "\(symbols[i]): \(error.localizedDescription)"
                    AppLogger.error("Download failed for \(symbols[i]): \(error.localizedDescription)")
                }
            }
            isDownloading = false
        }
    }

    func cancel() {
        downloadTask?.cancel()
        isDownloading = false
    }
}
```

### D.3: Wire into DependencyContainer.swift

Add property and initialization:
```swift
let downloadManager: DataDownloadManager

// In init(), after store creation:
self.downloadManager = DataDownloadManager(restClient: restClient, store: store)
```

### D.4: Wire into AppState.swift

Add computed accessor:
```swift
var downloadManager: DataDownloadManager { container.downloadManager }
```

### D.5: Modify DashboardView.swift (~30 lines)

Add "Download History" button and progress display in the engine controls area:
```swift
// Near the Run Once / Start/Stop buttons:
Button {
    appState.downloadManager.downloadHistory(
        symbols: appState.container.config.tradingSymbols,
        interval: appState.container.config.timeFrame,
        days: 90
    )
} label: {
    Label("Download 90d History", systemImage: "arrow.down.circle")
}
.disabled(appState.downloadManager.isDownloading || appState.coordinatorState == .running)

if appState.downloadManager.isDownloading {
    TCard {
        VStack(alignment: .leading, spacing: 8) {
            Text("Downloading History").font(.headline)
            ForEach(appState.downloadManager.progress) { item in
                HStack {
                    Text(item.id).font(.caption).frame(width: 80, alignment: .leading)
                    ProgressView(value: item.progress)
                    Text(item.status.rawValue).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}
```

### D.6: Modify BacktestView.swift

Replace sampleCandles() usage:
- Add @State var selectedSymbol: String (default config.tradingSymbols.first ?? "BTCUSDT")
- Add symbol Picker
- Load candles from SQLiteStore: try await appState.container.store.loadCandles(symbol:timeframe:limit:)
- If insufficient candles (<35): show "No data — download from Dashboard first"
- Keep sampleCandles() as "Demo Data" fallback with visible label

## VERIFICATION CHECKLIST

After ALL tasks:
1. `swift build` — zero errors, zero warnings
2. Verify new file RiskState.swift compiles and is accessible
3. Verify new file DataDownloadManager.swift compiles and is accessible
4. Verify DependencyContainer wires: riskState, downloadManager
5. Verify AppState publishes: isRiskHalted, haltReason, dailyPnLPct, drawdownPct
6. Verify reloadCoordinatorAfterSettingsUpdate passes riskState
7. Verify BinanceWebSocketClient only publishes closed candles (k.x == true)
8. Verify TradingCoordinator has circuit breaker pre-flight at top of runOnce()
9. Verify DashboardView shows HALTED banner, Daily P&L, Drawdown, Download button
10. Run `grep -r "TODO\|FIXME\|HACK\|STUB" toth/` — report remaining stubs

## FINAL OUTPUT (REQUIRED)

Provide:
1. Complete list of every file created or modified
2. For each file: exact changes made
3. Any compilation errors and how resolved
4. Design decisions not specified in this prompt
5. Any concerns or risks
6. `swift build` final output
7. What the NEXT prompt should address (your recommendation)
```
