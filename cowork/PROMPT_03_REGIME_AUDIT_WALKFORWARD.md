# PROMPT 03 — Regime Detection + Structured Audit Logger + Walk-Forward Validation

> Ejecutar con: `claude --dangerously-skip-permissions`

---

```
# TOTH — EXECUTE PROMPT 03: Regime Detection, Audit Logger, Walk-Forward Validation

This is a continuation of the Toth Trading Terminal. Prompts 01-02 are complete:
- WebSocket streaming, REST retry/backoff, circuit breakers, historical download
- Bug fixes (market equity, sticky circuit breakers, deterministic backtest)
- SL/TP exit logic (Phase 0 in TradingCoordinator)
- Dashboard polish (HALTED banner, Daily P&L, Live DD, SL/TP badges)
- BUILD SUCCEEDED, 12/12 tests pass, 0 stubs

## STEP 0: READ CURRENT STATE (mandatory — DO NOT SKIP)

Before making ANY changes, read these files to understand exactly what exists:

### Core Trading Loop
- toth/Trading/TradingCoordinator.swift (625 lines — Phase 0 SL/TP, Phase 1 parallel analysis, Phase 2 sequential execution)
- toth/Trading/BacktestEngine.swift (199 lines — HybridSignalStrategy with precomputeSignals, deterministic backtests)

### Indicators & Features
- toth/Utilities/TechnicalIndicators.swift (222 lines — vectorized EMA, RSI, MACD, volatility, returns, maxDrawdown via Accelerate/vDSP)
- toth/Features/FeatureEngineering.swift (6 features: return, volatility, RSI-14, MACD, socialLag1, socialLag3)

### ML & Strategy
- toth/ML/MLInferenceClient.swift (CoreMLInferenceClient is a STUB returning .hold; PythonServiceClient makes real HTTP POST)
- toth/Domain/Models/MLSignal.swift (enum: buy, sell, hold)
- toth/Domain/Models/TradeSignal.swift (enum: buy, sell, hold)

### Risk & Portfolio
- toth/Risk/RiskState.swift (actor, sticky circuit breakers, snapshot(), reset())
- toth/Risk/RiskManager.swift (order validation, position sizing)
- toth/Portfolio/PortfolioOptimizer.swift (MeanVarianceOptimizer + RiskParityOptimizer — BOTH return equal weights, ignore returns parameter)

### Logging
- toth/Utilities/AppLogger.swift (15 lines — just print("[INFO/WARN/ERROR] message"), no timestamps, no persistence)

### Config & State
- toth/Config/AppConfig.swift (backtestSeed=42, riskFreeRateAnnual=0.0, loopIntervalSeconds=3600)
- toth/App/AppState.swift (all published properties, bindCoordinatorEvents)
- toth/App/DependencyContainer.swift (wiring)

### Models
- toth/Domain/Models/Candle.swift (symbol, openTime, closeTime, open, high, low, close, volume)
- toth/Domain/Models/Trade.swift
- toth/Domain/Models/Portfolio.swift (marketEquity(prices:), equityUSDT)

---

## TASK 1: REGIME DETECTION (~120 lines, 2 new files)

### WHAT THIS IS:
Market regime detection classifies the current market environment so the strategy can adapt its behavior. In an uptrend, momentum signals are more reliable. In a sideways/range market, mean-reversion works better. In high-volatility regimes, position sizes should shrink and edge requirements increase.

### 1.1: Add ADX + ATR to TechnicalIndicators.swift

ADX (Average Directional Index) measures trend strength. ATR (Average True Range) measures volatility. Both are REQUIRED for regime classification. Add to TechnicalIndicators.swift:

```swift
// MARK: - ATR (Average True Range)

/// True Range series: max(high-low, |high-prevClose|, |low-prevClose|).
/// Returns array of length highs.count. First element uses high-low only.
static func trueRangeSeries(highs: [Double], lows: [Double], closes: [Double]) -> [Double] {
    let n = highs.count
    guard n > 0, lows.count == n, closes.count == n else { return [] }
    var tr = [Double](repeating: 0, count: n)
    tr[0] = highs[0] - lows[0]
    for i in 1..<n {
        let hl = highs[i] - lows[i]
        let hc = abs(highs[i] - closes[i - 1])
        let lc = abs(lows[i] - closes[i - 1])
        tr[i] = max(hl, max(hc, lc))
    }
    return tr
}

/// ATR series: Wilder's smoothing of True Range.
/// Returns array of length n. First `period` values use simple average.
static func atrSeries(highs: [Double], lows: [Double], closes: [Double], period: Int = 14) -> [Double] {
    let tr = trueRangeSeries(highs: highs, lows: lows, closes: closes)
    guard tr.count >= period, period > 0 else { return [Double](repeating: 0, count: tr.count) }
    var atr = [Double](repeating: 0, count: tr.count)
    // Simple average for first window
    var sum = 0.0
    for i in 0..<period { sum += tr[i] }
    atr[period - 1] = sum / Double(period)
    // Wilder's smoothing
    for i in period..<tr.count {
        atr[i] = (atr[i - 1] * Double(period - 1) + tr[i]) / Double(period)
    }
    return atr
}

// MARK: - ADX (Average Directional Index)

/// Computes ADX series. Returns array of length n (early values are 0).
/// ADX > 25 = trending, ADX < 20 = ranging, 20-25 = transitioning.
static func adxSeries(highs: [Double], lows: [Double], closes: [Double], period: Int = 14) -> [Double] {
    let n = highs.count
    guard n > period * 2, lows.count == n, closes.count == n else {
        return [Double](repeating: 0, count: n)
    }

    // Step 1: Directional Movement
    var plusDM = [Double](repeating: 0, count: n)
    var minusDM = [Double](repeating: 0, count: n)
    for i in 1..<n {
        let upMove = highs[i] - highs[i - 1]
        let downMove = lows[i - 1] - lows[i]
        plusDM[i] = (upMove > downMove && upMove > 0) ? upMove : 0
        minusDM[i] = (downMove > upMove && downMove > 0) ? downMove : 0
    }

    // Step 2: Smooth DM and ATR using Wilder's method
    let atr = atrSeries(highs: highs, lows: lows, closes: closes, period: period)
    let smoothPlusDM = wilderSmooth(plusDM, period: period)
    let smoothMinusDM = wilderSmooth(minusDM, period: period)

    // Step 3: Directional Indicators (+DI, -DI) and DX
    var dx = [Double](repeating: 0, count: n)
    for i in (period - 1)..<n {
        guard atr[i] > 0 else { continue }
        let pdi = (smoothPlusDM[i] / atr[i]) * 100
        let mdi = (smoothMinusDM[i] / atr[i]) * 100
        let diSum = pdi + mdi
        dx[i] = diSum > 0 ? (abs(pdi - mdi) / diSum) * 100 : 0
    }

    // Step 4: ADX = Wilder's smoothing of DX
    return wilderSmooth(dx, period: period)
}

/// Wilder's smoothing helper (used by ADX and ATR).
private static func wilderSmooth(_ values: [Double], period: Int) -> [Double] {
    guard values.count >= period, period > 0 else { return values }
    var smoothed = [Double](repeating: 0, count: values.count)
    var sum = 0.0
    for i in 0..<period { sum += values[i] }
    smoothed[period - 1] = sum / Double(period)
    for i in period..<values.count {
        smoothed[i] = (smoothed[i - 1] * Double(period - 1) + values[i]) / Double(period)
    }
    return smoothed
}
```

### 1.2: Create MarketRegime model

Create file: `toth/Domain/Models/MarketRegime.swift`

```swift
import Foundation

/// Market regime classification based on ADX and ATR.
enum MarketRegime: String, Sendable, Hashable, Codable {
    case uptrend       // ADX > 25, +DI > -DI
    case downtrend     // ADX > 25, -DI > +DI
    case ranging       // ADX < 20
    case highVolatility // ATR > 2x rolling median ATR
    case transitioning  // ADX 20-25

    /// Human-readable description for UI and logging.
    var displayName: String {
        switch self {
        case .uptrend: return "Uptrend"
        case .downtrend: return "Downtrend"
        case .ranging: return "Range-Bound"
        case .highVolatility: return "High Volatility"
        case .transitioning: return "Transitioning"
        }
    }

    /// Whether momentum signals are preferred in this regime.
    var favorsMomentum: Bool {
        self == .uptrend || self == .downtrend
    }
}
```

### 1.3: Create RegimeDetector

Create file: `toth/Features/RegimeDetector.swift`

```swift
import Foundation

struct RegimeDetector {
    let adxPeriod: Int
    let atrPeriod: Int
    let atrMedianLookback: Int
    let highVolMultiplier: Double

    init(
        adxPeriod: Int = 14,
        atrPeriod: Int = 14,
        atrMedianLookback: Int = 50,
        highVolMultiplier: Double = 2.0
    ) {
        self.adxPeriod = adxPeriod
        self.atrPeriod = atrPeriod
        self.atrMedianLookback = atrMedianLookback
        self.highVolMultiplier = highVolMultiplier
    }

    /// Classify current market regime from candle history.
    /// Requires at least adxPeriod * 2 + atrMedianLookback candles.
    func classify(candles: [Candle]) -> MarketRegime {
        let highs = candles.map(\.high)
        let lows = candles.map(\.low)
        let closes = candles.map(\.close)

        guard candles.count > adxPeriod * 2 else { return .ranging }

        // ADX for trend strength
        let adxValues = TechnicalIndicators.adxSeries(highs: highs, lows: lows, closes: closes, period: adxPeriod)
        guard let currentADX = adxValues.last, currentADX > 0 else { return .ranging }

        // ATR for volatility regime
        let atrValues = TechnicalIndicators.atrSeries(highs: highs, lows: lows, closes: closes, period: atrPeriod)
        guard let currentATR = atrValues.last else { return .ranging }

        // Check high volatility first (overrides trend classification)
        let atrWindow = Array(atrValues.suffix(atrMedianLookback)).filter { $0 > 0 }
        if atrWindow.count >= 10 {
            let sorted = atrWindow.sorted()
            let medianATR = sorted[sorted.count / 2]
            if currentATR > medianATR * highVolMultiplier {
                return .highVolatility
            }
        }

        // Trend classification by ADX level
        if currentADX < 20 {
            return .ranging
        } else if currentADX < 25 {
            return .transitioning
        }

        // ADX > 25: determine direction from +DI vs -DI
        // Use EMA crossover as proxy for direction (faster than recomputing DIs)
        let fastEMA = TechnicalIndicators.emaSeries(closes, period: 12)
        let slowEMA = TechnicalIndicators.emaSeries(closes, period: 26)
        guard let fast = fastEMA.last, let slow = slowEMA.last else { return .transitioning }

        return fast > slow ? .uptrend : .downtrend
    }

    /// Compute regime for EACH candle in the series (for backtest use).
    /// Returns array of same length as candles.
    func classifySeries(candles: [Candle]) -> [MarketRegime] {
        let minRequired = adxPeriod * 2 + 1
        guard candles.count >= minRequired else {
            return [MarketRegime](repeating: .ranging, count: candles.count)
        }

        var regimes = [MarketRegime](repeating: .ranging, count: candles.count)
        // Start classifying once we have enough history
        for i in minRequired..<candles.count {
            let window = Array(candles[0...i])
            regimes[i] = classify(candles: window)
        }
        return regimes
    }
}
```

### 1.4: Integrate regime into TradingCoordinator

In `analyzeSymbol()`, after loading candles and before ML prediction:

```swift
// Detect market regime
let regimeDetector = RegimeDetector()
let regime = regimeDetector.classify(candles: candles)
```

Modify `SymbolAnalysis` to include regime:
```swift
struct SymbolAnalysis: Sendable {
    // ... existing fields ...
    let regime: MarketRegime
}
```

Modify `estimateEdgeBps()` to use regime:
```swift
// Regime-adjusted edge calculation:
// In ranging markets, reduce momentum weight (mean-reversion is better)
// In high volatility, increase volatility penalty
let momentumWeight: Double
let volatilityPenalty: Double
switch regime {
case .uptrend:
    momentumWeight = 1.2  // boost momentum in uptrend
    volatilityPenalty = 0.15
case .downtrend:
    momentumWeight = 1.2  // momentum works in downtrend too (for sells)
    volatilityPenalty = 0.15
case .ranging:
    momentumWeight = 0.5  // reduce momentum weight in range
    volatilityPenalty = 0.3
case .highVolatility:
    momentumWeight = 0.6  // slightly reduce
    volatilityPenalty = 0.5  // heavy penalty
case .transitioning:
    momentumWeight = 0.8
    volatilityPenalty = 0.2
}
let raw = (directionAdjustedMomentum * momentumWeight) + directionAdjustedSocial - (volatilityBps * volatilityPenalty)
```

### 1.5: Add regime to AppState and UI

In AppState, add:
```swift
@Published var currentRegimes: [String: MarketRegime] = [:]
```

Update `bindCoordinatorEvents()` to capture regimes from cycle report.

In SymbolDecision, add `regime: MarketRegime` field.

In DashboardView DecisionRow, show regime badge:
```swift
Text(decision.regime.displayName)
    .font(.caption2)
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(regimeColor(decision.regime).opacity(0.15))
    .foregroundStyle(regimeColor(decision.regime))
    .clipShape(RoundedRectangle(cornerRadius: 4))
```

Helper:
```swift
private func regimeColor(_ regime: MarketRegime) -> Color {
    switch regime {
    case .uptrend: return TothTheme.profit
    case .downtrend: return TothTheme.loss
    case .ranging: return TothTheme.secondary
    case .highVolatility: return TothTheme.warn
    case .transitioning: return TothTheme.accent
    }
}
```

### 1.6: Add regime to StateExporter

In the engine DTO, add `currentRegimes: [String: String]` mapping symbol → regime rawValue.
In each decision DTO, add `regime: String`.

After Task 1: run `swift build` and verify zero errors.

---

## TASK 2: STRUCTURED AUDIT LOGGER (~150 lines, 1 new file + 1 rewrite)

### WHAT THIS IS:
Replace the basic print-based AppLogger with a structured audit logger that:
- Writes timestamped JSON-structured log entries to a rotating file
- Captures every trading decision with full context for compliance review
- Enables post-session analysis of what happened and why

### 2.1: Rewrite AppLogger as actor-based structured logger

Replace `toth/Utilities/AppLogger.swift` entirely:

```swift
import Foundation

/// Structured audit logger with file rotation.
/// Thread-safe via actor isolation. Writes JSON-lines to ~/Library/Logs/Toth/.
actor AuditLogger {
    static let shared = AuditLogger()

    enum Level: String, Sendable {
        case debug = "DEBUG"
        case info = "INFO"
        case warn = "WARN"
        case error = "ERROR"
        case audit = "AUDIT"  // Compliance-critical events
    }

    struct Entry: Codable, Sendable {
        let timestamp: String
        let level: String
        let module: String
        let message: String
        let metadata: [String: String]?
    }

    private let logDirectory: URL
    private var fileHandle: FileHandle?
    private var currentLogDate: String = ""
    private let maxFileSize: UInt64 = 10_485_760 // 10 MB
    private let dateFormatter: ISO8601DateFormatter
    private let dayFormatter: DateFormatter

    private init() {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Toth", isDirectory: true)
        self.logDirectory = logsDir
        self.dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.timeZone = TimeZone(identifier: "UTC")
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    }

    func log(level: Level, module: String, message: String, metadata: [String: String]? = nil) {
        let entry = Entry(
            timestamp: dateFormatter.string(from: Date()),
            level: level.rawValue,
            module: module,
            message: message,
            metadata: metadata
        )

        // Console output (keep existing behavior)
        let prefix = "[\(level.rawValue)][\(module)]"
        print("\(prefix) \(message)")

        // File output (JSON-lines)
        guard let data = try? JSONEncoder().encode(entry),
              let line = String(data: data, encoding: .utf8) else { return }
        writeToFile(line + "\n")
    }

    /// Convenience: log a trading decision with full context.
    func logDecision(
        symbol: String,
        signal: String,
        action: String,
        reason: String,
        regime: String,
        edgeBps: Double,
        costBps: Double,
        netEdgeBps: Double,
        quantity: Double,
        price: Double
    ) {
        log(level: .audit, module: "TradingCoordinator", message: "Decision: \(symbol) \(signal) → \(action)", metadata: [
            "symbol": symbol,
            "signal": signal,
            "action": action,
            "reason": reason,
            "regime": regime,
            "edgeBps": String(format: "%.2f", edgeBps),
            "costBps": String(format: "%.2f", costBps),
            "netEdgeBps": String(format: "%.2f", netEdgeBps),
            "quantity": String(format: "%.8f", quantity),
            "price": String(format: "%.2f", price)
        ])
    }

    /// Convenience: log a circuit breaker event.
    func logCircuitBreaker(type: String, equity: Double, threshold: Double) {
        log(level: .audit, module: "RiskState", message: "Circuit breaker: \(type)", metadata: [
            "type": type,
            "equity": String(format: "%.2f", equity),
            "threshold": String(format: "%.4f", threshold)
        ])
    }

    /// Convenience: log SL/TP exit.
    func logExit(symbol: String, exitType: String, currentPrice: Double, triggerPrice: Double, quantity: Double) {
        log(level: .audit, module: "TradingCoordinator", message: "EXIT: \(symbol) \(exitType)", metadata: [
            "symbol": symbol,
            "exitType": exitType,
            "currentPrice": String(format: "%.2f", currentPrice),
            "triggerPrice": String(format: "%.2f", triggerPrice),
            "quantity": String(format: "%.8f", quantity)
        ])
    }

    // MARK: - File Management

    private func writeToFile(_ content: String) {
        let today = dayFormatter.string(from: Date())
        if today != currentLogDate {
            rotateFile(date: today)
        }
        guard let handle = fileHandle,
              let data = content.data(using: .utf8) else { return }
        handle.write(data)

        // Rotate if size exceeded
        if handle.offsetInFile > maxFileSize {
            rotateFile(date: today + "-\(Int(Date().timeIntervalSince1970))")
        }
    }

    private func rotateFile(date: String) {
        fileHandle?.closeFile()
        currentLogDate = date
        let filePath = logDirectory.appendingPathComponent("toth-\(date).jsonl")
        if !FileManager.default.fileExists(atPath: filePath.path) {
            FileManager.default.createFile(atPath: filePath.path, contents: nil)
        }
        fileHandle = try? FileHandle(forWritingTo: filePath)
        fileHandle?.seekToEndOfFile()
    }
}

// MARK: - Backward-Compatible Static Interface

/// Maintains backward compatibility with existing AppLogger.info/warn/error calls.
enum AppLogger {
    static func debug(_ message: String, module: String = "App") {
        Task { await AuditLogger.shared.log(level: .debug, module: module, message: message) }
    }

    static func info(_ message: String, module: String = "App") {
        Task { await AuditLogger.shared.log(level: .info, module: module, message: message) }
    }

    static func warn(_ message: String, module: String = "App") {
        Task { await AuditLogger.shared.log(level: .warn, module: module, message: message) }
    }

    static func error(_ message: String, module: String = "App") {
        Task { await AuditLogger.shared.log(level: .error, module: module, message: message) }
    }
}
```

IMPORTANT: All existing `AppLogger.info/warn/error` calls throughout the codebase continue to work unchanged via the backward-compatible static interface. DO NOT modify existing call sites.

### 2.2: Add audit logging to TradingCoordinator

In TradingCoordinator, after each decision is created (both in Phase 0 SL/TP exits and Phase 2 execution), add audit logging:

For Phase 0 exits:
```swift
Task {
    await AuditLogger.shared.logExit(
        symbol: position.symbol,
        exitType: exitReason?.contains("Stop-loss") == true ? "SL" : "TP",
        currentPrice: currentPrice,
        triggerPrice: exitReason?.contains("Stop-loss") == true ? slPrice : tpPrice,
        quantity: exitQty
    )
}
```

For Phase 2 decisions:
```swift
Task {
    await AuditLogger.shared.logDecision(
        symbol: decision.symbol,
        signal: decision.signal.rawValue,
        action: decision.action.rawValue,
        reason: decision.reason,
        regime: analysis.regime.rawValue,
        edgeBps: decision.edgeBps,
        costBps: decision.expectedCostBps,
        netEdgeBps: decision.netEdgeBps,
        quantity: decision.quantity,
        price: decision.price
    )
}
```

For circuit breaker trips:
```swift
Task {
    await AuditLogger.shared.logCircuitBreaker(
        type: check.reason,
        equity: currentEquity,
        threshold: 0  // fill with actual threshold used
    )
}
```

### 2.3: Log cycle summary

At the end of runOnce(), before emitting the report:
```swift
Task {
    await AuditLogger.shared.log(
        level: .info,
        module: "TradingCoordinator",
        message: "Cycle complete",
        metadata: [
            "decisions": "\(decisions.count)",
            "orders": "\(orders.count)",
            "trades": "\(executedTrades.count)",
            "socialStatus": socialStatus,
            "durationMs": "\(Int(Date().timeIntervalSince(startedAt) * 1000))"
        ]
    )
}
```

After Task 2: run `swift build` and verify zero errors.

---

## TASK 3: WALK-FORWARD VALIDATION (~180 lines)

### WHAT THIS IS:
Walk-forward validation splits historical data into training (in-sample) and testing (out-of-sample) windows. The strategy is "trained" (parameters selected) on the training window, then tested on the immediately following test window. This process slides forward through time, producing out-of-sample performance metrics that are much more realistic than a single full-period backtest.

This is CRITICAL because without it, backtest results are unreliable — they may be overfit to historical data.

### 3.1: Add WalkForwardEngine to BacktestEngine.swift

Add BELOW the existing BacktestEngine class (same file):

```swift
// MARK: - Walk-Forward Validation

struct WalkForwardResult: Hashable, Sendable {
    let folds: [WalkForwardFold]
    let aggregateMetrics: Metrics
    let oosEquityCurve: [Double]  // Concatenated out-of-sample equity curves
}

struct WalkForwardFold: Hashable, Sendable {
    let foldIndex: Int
    let trainStart: Date
    let trainEnd: Date
    let testStart: Date
    let testEnd: Date
    let inSampleMetrics: Metrics
    let outOfSampleMetrics: Metrics
    let overfitRatio: Double  // IS Sharpe / OOS Sharpe — values >> 1 indicate overfitting
}

final class WalkForwardEngine {
    private let backtestEngine: BacktestEngine
    private let numFolds: Int
    private let trainRatio: Double  // fraction of data used for training (e.g., 0.7)

    init(backtestEngine: BacktestEngine, numFolds: Int = 5, trainRatio: Double = 0.7) {
        self.backtestEngine = backtestEngine
        self.numFolds = max(2, numFolds)
        self.trainRatio = min(max(trainRatio, 0.5), 0.9)
    }

    /// Anchored walk-forward: training window starts at index 0, expands forward.
    /// Test window is always the next segment after training.
    func runAnchored(candles: [Candle], strategy: TradingStrategy) throws -> WalkForwardResult {
        let totalBars = candles.count
        let foldSize = totalBars / (numFolds + 1)  // +1 because we need test data after last fold
        guard foldSize >= 50 else {
            throw WalkForwardError.insufficientData(available: totalBars, required: 50 * (numFolds + 1))
        }

        var folds: [WalkForwardFold] = []
        var allOosEquity: [Double] = []

        for fold in 0..<numFolds {
            // Training: from 0 to trainEnd
            let trainEnd = foldSize * (fold + 1)
            // Test: from trainEnd to testEnd
            let testEnd = min(trainEnd + foldSize, totalBars)
            guard trainEnd < totalBars, testEnd > trainEnd else { continue }

            let trainCandles = Array(candles[0..<trainEnd])
            let testCandles = Array(candles[trainEnd..<testEnd])
            guard testCandles.count >= 10 else { continue }

            // Run in-sample backtest
            let isResult = try backtestEngine.run(candles: trainCandles, strategy: strategy)

            // Run out-of-sample backtest
            let oosResult = try backtestEngine.run(candles: testCandles, strategy: strategy)

            // Compute overfit ratio
            let overfitRatio: Double
            if oosResult.metrics.sharpeRatio > 0.01 {
                overfitRatio = isResult.metrics.sharpeRatio / oosResult.metrics.sharpeRatio
            } else if isResult.metrics.sharpeRatio > 0.01 {
                overfitRatio = 10.0  // OOS Sharpe near zero = likely overfit
            } else {
                overfitRatio = 1.0  // Both near zero
            }

            let foldResult = WalkForwardFold(
                foldIndex: fold,
                trainStart: trainCandles.first!.openTime,
                trainEnd: trainCandles.last!.closeTime,
                testStart: testCandles.first!.openTime,
                testEnd: testCandles.last!.closeTime,
                inSampleMetrics: isResult.metrics,
                outOfSampleMetrics: oosResult.metrics,
                overfitRatio: overfitRatio
            )
            folds.append(foldResult)
            allOosEquity.append(contentsOf: oosResult.equityCurve)
        }

        // Aggregate OOS metrics
        let aggregateMetrics = aggregateOOSMetrics(folds: folds)

        return WalkForwardResult(
            folds: folds,
            aggregateMetrics: aggregateMetrics,
            oosEquityCurve: allOosEquity
        )
    }

    /// Rolling walk-forward: training window is fixed-size and slides forward.
    func runRolling(candles: [Candle], strategy: TradingStrategy) throws -> WalkForwardResult {
        let totalBars = candles.count
        let trainSize = Int(Double(totalBars) * trainRatio / Double(numFolds + 1))
        let testSize = totalBars / (numFolds + 1) - trainSize
        guard trainSize >= 50, testSize >= 10 else {
            throw WalkForwardError.insufficientData(available: totalBars, required: (trainSize + testSize) * numFolds)
        }

        let stepSize = (totalBars - trainSize) / numFolds
        var folds: [WalkForwardFold] = []
        var allOosEquity: [Double] = []

        for fold in 0..<numFolds {
            let trainStart = fold * stepSize
            let trainEnd = trainStart + trainSize
            let testEnd = min(trainEnd + testSize, totalBars)
            guard trainEnd < totalBars, testEnd > trainEnd else { continue }

            let trainCandles = Array(candles[trainStart..<trainEnd])
            let testCandles = Array(candles[trainEnd..<testEnd])
            guard testCandles.count >= 10 else { continue }

            let isResult = try backtestEngine.run(candles: trainCandles, strategy: strategy)
            let oosResult = try backtestEngine.run(candles: testCandles, strategy: strategy)

            let overfitRatio: Double
            if oosResult.metrics.sharpeRatio > 0.01 {
                overfitRatio = isResult.metrics.sharpeRatio / oosResult.metrics.sharpeRatio
            } else if isResult.metrics.sharpeRatio > 0.01 {
                overfitRatio = 10.0
            } else {
                overfitRatio = 1.0
            }

            folds.append(WalkForwardFold(
                foldIndex: fold,
                trainStart: trainCandles.first!.openTime,
                trainEnd: trainCandles.last!.closeTime,
                testStart: testCandles.first!.openTime,
                testEnd: testCandles.last!.closeTime,
                inSampleMetrics: isResult.metrics,
                outOfSampleMetrics: oosResult.metrics,
                overfitRatio: overfitRatio
            ))
            allOosEquity.append(contentsOf: oosResult.equityCurve)
        }

        let aggregateMetrics = aggregateOOSMetrics(folds: folds)
        return WalkForwardResult(folds: folds, aggregateMetrics: aggregateMetrics, oosEquityCurve: allOosEquity)
    }

    private func aggregateOOSMetrics(folds: [WalkForwardFold]) -> Metrics {
        guard !folds.isEmpty else { return Metrics.empty }
        let avgReturn = folds.map(\.outOfSampleMetrics.totalReturnPct).reduce(0, +) / Double(folds.count)
        let avgSharpe = folds.map(\.outOfSampleMetrics.sharpeRatio).reduce(0, +) / Double(folds.count)
        let worstDD = folds.map(\.outOfSampleMetrics.maxDrawdownPct).max() ?? 0
        let avgWinRate = folds.map(\.outOfSampleMetrics.winRatePct).reduce(0, +) / Double(folds.count)
        return Metrics(totalReturnPct: avgReturn, sharpeRatio: avgSharpe, maxDrawdownPct: worstDD, winRatePct: avgWinRate)
    }
}

enum WalkForwardError: Error, CustomStringConvertible {
    case insufficientData(available: Int, required: Int)

    var description: String {
        switch self {
        case .insufficientData(let available, let required):
            return "Insufficient data: \(available) candles available, \(required) required"
        }
    }
}
```

### 3.2: Add Walk-Forward mode to BacktestView

In BacktestView, add a toggle/picker to choose between "Standard Backtest" and "Walk-Forward Validation":

```swift
@State private var backtestMode: BacktestMode = .standard

enum BacktestMode: String, CaseIterable {
    case standard = "Standard"
    case walkForwardAnchored = "Walk-Forward (Anchored)"
    case walkForwardRolling = "Walk-Forward (Rolling)"
}
```

Add UI for walk-forward results showing:
- Each fold: IS vs OOS return, Sharpe, drawdown, overfit ratio
- Aggregate OOS metrics prominently displayed
- Warning if average overfit ratio > 2.0: "⚠️ Strategy may be overfit — OOS performance significantly worse than IS"
- OOS equity curve in the chart view

### 3.3: Add WalkForwardEngine to DependencyContainer

```swift
let walkForwardEngine: WalkForwardEngine
// In init():
self.walkForwardEngine = WalkForwardEngine(backtestEngine: backtestEngine)
```

### 3.4: Add walk-forward support to AppState

```swift
@Published var walkForwardResult: WalkForwardResult?
@Published var isWalkForwardRunning: Bool = false

func runWalkForward(candles: [Candle], mode: BacktestMode) {
    guard !isWalkForwardRunning else { return }
    isWalkForwardRunning = true
    let engine = container.walkForwardEngine
    Task.detached(priority: .userInitiated) { [weak self] in
        do {
            let result: WalkForwardResult
            switch mode {
            case .walkForwardAnchored:
                result = try engine.runAnchored(candles: candles, strategy: HybridSignalStrategy())
            case .walkForwardRolling:
                result = try engine.runRolling(candles: candles, strategy: HybridSignalStrategy())
            default:
                return
            }
            await MainActor.run {
                self?.walkForwardResult = result
                self?.isWalkForwardRunning = false
            }
        } catch {
            await MainActor.run {
                self?.lastErrorMessage = "Walk-forward failed: \(error.localizedDescription)"
                self?.isWalkForwardRunning = false
            }
        }
    }
}
```

After Task 3: run `swift build` and verify zero errors.

---

## TASK 4: REGIME-AWARE BACKTEST (~30 lines)

### 4.1: Add regime to BacktestSummary

Extend BacktestSummary to include regime breakdown:

```swift
struct RegimeBreakdown: Hashable, Sendable {
    let regime: MarketRegime
    let barCount: Int
    let returnPct: Double
    let winRatePct: Double
}
```

In BacktestEngine.run(), after computing signals, also compute regimes:
```swift
let regimeDetector = RegimeDetector()
let regimes = regimeDetector.classifySeries(candles: candles)
```

Track per-regime metrics during the backtest loop, and include in the summary.

### 4.2: Show regime breakdown in BacktestView

Display a small table or chart showing performance per regime:
| Regime | Bars | Return% | Win Rate% |
|--------|------|---------|-----------|

This helps the user understand if the strategy works differently in trending vs ranging markets.

After Task 4: run `swift build` and verify zero errors.

---

## VERIFICATION CHECKLIST

1. `swift build` — zero errors, zero warnings
2. All existing tests pass (12/12)
3. Verify TechnicalIndicators.adxSeries computes reasonable values:
   - ADX should be between 0 and 100
   - For a strongly trending series, ADX > 25
   - For a flat series, ADX < 20
4. Verify RegimeDetector.classify returns meaningful regimes
5. Verify AuditLogger writes JSON-lines to ~/Library/Logs/Toth/
6. Verify backward-compatible AppLogger.info/warn/error still work
7. Verify WalkForwardEngine.runAnchored produces fold results with OOS metrics
8. Verify overfit ratio calculation: IS Sharpe / OOS Sharpe
9. Verify BacktestView has mode picker (Standard / Walk-Forward)
10. Verify regime badges appear in DashboardView DecisionRow
11. Verify StateExporter includes regime data
12. `grep -r "TODO\|FIXME\|HACK\|STUB" toth/` — report count

## DESIGN CONSTRAINTS

- DO NOT modify the signature of `PaperTradingEngine.execute()` — it's used everywhere
- DO NOT change the MLInferenceClient protocol — that will be upgraded in a future prompt
- DO NOT remove or rename any existing published properties in AppState
- DO NOT change SQLite schema — no new migrations in this prompt
- Regime detection is PURE COMPUTATION (no network calls, no persistence)
- AuditLogger must be fire-and-forget (wrapped in Task{}) — never block the trading loop
- Walk-forward engine reuses existing BacktestEngine — no duplication of backtest logic
- All new types must be Sendable and Hashable where appropriate

## FINAL OUTPUT (REQUIRED)

Provide:
1. Complete list of every file created or modified
2. For each: what changed and why
3. Compilation errors encountered and resolutions
4. Any design decisions not specified in this prompt
5. Current stub/TODO count
6. `swift build` final output
7. Verification of ADX values on test data (print first/last 5 ADX values for any candle set)
8. Recommendation for NEXT prompt (Phase 3 candidates: Real Portfolio Optimization with covariance matrix, Python ML Training Pipeline, CoreML integration, or Trailing Stop-Loss / Dynamic SL/TP)
```
