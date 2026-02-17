# Toth Trading Terminal — Master Implementation Prompt

> **Instrucciones**: Copia todo el contenido debajo de la línea y pégalo en Claude Code.
> Ejecuta con: `claude --dangerously-skip-permissions`

---

```
You are building the Toth Trading Terminal — a macOS native SwiftUI app for algorithmic crypto trading on Binance (Spot + Futures). The app exists but has critical gaps. Your job is to complete it production-ready.

## PHASE 0: DEEP RESEARCH (do this FIRST, before writing ANY code)

Read and understand the ENTIRE codebase. Do not skip any file. Build a mental model before touching anything.

### Step 0.1 — Read all documentation
Read these files completely:
- docs/ARCHITECTURE.md
- docs/MVP_V1_SCOPE.md
- docs/RESEARCH_BASE.md
- docs/ROADMAP_ISSUES.md
- README.md

### Step 0.2 — Read all Swift source files
Read every .swift file in toth/. Pay special attention to:
- Config/AppConfig.swift (all config parameters, defaults, validation)
- App/DependencyContainer.swift (how everything is wired)
- App/AppState.swift (state management, publishers, loop control)
- App/StateExporter.swift (JSON export to web dashboard)
- Trading/TradingCoordinator.swift (the core trading loop: parallel analysis → sequential execution)
- Trading/PaperTradingEngine.swift (slippage + fee simulation)
- Trading/BacktestEngine.swift (HybridSignalStrategy, metrics calculation)
- Trading/ExecutionGate.swift (cost-aware trade gating)
- Risk/RiskManager.swift (risk limits defined but NOT all enforced)
- Portfolio/PortfolioOptimizer.swift (STUBS — both return equal weights)
- Networking/BinanceRESTClient.swift (HMAC signing, no retry logic)
- Networking/BinanceWebSocketClient.swift (STUB — connects but discards all messages)
- Networking/LunarCrushClient.swift (social data with parallel fetch)
- Features/FeatureEngineering.swift (6 features via Accelerate/vDSP)
- Utilities/TechnicalIndicators.swift (vectorized RSI, EMA, MACD, volatility)
- Storage/SQLiteStore.swift (actor-based, WAL mode, statement caching)
- ML/MLInferenceClient.swift (protocol + CoreML stub + PythonServiceClient)
- UI/ContentView.swift (NavigationSplitView with sidebar)
- UI/DashboardView.swift (KPI tiles, engine controls, decisions)
- UI/BacktestView.swift (equity curve, trades table, uses SYNTHETIC data)
- UI/SettingsView.swift (API keys, paper trading toggle)
- Models: Candle.swift, Portfolio.swift, SocialSignal.swift

### Step 0.3 — Read web/server files
- toth-server.py (Python HTTP server, port 8420, serves /api/state)
- toth-web-preview.html (web dashboard reading ~/.toth-state.json)

### Step 0.4 — Research Binance APIs
Search the web for current Binance API documentation:
- Spot REST API: GET /api/v3/klines (historical candles), rate limits, weight system
- Spot WebSocket: wss://stream.binance.com:9443/ws/{stream}, kline payload format, combined streams
- Futures USDT-M REST API: https://fapi.binance.com endpoints, position risk, mark price, funding rates
- Testnet URLs: testnet.binance.vision (spot), testnet.binancefuture.com (futures)
- Rate limit headers: X-MBX-USED-WEIGHT-1M, X-MBX-ORDER-COUNT-1M
- HTTP 429 (rate limit) and 418 (IP ban) handling, Retry-After header

### Step 0.5 — Identify all gaps
After reading everything, confirm you've found these gaps (add any others you discover):

CRITICAL:
1. BinanceWebSocketClient.swift is a BARE STUB (connects, discards messages, no parsing)
2. BinanceRESTClient.swift has NO retry/backoff (429/418 will crash the app or get IP banned)
3. RiskManager.swift defines maxDailyLossPct=0.02 and maxDrawdownPct=0.10 but NEVER enforces them
4. No historical candle download (BacktestView uses synthetic sampleCandles())
5. stopLossPct and takeProfitPct are defined in AppConfig but NEVER used in trading loop

HIGH:
6. Both PortfolioOptimizers are stubs (equal weight)
7. No ML model exists (CoreML returns .hold, PythonServiceClient calls localhost:8000 with no server)
8. No walk-forward validation or CSCV overfitting detection
9. No regime detection (trend/range/high-vol)
10. No structured logging or audit trail
11. Positions and Orders sidebar items show placeholder Text()
12. Risk and Model sidebar items show placeholder Text()

EXPANSION:
13. No Binance Futures support
14. Web dashboard is basic (no positions, orders, risk, SSE)
15. No notification system (Telegram/Discord)

## PHASE 1: MVP HARDENING (implement in this order)

### 1.1 — WebSocket Kline Streaming
File: toth/Networking/BinanceWebSocketClient.swift

The current implementation:
```swift
private func receive() {
    task?.receive { [weak self] result in
        switch result {
        case .success:
            self?.receive()  // ← DOES NOTHING with the message
        case .failure(let error):
            AppLogger.warn("WebSocket receive error: \(error.localizedDescription)")
        }
    }
}
```

Implement:
- Define BinanceKlineEvent Codable struct matching Binance kline WS payload (nested "k" object with s, i, t, T, o, h, l, c, v, x fields)
- Add Combine PassthroughSubject<BinanceKlineEvent, Never> as public publisher
- In receive(): decode .string/.data messages → parse JSON → publish on subject → recurse
- Exponential backoff reconnection: 1s, 2s, 4s, 8s... max 60s. Reset on successful message
- Add subscribeMultipleStreams(symbols:) using /stream?streams=sym1@kline_1h/sym2@kline_1h format
- In TradingCoordinator: subscribe to publisher, on closed candles (x==true) persist via store.upsertCandles()
- Lifecycle in AppState: connect on start, disconnect on stop
- Keep testnet/mainnet URL switching from config.environment
- All @Sendable safe, use URLSessionWebSocketTask (no third-party deps)

### 1.2 — REST Client Retry/Backoff
File: toth/Networking/BinanceRESTClient.swift

The current implementation has zero retry logic. Add:
- RetryPolicy struct: maxRetries=3, baseDelayMs=500, maxDelayMs=30000, jitterFactor=0.1
- Wrap all HTTP calls: on 429 read Retry-After header and wait; on 418 halt ALL trading via coordinator event; on 5xx retry with exponential backoff + jitter; on other 4xx fail immediately
- Parse rate limit headers after every call: X-MBX-USED-WEIGHT-1M, X-MBX-ORDER-COUNT-1M
- Update RateLimiter to preemptively throttle at 80% of weight limit (960/1200)
- Circuit breaker: 3 consecutive 429s in 5min → pause ALL requests 60s
- delay = min(baseDelay * 2^attempt + random(0, baseDelay*jitter), maxDelay)

### 1.3 — Runtime Circuit Breakers
Files: toth/Risk/RiskManager.swift, toth/Trading/TradingCoordinator.swift

RiskLimits has maxDailyLossPct=0.02 and maxDrawdownPct=0.10 but validateOrder() only checks price, notional, and position size. Fix:
- Create RiskState actor: dailyStartEquity, peakEquity, dailyPnL, isHalted, haltReason, haltedAt
- Pre-flight in runOnce() BEFORE analysis: check daily loss = (dailyStart - current) / dailyStart > 0.02 → halt; check drawdown = (peak - current) / peak > 0.10 → halt
- Post-trade in executeAnalysis(): update equity, check thresholds, halt mid-cycle if breached
- Add checkAccountLevelRisk(portfolio:riskState:limits:) → RiskCheckResult enum
- Manual reset: resetCircuitBreaker() in AppState, show "HALTED" badge in Dashboard
- Daily equity reset on first UTC-day cycle
- Persist dailyStartEquity in SQLite to survive restarts
- Export halt state in StateExporter for web dashboard

### 1.4 — Historical Candle Download
Files: toth/Networking/BinanceRESTClient.swift, toth/Storage/SQLiteStore.swift

Currently there is NO way to get historical data. BacktestView uses sampleCandles() — fake sine wave data. Add:
- fetchKlines(symbol:interval:limit:startTime:endTime:) → [Candle] — GET /api/v3/klines, parse array-of-arrays, handle pagination for >1000 candles
- downloadFullHistory(symbol:interval:days:) — batch 1000-candle chunks, persist each batch to SQLite immediately, progress callback
- DataDownloadManager: sequential per-symbol (avoid rate limits), event emitter (.started/.progress/.completed/.failed)
- In AppState: downloadProgress dict, isDownloading flag, startHistoricalDownload(days:)
- In DashboardView: "Download History" button, progress bars per symbol, default 90 days of 1h candles
- Replace sampleCandles() in BacktestView with SQLite-loaded real candles (keep synthetic as fallback)
- 200ms delay between batch requests for rate limiting

### 1.5 — Stop-Loss and Take-Profit
Files: toth/Trading/TradingCoordinator.swift, toth/Trading/PaperTradingEngine.swift

AppConfig defines stopLossPct=0.02 and takeProfitPct=0.04. RiskManager has stopLossPrice() and takeProfitPrice() methods. But NOTHING uses them. Fix:
- In runOnce(), BEFORE new signal analysis: iterate all open positions
  - Fetch current price, compute SL = avgPrice * (1 - stopLossPct), TP = avgPrice * (1 + takeProfitPct)
  - If price <= SL → generate exit sell order (stop loss)
  - If price >= TP → generate exit sell order (take profit)
- Add trailing stop: track highWaterMark per position, exit if price drops trailingStopPct (0.03) from peak
- PaperTradingEngine.executeExit(symbol:exitType:portfolio:currentPrice:) — close full position
- Extend Position model: highWaterMark, stopLossPrice, takeProfitPrice (computed at open)
- Show SL/TP levels in Positions view, exits in decisions with "SL"/"TP" badges
- Wire through same audit/persistence path as entry trades

### 1.6 — PositionsView and OrdersView
Files: NEW toth/UI/PositionsView.swift, NEW toth/UI/OrdersView.swift, toth/ContentView.swift

ContentView sidebar has "Positions" and "Orders" items that show placeholder Text(). Build:
- PositionsView: table with Symbol, Qty, Avg Price, Current Price, P&L, P&L %, Weight. Green/red P&L coloring. Total row. Show SL/TP levels if implemented. Use TCard/TBadge/TStatRow from DashboardView.
- OrdersView: table with Time (relative), Symbol, Side (TBadge green/red), Type, Qty, Price, Status (TBadge), Fee. Newest first. Pagination after 50 rows.
- Add priceCache: [String: Double] to AppState, updated each cycle
- Replace Text("Positions") and Text("Orders") in ContentView
- Add #Preview macros with AppState.preview data
- Update StateExporter with position P&L data

### 1.7 — Backtest with Real Data + Walk-Forward
File: toth/Trading/BacktestEngine.swift, toth/UI/BacktestView.swift

BacktestView feeds sampleCandles() to the engine. Fix and enhance:
- Load candles from SQLiteStore instead of sampleCandles(). Add symbol picker and date range
- Walk-forward: splitWalkForward(candles:trainRatio:0.7:windows:5) → [(train, test)]
- runWalkForward(): per-window metrics + aggregate (mean, std across windows)
- CSCV: split into S=10 subsamples, for each combo of S/2 in-sample, optimize params, evaluate OOS
- PBO = fraction where OOS Sharpe < 0. PBO > 0.5 = likely overfit
- UI: walk-forward metrics table, PBO score with color (green <0.3, amber 0.3-0.5, red >0.5)
- Strategy param ranges: EMA periods, RSI thresholds, vol thresholds
- Keep deterministic seeding

## PHASE 2: STRATEGY & DATA MATURITY

### 2.1 — Python ML Training Pipeline
Create NEW directory: toth-ml/

Structure:
toth-ml/
├── pyproject.toml (Python 3.11+, fastapi, uvicorn, xgboost, lightgbm, pandas, numpy, sklearn, sqlalchemy)
├── toth_ml/
│   ├── config.py, features.py, labeling.py, training.py, server.py, evaluate.py
├── scripts/train.sh, export_candles.py
└── models/ (gitignored)

Key requirements:
- features.py MUST match Swift FeatureEngineering exactly: return, volatility, RSI-14 (Wilder), MACD-12/26, socialLag1, socialLag3
- labeling.py: triple barrier (tp=0.04, sl=0.02, max_bars=24) → 3 classes (buy/sell/hold)
- training.py: XGBoost (max_depth=4, n_estimators=200, lr=0.05, min_child_weight=10), class weights, save to models/xgb_model.json
- server.py: FastAPI on port 8000, POST /predict {features:[]} → {signal, confidence}, GET /health
- export_candles.py: read ~/.toth/toth.sqlite, export candles + social to parquet
- Verify feature numerical equivalence with Swift on same test data

### 2.2 — Real Portfolio Optimizers
File: toth/Portfolio/PortfolioOptimizer.swift

Both optimizers return equal weights. Implement:
- MeanVarianceOptimizer: covariance matrix via vDSP, expected returns, min-variance weights via LAPACK (dgetrf_ + dgetri_), long-only constraint (w >= 0), maxPositionPct cap, normalize to sum 1. Fallback to equal weight on singular matrix
- RiskParityOptimizer: iterative equal risk contribution — MRC = (Σw)_i / sqrt(wΣw), target RC = 1/n * total_risk, update w_new = w * (target/actual), normalize, converge (max 100 iter, tol 1e-8)
- Wire into TradingCoordinator: targetNotional = equity * weight_i instead of flat perTradeRiskPct
- Add OptimizerType enum to AppConfig (.equalWeight/.meanVariance/.riskParity), default .equalWeight

### 2.3 — Regime Detection
File: NEW toth/Features/RegimeDetector.swift

- MarketRegime enum: .trending(.up/.down), .ranging, .highVolatility, .lowVolatility
- ADX-14 computation: +DI, -DI from True Range/+DM/-DM, Wilder smooth, ADX = smoothed DX. ADX>25 = trending (direction from DI comparison), ADX<20 = ranging
- Volatility regime: percentile rank of current vol vs 90-day trailing. >80th = high, <20th = low
- Composite RegimeState: .regime, .adx, .volPercentile, .confidence
- TradingCoordinator integration: trending → boost momentum 1.5x; ranging → reduce momentum 0.5x; high vol → increase cost buffer
- HybridSignalStrategy: trending prefers EMA crossover, ranging prefers RSI reversal, high vol raises threshold
- detectSeries(candles:) for bulk backtest. Export to StateExporter

### 2.4 — Structured Logging and Audit Trail
File: NEW toth/Utilities/AuditLogger.swift

- Actor writing JSON-Lines to ~/.toth/audit.jsonl: {timestamp, level, category, message, metadata}
- Categories: trade, risk, signal, system, error
- Log types: TradeAuditEntry, SignalAuditEntry, RiskAuditEntry, CycleAuditEntry
- Wire into TradingCoordinator: log every cycle, every signal, every trade, every risk event
- Dual-write: AppLogger .warn/.error also go to AuditLogger
- Daily rotation, 30-day retention
- AuditView in sidebar: table with filtering, search, expandable JSON, export to CSV
- Last 20 entries in StateExporter for web

### 2.5 — RiskView and ModelView
Files: NEW toth/UI/RiskView.swift, NEW toth/UI/ModelView.swift

- RiskView: circuit breaker status card, risk parameters table, exposure pie/bar chart, VaR/CVaR/Sharpe metrics
- ModelView: service connection status (ping /health), recent predictions table (20), feature importances bar chart
- Follow TCard/TBadge/TStatRow patterns. Wire into ContentView. #Preview macros. Export to StateExporter

## PHASE 3: V1 OPERATIONS

### 3.1 — Binance Futures USDT-M
File: NEW toth/Networking/BinanceFuturesClient.swift, NEW toth/Risk/FuturesRiskManager.swift

- BinanceFuturesClient implementing MarketDataClientProtocol: fetchFuturesTicker, fetchMarkPrice, placeOrder (with leverage), setLeverage, fetchPositionRisk, fetchAccountBalance, fetchFundingRate
- Testnet: testnet.binancefuture.com. Mainnet: fapi.binance.com
- FuturesPosition model: symbol, side (LONG/SHORT), qty, entryPrice, markPrice, unrealizedPnl, leverage, liquidationPrice, marginType
- AppConfig: MarketType enum (.spot/.futuresUSDTM), defaultLeverage=1, maxLeverage=5, marginType="ISOLATED"
- FuturesPaperEngine: margin tracking, liquidation simulation, funding rate every 8h, mark vs last price
- SettingsView: futures toggle (only in Paper mode), leverage selector, risk warning
- DependencyContainer: wire futures or spot based on config.marketType

### 3.2 — Web Dashboard Enhancements
Files: toth-server.py, toth-web-preview.html, toth/App/StateExporter.swift

- SSE in toth-server.py: GET /api/stream, watch state file for changes, push on change, keepalive 15s
- New tabs: Positions (P&L table), Orders (history), Backtest (Chart.js equity curve), Risk (circuit breaker + params), Audit (log entries)
- Sparkline mini-charts in KPIs, regime indicator, connection status dot, dark mode toggle
- StateExporter: positions with P&L, order history (100), risk metrics, audit (50), regime state
- Single HTML file, vanilla JS, Chart.js via CDN

### 3.3 — Telegram & Discord Notifications
File: NEW toth/Notifications/NotificationManager.swift

- NotificationChannel protocol: send(NotificationMessage) async throws
- TelegramChannel: POST /bot{token}/sendMessage, MarkdownV2, rate limit 30/s
- DiscordChannel: POST webhook, embeds with color coding (green/red/amber)
- macOS UNUserNotificationCenter for critical alerts
- Triggers: trade executed, circuit breaker, daily summary, errors
- SettingsView: Telegram (bot token + chat ID), Discord (webhook URL), test buttons, trigger checkboxes
- Keychain storage for tokens. Wire into TradingCoordinator post-cycle

## EXECUTION RULES

1. Implement STRICTLY in the order listed (1.1 → 1.2 → ... → 3.3)
2. After each sub-task: run `swift build` to verify compilation. Fix all errors before moving on
3. Follow existing code patterns exactly: use TCard/TBadge/TStatRow for UI, actor isolation for storage, Combine for reactive state, protocol-first architecture
4. Keep all existing functionality working — do NOT break what already works
5. Use Apple Accelerate/vDSP for any new vector math
6. No third-party Swift dependencies (URLSession only, no Alamofire/etc)
7. Python deps are OK for toth-ml/ only
8. Every new file needs proper import statements and access control
9. Commit after each sub-task with descriptive message
10. If a sub-task depends on web research (e.g., Binance API format), search first, then implement

## VERIFICATION

After ALL phases complete:
1. `swift build` — must compile with zero errors and zero warnings
2. Run the app in Xcode preview — Dashboard, Positions, Orders, Backtest, Risk, Model, Audit, Settings all render
3. Start toth-server.py — web dashboard loads at localhost:8420
4. Verify StateExporter output includes all new data fields
5. Run any unit tests that exist
```
