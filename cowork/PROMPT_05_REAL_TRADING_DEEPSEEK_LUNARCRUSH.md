# PROMPT 05 — Real Trading Infrastructure + DeepSeek LLM Signal + Enhanced LunarCrush

> Ejecutar con: `claude --dangerously-skip-permissions`

---

```
# TOTH — EXECUTE PROMPT 05: Real Trading Engine, DeepSeek Integration, LunarCrush Enhancement

This is a continuation of the Toth Trading Terminal. Prompts 01-04 are complete:
- P01: WebSocket streaming, REST retry/backoff, rate limiter (1200 tokens), historical download
- P02: Bug fixes, SL/TP exit logic, Dashboard polish
- P03: Regime detection (ADX/ATR), AuditLogger actor (JSON-lines), walk-forward validation, regime-aware backtest
- P04: Real MeanVariance/RiskParity optimizer (inverse-variance via vDSP), trailing stop from HWM + ATR, Python ML pipeline (FastAPI + XGBoost), MLPrediction with confidence, ATR-based position sizing
- BUILD SUCCEEDED, 12/12 tests pass, 0 stubs

## STEP 0: READ CURRENT STATE (mandatory — DO NOT SKIP)

Before making ANY changes, read these files. Several WILL be modified:

### Must Read (will be modified)
- toth/Networking/BinanceRESTClient.swift (~357 lines — has placeOrder() returning raw Data, NO account info, NO order query/cancel)
- toth/Trading/TradingCoordinator.swift (~620+ lines — hardcodes paperEngine.execute(), has Phase 0/1/2, regimeDetector, confidenceMultiplier, ATR sizing)
- toth/ML/MLInferenceClient.swift (~37 lines — MLPrediction(signal, confidence), CoreMLInferenceClient stub, PythonServiceClient)
- toth/Domain/Models/Order.swift (~20 lines — local UUID, symbol, side, type, qty, price, status, createdAt — NO binanceOrderId, NO fills)
- toth/Config/AppConfig.swift (~96 lines — Environment testnet/mainnet, mlMode, pythonServiceURL)
- toth/App/DependencyContainer.swift (~80 lines — all wiring)
- toth/App/AppState.swift — published properties, coordinator event binding
- toth/Networking/LunarCrushClient.swift (~176 lines — fetchSnapshot, normalizedCompositeScore)

### Must Read (context)
- toth/Trading/PaperTradingEngine.swift (~56 lines — simulates execution with slippage/fees)
- toth/Utilities/KeychainStore.swift (~34 lines — BINANCE_API_KEY, BINANCE_API_SECRET)
- toth/App/StateExporter.swift — web dashboard state export
- toth/Domain/Models/Portfolio.swift — cashUSDT, positions, marketEquity(prices:)
- toth/Domain/Models/Position.swift — symbol, quantity, averagePrice, highWaterMark, entryATR

---

## TASK 1: BINANCE ACCOUNT SYNC + ORDER LIFECYCLE (~250 lines)

### WHAT THIS IS:
Add the missing Binance REST API methods needed to read real account balances, track real orders, and reconcile positions. This is the FOUNDATION for transitioning from paper to real trading.

### 1.1: Add account and order methods to BinanceRESTClient

Add these methods to `toth/Networking/BinanceRESTClient.swift`:

```swift
// MARK: - Account Info

/// GET /api/v3/account — Returns account balances.
/// Authenticated (requires signature + API key).
func fetchAccount() async throws -> BinanceAccountInfo {
    let params = "timestamp=\(Int(Date().timeIntervalSince1970 * 1000))"
    let data = try await makeAuthenticatedRequest(
        path: "/api/v3/account",
        query: params,
        method: "GET"
    )
    return try JSONDecoder().decode(BinanceAccountInfo.self, from: data)
}

/// GET /api/v3/openOrders — Returns all open orders for all symbols.
func fetchOpenOrders(symbol: String? = nil) async throws -> [BinanceOrderResponse] {
    var params = "timestamp=\(Int(Date().timeIntervalSince1970 * 1000))"
    if let symbol { params += "&symbol=\(symbol)" }
    let data = try await makeAuthenticatedRequest(
        path: "/api/v3/openOrders",
        query: params,
        method: "GET"
    )
    return try JSONDecoder().decode([BinanceOrderResponse].self, from: data)
}

/// GET /api/v3/order — Query a specific order by orderId or clientOrderId.
func queryOrder(symbol: String, orderId: Int64) async throws -> BinanceOrderResponse {
    let params = "symbol=\(symbol)&orderId=\(orderId)&timestamp=\(Int(Date().timeIntervalSince1970 * 1000))"
    let data = try await makeAuthenticatedRequest(
        path: "/api/v3/order",
        query: params,
        method: "GET"
    )
    return try JSONDecoder().decode(BinanceOrderResponse.self, from: data)
}

/// DELETE /api/v3/order — Cancel an open order.
func cancelOrder(symbol: String, orderId: Int64) async throws -> BinanceOrderResponse {
    let params = "symbol=\(symbol)&orderId=\(orderId)&timestamp=\(Int(Date().timeIntervalSince1970 * 1000))"
    let data = try await makeAuthenticatedRequest(
        path: "/api/v3/order",
        query: params,
        method: "DELETE"
    )
    return try JSONDecoder().decode(BinanceOrderResponse.self, from: data)
}
```

You'll need a shared `makeAuthenticatedRequest()` helper that adds timestamp, signs the query, adds API key header, and calls makeRequest. Check if this pattern already exists in the codebase — the existing `placeOrder()` and `makeRequest()` methods should guide the implementation. DO NOT duplicate signing logic.

### 1.2: Create Binance response models

Create file: `toth/Domain/Models/BinanceModels.swift`

```swift
import Foundation

struct BinanceAccountInfo: Codable, Sendable {
    let makerCommission: Int
    let takerCommission: Int
    let canTrade: Bool
    let canWithdraw: Bool
    let canDeposit: Bool
    let balances: [BinanceBalance]

    struct BinanceBalance: Codable, Sendable {
        let asset: String
        let free: String    // Available balance
        let locked: String  // In open orders
    }
}

struct BinanceOrderResponse: Codable, Sendable {
    let symbol: String
    let orderId: Int64
    let clientOrderId: String?
    let price: String
    let origQty: String
    let executedQty: String
    let cummulativeQuoteQty: String  // Binance uses "cummulative" (typo in their API)
    let status: String   // NEW, PARTIALLY_FILLED, FILLED, CANCELED, REJECTED, EXPIRED
    let type: String     // MARKET, LIMIT
    let side: String     // BUY, SELL
    let transactTime: Int64?
    let fills: [BinanceFill]?
}

struct BinanceFill: Codable, Sendable {
    let price: String
    let qty: String
    let commission: String
    let commissionAsset: String
}
```

### 1.3: Extend Order model for real trading

Modify `toth/Domain/Models/Order.swift` — add optional fields for exchange metadata:

```swift
struct Order: Identifiable, Hashable, Sendable {
    let id: UUID
    var symbol: String
    var side: OrderSide
    var type: OrderType
    var quantity: Double
    var price: Double
    var status: OrderStatus
    var createdAt: Date

    // Exchange metadata (nil for paper trades)
    var binanceOrderId: Int64?
    var executedQuantity: Double?
    var executedPrice: Double?      // Weighted average fill price
    var cumulativeQuoteQty: Double? // Total USDT spent/received
    var fills: [OrderFill]?
}

struct OrderFill: Hashable, Sendable {
    let price: Double
    let quantity: Double
    let commission: Double
    let commissionAsset: String
}
```

Ensure backward compatibility: all new fields default to nil. Existing code that creates Orders for paper trading continues to work unchanged.

### 1.4: Create TradingEngine protocol abstraction

Create file: `toth/Trading/TradingEngine.swift`

```swift
import Foundation

/// Abstraction over paper and real execution engines.
/// TradingCoordinator uses this to execute trades without knowing if they're real or simulated.
protocol TradingEngine: Sendable {
    /// Execute an order against the current portfolio.
    /// Returns updated portfolio + trade record, or nil if rejected.
    func execute(
        order: Order,
        portfolio: Portfolio,
        lastPrice: Double,
        executedAt: Date
    ) async throws -> (Portfolio, Trade)?

    /// Whether this engine places real orders on Binance.
    var isLive: Bool { get }
}

/// Paper trading — simulates locally with slippage/fees (existing PaperTradingEngine).
extension PaperTradingEngine: TradingEngine {
    var isLive: Bool { false }

    // The existing execute() is synchronous — wrap it as async:
    func execute(order: Order, portfolio: Portfolio, lastPrice: Double, executedAt: Date) async throws -> (Portfolio, Trade)? {
        return self.execute(order: order, portfolio: portfolio, lastPrice: lastPrice, executedAt: executedAt)
    }
}

/// Real trading — places orders on Binance, waits for fill, returns actual execution.
final class RealTradingEngine: TradingEngine {
    let isLive = true
    private let client: BinanceRESTClient
    private let config: AppConfig

    init(client: BinanceRESTClient, config: AppConfig) {
        self.client = client
        self.config = config
    }

    func execute(order: Order, portfolio: Portfolio, lastPrice: Double, executedAt: Date) async throws -> (Portfolio, Trade)? {
        // Safety: only execute on mainnet or testnet based on config
        guard config.environment == .testnet || config.environment == .mainnet else {
            AppLogger.error("RealTradingEngine: Invalid environment \(config.environment.rawValue)")
            return nil
        }

        // Place the order on Binance
        let responseData = try await client.placeOrder(
            symbol: order.symbol,
            side: order.side,
            type: order.type,
            quantity: order.quantity,
            price: order.type == .limit ? order.price : nil
        )

        // Parse response
        let binanceResponse = try JSONDecoder().decode(BinanceOrderResponse.self, from: responseData)

        // Convert fills to our model
        let fills = binanceResponse.fills?.map { fill in
            OrderFill(
                price: Double(fill.price) ?? 0,
                quantity: Double(fill.qty) ?? 0,
                commission: Double(fill.commission) ?? 0,
                commissionAsset: fill.commissionAsset
            )
        } ?? []

        let executedQty = Double(binanceResponse.executedQty) ?? 0
        let cumulativeQuote = Double(binanceResponse.cummulativeQuoteQty) ?? 0
        let avgFillPrice = executedQty > 0 ? cumulativeQuote / executedQty : lastPrice

        guard executedQty > 0 else {
            AppLogger.warn("RealTradingEngine: Order not filled for \(order.symbol)")
            return nil
        }

        // Build updated order with exchange metadata
        var filledOrder = order
        filledOrder.binanceOrderId = binanceResponse.orderId
        filledOrder.executedQuantity = executedQty
        filledOrder.executedPrice = avgFillPrice
        filledOrder.cumulativeQuoteQty = cumulativeQuote
        filledOrder.fills = fills
        filledOrder.status = binanceResponse.status == "FILLED" ? .filled : .partiallyFilled

        // Compute total fees from fills
        let totalFee = fills
            .filter { $0.commissionAsset == config.baseCurrency }
            .reduce(0.0) { $0 + $1.commission }

        // Update portfolio locally (will be reconciled with account sync later)
        var updatedPortfolio = portfolio
        if order.side == .buy {
            let cost = Decimal(executedQty * avgFillPrice + totalFee)
            updatedPortfolio.cashUSDT -= cost
            if let idx = updatedPortfolio.positions.firstIndex(where: { $0.symbol == order.symbol }) {
                // Average up existing position
                let existing = updatedPortfolio.positions[idx]
                let totalQty = existing.quantity + executedQty
                let totalCost = existing.quantity * existing.averagePrice + executedQty * avgFillPrice
                updatedPortfolio.positions[idx].quantity = totalQty
                updatedPortfolio.positions[idx].averagePrice = totalQty > 0 ? totalCost / totalQty : 0
            } else {
                updatedPortfolio.positions.append(Position(
                    symbol: order.symbol,
                    quantity: executedQty,
                    averagePrice: avgFillPrice
                ))
            }
        } else {
            let proceeds = Decimal(executedQty * avgFillPrice - totalFee)
            updatedPortfolio.cashUSDT += proceeds
            if let idx = updatedPortfolio.positions.firstIndex(where: { $0.symbol == order.symbol }) {
                updatedPortfolio.positions[idx].quantity -= executedQty
                if updatedPortfolio.positions[idx].quantity <= 0 {
                    updatedPortfolio.positions.remove(at: idx)
                }
            }
        }

        let trade = Trade(
            orderId: filledOrder.id,
            symbol: order.symbol,
            side: order.side,
            quantity: executedQty,
            price: avgFillPrice,
            fee: totalFee,
            executedAt: executedAt
        )

        AppLogger.audit(category: "real_execution", message: "REAL ORDER FILLED: \(order.symbol)", data: [
            "binanceOrderId": "\(binanceResponse.orderId)",
            "side": order.side.rawValue,
            "qty": String(format: "%.8f", executedQty),
            "avgPrice": String(format: "%.4f", avgFillPrice),
            "fee": String(format: "%.6f", totalFee),
            "environment": config.environment.rawValue
        ])

        return (updatedPortfolio, trade)
    }
}
```

IMPORTANT: Verify that PaperTradingEngine's existing `execute()` method signature matches the protocol. If it's slightly different (e.g., not async, returns optional tuple), create a thin wrapper. Do NOT modify PaperTradingEngine's internal logic.

### 1.5: Add account sync to TradingCoordinator

At the START of each `runOnce()` cycle (before Phase 0), if using real trading engine:

```swift
// Sync account balances from Binance (real trading only)
if engine.isLive, let restClient = marketClient as? BinanceRESTClient {
    do {
        let account = try await restClient.fetchAccount()
        let usdtBalance = account.balances.first(where: { $0.asset == config.baseCurrency })
        if let free = usdtBalance.flatMap({ Double($0.free) }) {
            inMemoryPortfolio.cashUSDT = Decimal(free)
        }
        // Sync positions from account balances
        for balance in account.balances {
            let freeAmount = Double(balance.free) ?? 0
            let symbol = balance.asset + config.baseCurrency
            guard freeAmount > 0, balance.asset != config.baseCurrency else { continue }
            guard config.tradingSymbols.contains(symbol) else { continue }

            if let idx = inMemoryPortfolio.positions.firstIndex(where: { $0.symbol == symbol }) {
                inMemoryPortfolio.positions[idx].quantity = freeAmount
            }
            // Note: we don't add positions not already in our portfolio (could be manual holdings)
        }
        AppLogger.info("Account synced: \(String(format: "%.2f", NSDecimalNumber(decimal: inMemoryPortfolio.cashUSDT).doubleValue)) USDT")
    } catch {
        AppLogger.warn("Account sync failed: \(error.localizedDescription)")
        // Continue with cached portfolio — don't halt trading due to sync failure
    }
}
```

### 1.6: Wire engine selection in DependencyContainer

```swift
let engine: TradingEngine

// In init():
if config.environment == .mainnet || (config.environment == .testnet && config.liveTradingEnabled) {
    engine = RealTradingEngine(client: restClient, config: config)
} else {
    engine = paperEngine
}
```

Add to AppConfig:
```swift
var liveTradingEnabled: Bool = false  // Must be explicitly enabled
```

### 1.7: Update TradingCoordinator to use TradingEngine protocol

Replace all `paperEngine.execute()` calls with `engine.execute()` (both Phase 0 and Phase 2). The engine variable should be passed in init and stored as `private let engine: TradingEngine`.

After Task 1: run `swift build` and verify zero errors.

---

## TASK 2: DEEPSEEK LLM SIGNAL PROVIDER (~200 lines)

### WHAT THIS IS:
DeepSeek V3.2 ($0.28/M input, $0.42/M output) is a frontier LLM that's 30x cheaper than GPT-4. We'll use it as an ADDITIONAL ML signal provider that can analyze market context in natural language — complementing the numeric XGBoost model.

The DeepSeek model receives: current technical indicators, regime classification, LunarCrush social data, and recent price action. It returns a signal with reasoning (explainable AI).

### 2.1: Add DeepSeek config to AppConfig

```swift
enum MLMode: String, Sendable, CaseIterable {
    case coreML
    case pythonService
    case deepSeek        // NEW: DeepSeek LLM-based signals
    case ensemble        // NEW: Combine XGBoost + DeepSeek
}

var deepSeekAPIKey: String = ""  // Will be loaded from Keychain
var deepSeekBaseURL: String = "https://api.deepseek.com"
var deepSeekModel: String = "deepseek-chat"  // Use deepseek-reasoner for complex analysis
```

### 2.2: Add DeepSeek API key to KeychainStore

Add constant: `static let deepSeekAPIKey = "DEEPSEEK_API_KEY"`

### 2.3: Create DeepSeekSignalClient

Create file: `toth/ML/DeepSeekSignalClient.swift`

```swift
import Foundation

/// Uses DeepSeek V3.2 API to generate trading signals from market context.
/// Input: technical indicators + regime + social data in structured prompt.
/// Output: MLPrediction with signal + confidence + reasoning.
struct DeepSeekSignalClient: MLInferenceClient {
    let apiKey: String
    let baseURL: URL
    let model: String

    struct ChatMessage: Codable {
        let role: String
        let content: String
    }

    struct ChatRequest: Codable {
        let model: String
        let messages: [ChatMessage]
        let temperature: Double
        let max_tokens: Int
        let response_format: ResponseFormat?

        struct ResponseFormat: Codable {
            let type: String  // "json_object"
        }
    }

    struct ChatResponse: Codable {
        let choices: [Choice]

        struct Choice: Codable {
            let message: MessageContent
        }
        struct MessageContent: Codable {
            let content: String
        }
    }

    struct SignalResponse: Codable {
        let signal: String     // "buy", "sell", "hold"
        let confidence: Double // 0.0 - 1.0
        let reasoning: String  // Why this signal
    }

    func predict(features: FeatureVector) async throws -> MLPrediction {
        // Default context — will be enriched in the enhanced version
        return try await predict(features: features, context: nil)
    }

    /// Enhanced predict with full market context.
    func predict(
        features: FeatureVector,
        context: MarketContext?
    ) async throws -> MLPrediction {
        let systemPrompt = """
        You are a quantitative trading analyst for cryptocurrency spot markets.
        You analyze technical indicators, market regime, and social sentiment to generate trading signals.

        RULES:
        - Only output JSON: {"signal": "buy"|"sell"|"hold", "confidence": 0.0-1.0, "reasoning": "..."}
        - confidence > 0.7 = strong conviction, 0.5-0.7 = moderate, < 0.5 = low
        - Default to "hold" when uncertain
        - Consider transaction costs: ~15 bps round-trip (fees + slippage)
        - This is SPOT trading only (no leverage, no shorts — "sell" means exit long position)
        - Be conservative: false signals cost real money
        """

        let userPrompt = buildUserPrompt(features: features, context: context)

        let request = ChatRequest(
            model: model,
            messages: [
                ChatMessage(role: "system", content: systemPrompt),
                ChatMessage(role: "user", content: userPrompt)
            ],
            temperature: 0.1,  // Low temp for consistent signals
            max_tokens: 200,
            response_format: ChatRequest.ResponseFormat(type: "json_object")
        )

        var urlRequest = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(request)
        urlRequest.timeoutInterval = 15  // LLM calls can be slow

        let (data, response) = try await URLSession.shared.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            AppLogger.warn("DeepSeek API error: \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            return MLPrediction(signal: .hold, confidence: 0)
        }

        let chatResponse = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let content = chatResponse.choices.first?.message.content,
              let contentData = content.data(using: .utf8) else {
            return MLPrediction(signal: .hold, confidence: 0)
        }

        let signalResponse = try JSONDecoder().decode(SignalResponse.self, from: contentData)
        let signal = MLSignal(rawValue: signalResponse.signal) ?? .hold
        let confidence = max(0, min(1, signalResponse.confidence))

        AppLogger.info("DeepSeek signal: \(signal.rawValue) (\(String(format: "%.0f", confidence * 100))%) — \(signalResponse.reasoning)")

        return MLPrediction(signal: signal, confidence: confidence)
    }

    private func buildUserPrompt(features: FeatureVector, context: MarketContext?) -> String {
        let vals = features.values
        var prompt = """
        Analyze this crypto asset and provide a trading signal:

        TECHNICAL INDICATORS:
        - Return (1-bar): \(String(format: "%.4f", vals[0]))
        - Volatility (H-L/C): \(String(format: "%.4f", vals[1]))
        - RSI(14): \(String(format: "%.1f", vals[2]))
        - MACD(12,26): \(String(format: "%.6f", vals[3]))
        - Social Score (1h lag): \(String(format: "%.3f", vals[4]))
        - Social Score (3h avg): \(String(format: "%.3f", vals[5]))
        """

        if let ctx = context {
            prompt += """

            MARKET CONTEXT:
            - Symbol: \(ctx.symbol)
            - Current Price: $\(String(format: "%.2f", ctx.currentPrice))
            - Market Regime: \(ctx.regime.rawValue) (ADX-based)
            - ATR(14): \(String(format: "%.2f", ctx.atr))
            - 24h Change: \(String(format: "%.2f", ctx.change24hPct))%
            """

            if let social = ctx.socialSnapshot {
                prompt += """

                SOCIAL SENTIMENT (LunarCrush):
                - Sentiment: \(String(format: "%.1f", social.sentiment))/100
                - Galaxy Score: \(String(format: "%.1f", social.galaxyScore))/100
                - Alt Rank: \(String(format: "%.0f", social.altRank))
                - Social Dominance: \(String(format: "%.3f", social.socialDominance))%
                - 24h Interactions: \(Int(social.interactions24h))
                """
            }

            if let positions = ctx.currentPosition {
                prompt += """

                CURRENT POSITION:
                - Holding: \(String(format: "%.6f", positions.quantity)) units
                - Entry Price: $\(String(format: "%.2f", positions.averagePrice))
                - Unrealized P&L: \(String(format: "%.2f", (ctx.currentPrice - positions.averagePrice) / positions.averagePrice * 100))%
                """
            } else {
                prompt += "\n\nCURRENT POSITION: None (flat)"
            }
        }

        prompt += "\n\nProvide your signal as JSON."
        return prompt
    }
}

/// Context passed to DeepSeek for richer analysis.
struct MarketContext: Sendable {
    let symbol: String
    let currentPrice: Double
    let regime: MarketRegime
    let atr: Double
    let change24hPct: Double
    let socialSnapshot: SocialSignalSnapshot?
    let currentPosition: Position?
}
```

### 2.4: Create EnsembleClient

Create file: `toth/ML/EnsembleClient.swift`

For `MLMode.ensemble`, combine XGBoost + DeepSeek:

```swift
import Foundation

/// Combines numeric ML model (XGBoost) with LLM reasoning (DeepSeek).
/// Uses weighted average of signals, with DeepSeek as a "second opinion".
struct EnsembleClient: MLInferenceClient {
    let primaryClient: MLInferenceClient     // XGBoost via Python service
    let secondaryClient: MLInferenceClient   // DeepSeek
    let primaryWeight: Double                // Default 0.6 (XGBoost gets 60%)

    init(primary: MLInferenceClient, secondary: MLInferenceClient, primaryWeight: Double = 0.6) {
        self.primaryClient = primary
        self.secondaryClient = secondary
        self.primaryWeight = max(0.1, min(0.9, primaryWeight))
    }

    func predict(features: FeatureVector) async throws -> MLPrediction {
        // Run both predictions in parallel
        async let primaryPrediction = primaryClient.predict(features: features)
        async let secondaryPrediction = secondaryClient.predict(features: features)

        let p1 = try await primaryPrediction
        let p2 = try await secondaryPrediction

        // If both agree, boost confidence
        if p1.signal == p2.signal {
            let combinedConfidence = min(1.0, (p1.confidence * primaryWeight + p2.confidence * (1 - primaryWeight)) * 1.15)
            return MLPrediction(signal: p1.signal, confidence: combinedConfidence)
        }

        // If they disagree, use the higher-confidence signal but reduce confidence
        let secondaryWeight = 1.0 - primaryWeight
        let p1Score = p1.confidence * primaryWeight
        let p2Score = p2.confidence * secondaryWeight

        if p1Score >= p2Score {
            return MLPrediction(signal: p1.signal, confidence: max(0.2, p1.confidence * 0.7))
        } else {
            return MLPrediction(signal: p2.signal, confidence: max(0.2, p2.confidence * 0.7))
        }
    }
}
```

### 2.5: Wire DeepSeek in DependencyContainer

```swift
let deepSeekClient: DeepSeekSignalClient? = {
    guard let apiKey = keychain.load(account: KeychainStore.deepSeekAPIKey),
          let keyString = String(data: apiKey, encoding: .utf8),
          !keyString.isEmpty else { return nil }
    return DeepSeekSignalClient(
        apiKey: keyString,
        baseURL: URL(string: config.deepSeekBaseURL)!,
        model: config.deepSeekModel
    )
}()

switch config.mlMode {
case .coreML:
    self.mlClient = CoreMLInferenceClient()
case .pythonService:
    self.mlClient = PythonServiceClient(baseURL: URL(string: config.pythonServiceURL)!)
case .deepSeek:
    self.mlClient = deepSeekClient ?? CoreMLInferenceClient()  // Fallback to stub
case .ensemble:
    let primary = PythonServiceClient(baseURL: URL(string: config.pythonServiceURL)!)
    if let ds = deepSeekClient {
        self.mlClient = EnsembleClient(primary: primary, secondary: ds)
    } else {
        self.mlClient = primary  // Fallback to XGBoost only
    }
}
```

### 2.6: Pass MarketContext to DeepSeek in TradingCoordinator

In `analyzeSymbol()`, after computing features and detecting regime, build a MarketContext and pass it to the ML client if it's a DeepSeekSignalClient or EnsembleClient:

```swift
// Build market context for LLM-based clients
let atrValues = TechnicalIndicators.atrSeries(highs: candles.map(\.high), lows: candles.map(\.low), closes: candles.map(\.close))
let currentATR = atrValues.last ?? 0
let change24h = candles.count >= 24 ? ((candles.last!.close - candles[candles.count - 24].close) / candles[candles.count - 24].close) * 100 : 0

let context = MarketContext(
    symbol: symbol,
    currentPrice: spotPrice,
    regime: regime,
    atr: currentATR,
    change24hPct: change24h,
    socialSnapshot: social,
    currentPosition: inMemoryPortfolio.positions.first(where: { $0.symbol == symbol })
)

let prediction: MLPrediction
if let deepSeek = mlClient as? DeepSeekSignalClient {
    prediction = try await deepSeek.predict(features: features, context: context)
} else {
    prediction = try await mlClient.predict(features: features)
}
```

### 2.7: Add DeepSeek API key to SettingsView

In the settings UI, add a section for DeepSeek API key input alongside existing Binance and LunarCrush keys. Store in Keychain with account `KeychainStore.deepSeekAPIKey`.

After Task 2: run `swift build` and verify zero errors.

---

## TASK 3: ENHANCED LUNARCRUSH INTEGRATION (~80 lines)

### WHAT THIS IS:
Currently LunarCrush data is reduced to a single composite score and added to edge as `socialBps`. We'll enhance this by: (a) making social influence configurable, (b) using per-metric thresholds for stronger signals, and (c) feeding richer social context to DeepSeek.

### 3.1: Add social signal config to AppConfig

```swift
// Social Signal Weights
var socialSentimentWeight: Double = 0.40
var socialGalaxyScoreWeight: Double = 0.30
var socialAltRankWeight: Double = 0.20
var socialDominanceWeight: Double = 0.10
var socialEdgeMultiplierBps: Double = 25.0    // Max BPS contribution from social
var socialBullishSentimentThreshold: Double = 70.0  // Sentiment > 70 = bullish boost
var socialBearishSentimentThreshold: Double = 30.0  // Sentiment < 30 = bearish signal
```

### 3.2: Refactor normalizedCompositeScore

In `SocialSignalSnapshot`, make the composite score use the configurable weights instead of hardcoded 0.40/0.30/0.20/0.10. Pass the weights from config.

Or better: create a `SocialSignalAnalyzer` struct in FeatureEngineering/ that takes the snapshot + config and returns:

```swift
struct SocialAnalysis: Sendable {
    let compositeScore: Double       // 0-1 weighted composite
    let sentimentSignal: SocialSentimentLevel  // bullish, neutral, bearish
    let isHighEngagement: Bool       // interactions24h above average
    let confidenceBoost: Double      // 0-0.15 bonus confidence for ML

    enum SocialSentimentLevel: String, Sendable {
        case bullish, neutral, bearish
    }
}
```

### 3.3: Use social analysis in estimateEdgeBps

Instead of the current flat `socialBps = compositeScore * 25.0`, use the richer analysis:

```swift
let socialAnalysis = SocialSignalAnalyzer.analyze(snapshot: social, config: config)
var socialEdge = socialAnalysis.compositeScore * config.socialEdgeMultiplierBps

// Boost if sentiment strongly aligns with signal direction
if signal == .buy && socialAnalysis.sentimentSignal == .bullish {
    socialEdge *= 1.3  // 30% boost for alignment
} else if signal == .sell && socialAnalysis.sentimentSignal == .bearish {
    socialEdge *= 1.3
} else if (signal == .buy && socialAnalysis.sentimentSignal == .bearish) ||
          (signal == .sell && socialAnalysis.sentimentSignal == .bullish) {
    socialEdge *= 0.5  // 50% penalty for contradiction
}
```

### 3.4: Add social metrics to DashboardView

In the Dashboard, show a social sentiment indicator per symbol:
- Sentiment gauge (0-100) with color (red < 30, yellow 30-70, green > 70)
- Galaxy Score badge
- "High Engagement" flag when interactions24h is above average

After Task 3: run `swift build` and verify zero errors.

---

## VERIFICATION CHECKLIST

1. `swift build` — zero errors, zero warnings
2. All existing tests pass (12/12 minimum)
3. Verify BinanceAccountInfo decodes correctly (use a mock JSON from Binance API docs)
4. Verify RealTradingEngine.execute() calls placeOrder and parses response
5. Verify TradingEngine protocol is implemented by both PaperTradingEngine and RealTradingEngine
6. Verify account sync in runOnce() only runs when engine.isLive
7. Verify DeepSeekSignalClient sends correct API request format
8. Verify EnsembleClient runs both predictions in parallel
9. Verify MarketContext is populated with correct data
10. Verify Order model backward compatible (all new fields optional)
11. Verify SocialSignalAnalyzer uses configurable weights
12. `grep -r "TODO\|FIXME\|HACK\|STUB" toth/` — report count

## DESIGN CONSTRAINTS

- DO NOT modify PaperTradingEngine internals — only extend it with protocol conformance
- DO NOT auto-enable real trading — require explicit `liveTradingEnabled = true` in config
- DO NOT place orders on mainnet in this prompt — testnet only until fully validated
- DeepSeek calls must have a 15-second timeout — LLM inference is slower than XGBoost
- DeepSeek temperature MUST be 0.1 (low) for consistent signals — this is trading, not creative writing
- Account sync failures should NOT halt trading — log warning, continue with cached portfolio
- All new types must be Sendable
- DO NOT modify SQLite schema — exchange order metadata is in-memory only for now
- Social analysis must not break if LunarCrush data is unavailable (graceful fallback to neutral)

## FINAL OUTPUT (REQUIRED)

Provide:
1. Complete list of every file created or modified
2. For each: what changed and why
3. Compilation errors encountered and resolutions
4. Any design decisions not specified in this prompt
5. Current stub/TODO count
6. `swift build` final output
7. Verify TradingEngine protocol: show that both Paper and Real engines compile correctly
8. Recommendation for NEXT prompt (Phase 5 candidates: CoreML on-device model, Feature Store SQLite persistence, Notification system Telegram/Discord, Web Dashboard SSE, Binance Futures USDT-M, Settings UI for all new config params)
```
