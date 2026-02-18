# PROMPT 04 — Real Portfolio Optimization + Trailing Stop-Loss + Python ML Pipeline

> Ejecutar con: `claude --dangerously-skip-permissions`

---

```
# TOTH — EXECUTE PROMPT 04: Portfolio Optimization, Trailing SL, Python ML Pipeline

This is a continuation of the Toth Trading Terminal. Prompts 01-03 are complete:
- P01: WebSocket streaming, REST retry/backoff, rate limiter (1200 tokens), historical download
- P02: Bug fixes (market equity, sticky circuit breakers, deterministic backtest), SL/TP exit logic (Phase 0), Dashboard polish (HALTED banner, Daily P&L, Live DD)
- P03: Regime detection (ADX/ATR → MarketRegime 5 states), structured AuditLogger actor (JSON-lines + file rotation), walk-forward validation (anchored/rolling), regime-aware backtest breakdown
- BUILD SUCCEEDED, 12/12 tests pass, 0 stubs

## STEP 0: READ CURRENT STATE (mandatory — DO NOT SKIP)

Before making ANY changes, read these files to understand what exists. Some of them WILL be modified in this prompt:

### Must Read (will be modified)
- toth/Portfolio/PortfolioOptimizer.swift (43 lines — MeanVarianceOptimizer + RiskParityOptimizer, BOTH return equal weights, ignore the `returns` parameter entirely)
- toth/Trading/TradingCoordinator.swift (~625 lines — Phase 0 SL/TP exits at lines 204-264 use FIXED stopLossPct/takeProfitPct from config; `suggestedQuantity()` does NOT use portfolio optimizer weights)
- toth/ML/MLInferenceClient.swift (30 lines — CoreMLInferenceClient returns .hold stub; PythonServiceClient makes POST to localhost:8000/predict)
- toth/Trading/ExecutionGate.swift (47 lines — reason strings are in Spanish, should be English)
- toth/Config/AppConfig.swift (96 lines — stopLossPct=0.02, takeProfitPct=0.04, pythonServiceURL="http://127.0.0.1:8000")
- toth/Domain/Models/Position.swift (~15 lines — symbol, quantity, averagePrice, unrealizedPnl — NO trailing stop fields)

### Must Read (context, not modified)
- toth/Utilities/TechnicalIndicators.swift (~326 lines — has ATR, ADX, EMA, RSI, MACD, volatility, Wilder smoothing)
- toth/Features/RegimeDetector.swift (~85 lines — classify() returns MarketRegime)
- toth/Domain/Models/MarketRegime.swift (11 lines — enum with 5 cases, CaseIterable)
- toth/Domain/Models/Portfolio.swift (23 lines — cashUSDT, positions, equityUSDT, marketEquity(prices:))
- toth/App/DependencyContainer.swift (~80 lines — all wiring)
- toth/App/AppState.swift — published properties, coordinator event binding
- toth/Features/FeatureEngineering.swift — 6-feature vector (return, vol, rsi, macd, socialLag1, socialLag3)

---

## TASK 1: REAL PORTFOLIO OPTIMIZATION (~200 lines, rewrite + new)

### WHAT THIS IS:
Replace the equal-weight stubs with actual portfolio optimization. MeanVarianceOptimizer computes covariance matrix and finds weights that maximize risk-adjusted return. RiskParityOptimizer equalizes risk contribution across assets.

### 1.1: Implement MeanVarianceOptimizer using Accelerate

Rewrite `toth/Portfolio/PortfolioOptimizer.swift`. The optimizer takes historical return series and outputs optimal weights per symbol.

**MeanVarianceOptimizer** — Minimum Variance Portfolio (simplified Markowitz):

```swift
import Foundation
import Accelerate

protocol PortfolioOptimizer {
    func optimize(returns: [[Double]], symbols: [String]) -> PortfolioWeights
}

struct MeanVarianceOptimizer: PortfolioOptimizer {
    let maxPositionPct: Decimal
    let minWeightPct: Double  // Minimum weight to avoid dust allocations (e.g., 0.02 = 2%)

    init(maxPositionPct: Decimal, minWeightPct: Double = 0.02) {
        self.maxPositionPct = maxPositionPct
        self.minWeightPct = minWeightPct
    }

    func optimize(returns: [[Double]], symbols: [String]) -> PortfolioWeights {
        guard !symbols.isEmpty else { return PortfolioWeights(weightsBySymbol: [:]) }
        let n = symbols.count

        // Fallback for single asset or insufficient data
        guard n > 1, returns.allSatisfy({ $0.count >= 30 }) else {
            return equalWeights(symbols: symbols)
        }

        // Step 1: Compute covariance matrix (n x n)
        let covMatrix = computeCovarianceMatrix(returns: returns)

        // Step 2: Minimum variance weights using inverse-variance heuristic
        // For small portfolios (≤10 assets), exact inverse-variance is close to optimal
        // without needing a full quadratic optimizer
        var invVariances = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let variance = covMatrix[i * n + i]  // diagonal = variance of asset i
            invVariances[i] = variance > 1e-12 ? (1.0 / variance) : 0
        }

        let totalInvVar = invVariances.reduce(0, +)
        guard totalInvVar > 0 else { return equalWeights(symbols: symbols) }

        // Normalize to sum=1, then apply caps
        var weights = invVariances.map { $0 / totalInvVar }

        // Apply max position cap
        let maxWeight = NSDecimalNumber(decimal: maxPositionPct).doubleValue
        var capped = false
        for i in 0..<n {
            if weights[i] > maxWeight {
                weights[i] = maxWeight
                capped = true
            }
            if weights[i] < minWeightPct {
                weights[i] = 0  // Remove dust allocations
            }
        }

        // Renormalize after capping
        if capped || weights.contains(0) {
            let total = weights.reduce(0, +)
            if total > 0 {
                weights = weights.map { $0 / total }
            } else {
                return equalWeights(symbols: symbols)
            }
        }

        var result: [String: Double] = [:]
        for (i, symbol) in symbols.enumerated() {
            if weights[i] > 0 {
                result[symbol] = weights[i]
            }
        }
        return PortfolioWeights(weightsBySymbol: result)
    }

    /// Compute n×n covariance matrix from return series using Accelerate.
    /// returns[i] is the return series for asset i (all same length).
    private func computeCovarianceMatrix(returns: [[Double]]) -> [Double] {
        let n = returns.count
        let T = returns[0].count  // number of observations

        // Compute means
        var means = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var sum = 0.0
            vDSP_sveD(returns[i], 1, &sum, vDSP_Length(T))
            means[i] = sum / Double(T)
        }

        // Compute demeaned series
        var demeaned = [[Double]](repeating: [Double](repeating: 0, count: T), count: n)
        for i in 0..<n {
            var negMean = -means[i]
            vDSP_vsaddD(returns[i], 1, &negMean, &demeaned[i], 1, vDSP_Length(T))
        }

        // Compute covariance: cov[i,j] = (demeaned[i] · demeaned[j]) / (T - 1)
        var covMatrix = [Double](repeating: 0, count: n * n)
        let denom = Double(max(1, T - 1))
        for i in 0..<n {
            for j in i..<n {
                var dotProduct = 0.0
                vDSP_dotprD(demeaned[i], 1, demeaned[j], 1, &dotProduct, vDSP_Length(T))
                let cov = dotProduct / denom
                covMatrix[i * n + j] = cov
                covMatrix[j * n + i] = cov  // Symmetric
            }
        }
        return covMatrix
    }

    private func equalWeights(symbols: [String]) -> PortfolioWeights {
        let w = 1.0 / Double(symbols.count)
        let maxW = NSDecimalNumber(decimal: maxPositionPct).doubleValue
        var weights: [String: Double] = [:]
        for s in symbols { weights[s] = min(w, maxW) }
        let total = weights.values.reduce(0, +)
        if total > 0, abs(total - 1.0) > 1e-9 {
            for s in symbols { weights[s] = (weights[s] ?? 0) / total }
        }
        return PortfolioWeights(weightsBySymbol: weights)
    }
}
```

**RiskParityOptimizer** — Equal risk contribution (inverse-volatility weighting):

```swift
struct RiskParityOptimizer: PortfolioOptimizer {
    func optimize(returns: [[Double]], symbols: [String]) -> PortfolioWeights {
        guard !symbols.isEmpty else { return PortfolioWeights(weightsBySymbol: [:]) }
        let n = symbols.count

        guard n > 1, returns.allSatisfy({ $0.count >= 30 }) else {
            let w = 1.0 / Double(n)
            return PortfolioWeights(weightsBySymbol: Dictionary(uniqueKeysWithValues: symbols.map { ($0, w) }))
        }

        // Compute per-asset volatility (stddev of returns)
        var vols = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var mean: Double = 0
            var stddev: Double = 0
            vDSP_normalizeD(returns[i], 1, nil, 1, &mean, &stddev, vDSP_Length(returns[i].count))
            vols[i] = stddev > 1e-12 ? stddev : 1e-12
        }

        // Inverse-vol weights: w_i = (1/vol_i) / sum(1/vol_j)
        let invVols = vols.map { 1.0 / $0 }
        let totalInvVol = invVols.reduce(0, +)
        guard totalInvVol > 0 else {
            let w = 1.0 / Double(n)
            return PortfolioWeights(weightsBySymbol: Dictionary(uniqueKeysWithValues: symbols.map { ($0, w) }))
        }

        let weights = invVols.map { $0 / totalInvVol }
        var result: [String: Double] = [:]
        for (i, symbol) in symbols.enumerated() {
            result[symbol] = weights[i]
        }
        return PortfolioWeights(weightsBySymbol: result)
    }
}
```

### 1.2: Integrate optimizer weights into TradingCoordinator

The optimizer should be used in the trading cycle to determine how much of the portfolio to allocate per symbol.

Add optimizer as dependency to TradingCoordinator:
```swift
private let optimizer: PortfolioOptimizer
```

In `init()`, add parameter:
```swift
optimizer: PortfolioOptimizer? = nil
```
Store it: `self.optimizer = optimizer ?? MeanVarianceOptimizer(maxPositionPct: config.maxPositionPct)`

**Compute weights ONCE per cycle**, after Phase 1 analysis (before Phase 2 execution):

```swift
// After analyses are computed, before sequential execution:
// Gather return series from candles loaded during analysis
let symbolReturns: [[Double]] = analyses.map { analysis in
    TechnicalIndicators.returnSeries(closes: analysis.candles.map(\.close))
}
let portfolioWeights = optimizer.optimize(
    returns: symbolReturns,
    symbols: analyses.map(\.symbol)
)
```

Then in `suggestedQuantity()`, add a `weight` parameter and use it:

```swift
private func suggestedQuantity(
    symbol: String,
    side: OrderSide,
    price: Double,
    filters: ExchangeSymbolFilters,
    weight: Double = 1.0  // Portfolio weight (0-1) from optimizer
) -> Double {
    guard price > 0 else { return 0 }
    let equity = NSDecimalNumber(decimal: inMemoryPortfolio.equityUSDT).doubleValue
    let minNotional = max(filters.minNotional, NSDecimalNumber(decimal: config.minNotionalUSDT).doubleValue)

    // Weight-adjusted target: use optimizer weight instead of flat perTradeRiskPct
    let baseTarget = equity * NSDecimalNumber(decimal: config.perTradeRiskPct).doubleValue
    let weightedTarget = max(minNotional * 1.1, baseTarget * weight * Double(config.tradingSymbols.count))
    // ... rest of sizing logic using weightedTarget instead of targetNotional
}
```

Pass the weight during Phase 2 execution:
```swift
let weight = portfolioWeights.weightsBySymbol[symbol] ?? 0
let quantity = suggestedQuantity(symbol: symbol, side: side, price: normalizedPrice, filters: filters, weight: weight)
```

### 1.3: Wire optimizer in DependencyContainer

```swift
self.tradingCoordinator = TradingCoordinator(
    config: config,
    marketClient: restClient,
    socialClient: lunarCrushClient,
    mlClient: mlClient,
    store: store,
    paperEngine: paperEngine,
    riskState: riskState,
    optimizer: optimizer  // <-- NEW
)
```

### 1.4: Add optimizer choice to AppConfig

```swift
enum OptimizerMode: String, Sendable, CaseIterable {
    case meanVariance
    case riskParity
    case equalWeight
}

var optimizerMode: OptimizerMode = .meanVariance
```

After Task 1: run `swift build` and verify zero errors.

---

## TASK 2: TRAILING STOP-LOSS + DYNAMIC SL/TP (~150 lines)

### WHAT THIS IS:
Replace fixed SL/TP with a trailing stop that locks in profits as the price moves in favor, plus volatility-adjusted SL/TP levels so high-volatility assets get wider stops (fewer false exits) and low-volatility assets get tighter stops.

### 2.1: Add trailing stop fields to Position

Modify `toth/Domain/Models/Position.swift`:

```swift
struct Position: Identifiable, Hashable, Sendable {
    let id: UUID
    let symbol: String
    var quantity: Double
    var averagePrice: Double
    var unrealizedPnl: Double
    var highWaterMark: Double     // NEW: highest price seen since entry (for trailing stop)
    var entryATR: Double          // NEW: ATR at time of entry (for volatility-adjusted stops)

    init(symbol: String, quantity: Double, averagePrice: Double, unrealizedPnl: Double = 0,
         highWaterMark: Double? = nil, entryATR: Double = 0) {
        self.id = UUID()
        self.symbol = symbol
        self.quantity = quantity
        self.averagePrice = averagePrice
        self.unrealizedPnl = unrealizedPnl
        self.highWaterMark = highWaterMark ?? averagePrice
        self.entryATR = entryATR
    }
}
```

### 2.2: Add trailing stop config parameters to AppConfig

```swift
// Trailing Stop
var trailingStopEnabled: Bool = true
var trailingStopATRMultiplier: Double = 2.0  // SL distance = entryATR * multiplier
var takeProfitATRMultiplier: Double = 4.0    // TP distance = entryATR * multiplier
var minTrailingStopPct: Double = 0.01        // Floor: at least 1% stop regardless of ATR
var maxTrailingStopPct: Double = 0.08        // Ceiling: no wider than 8%
```

### 2.3: Rewrite Phase 0 SL/TP in TradingCoordinator

Replace the fixed SL/TP logic with trailing + volatility-adjusted:

```swift
// Phase 0: Check open positions for SL/TP exits with trailing stop
for i in 0..<inMemoryPortfolio.positions.count {
    let position = inMemoryPortfolio.positions[i]
    guard position.quantity > 0 else { continue }

    do {
        let ticker = try await marketClient.fetchPriceTicker(symbol: position.symbol)
        guard let currentPrice = Double(ticker.price), currentPrice > 0 else { continue }

        // Update high water mark (trailing)
        if currentPrice > inMemoryPortfolio.positions[i].highWaterMark {
            inMemoryPortfolio.positions[i].highWaterMark = currentPrice
        }
        let hwm = inMemoryPortfolio.positions[i].highWaterMark

        // Compute dynamic SL/TP levels
        let slDistance: Double
        let tpDistance: Double

        if config.trailingStopEnabled, position.entryATR > 0 {
            // ATR-based: distance = ATR * multiplier, clamped to min/max %
            let atrSLPct = (position.entryATR * config.trailingStopATRMultiplier) / position.averagePrice
            let atrTPPct = (position.entryATR * config.takeProfitATRMultiplier) / position.averagePrice
            slDistance = atrSLPct.clamped(to: config.minTrailingStopPct...config.maxTrailingStopPct)
            tpDistance = atrTPPct.clamped(to: config.minTrailingStopPct...0.20)  // TP max 20%
        } else {
            // Fallback to fixed config percentages
            slDistance = NSDecimalNumber(decimal: config.stopLossPct).doubleValue
            tpDistance = NSDecimalNumber(decimal: config.takeProfitPct).doubleValue
        }

        // Trailing SL: computed from high water mark (not entry price)
        let trailingSLPrice = hwm * (1.0 - slDistance)
        // TP: computed from entry price
        let tpPrice = position.averagePrice * (1.0 + tpDistance)

        var exitReason: String?
        if currentPrice <= trailingSLPrice {
            let profitFromEntry = ((hwm - position.averagePrice) / position.averagePrice) * 100
            exitReason = "Trailing SL triggered at \(f2(currentPrice)) (HWM: \(f2(hwm)), trail: \(f2(trailingSLPrice)), locked \(f2(profitFromEntry))% profit)"
        } else if currentPrice >= tpPrice {
            exitReason = "Take-profit at \(f2(currentPrice)) (TP: \(f2(tpPrice)))"
        }

        // ... rest of exit execution (same as current Phase 0)
    }
}

// Helper at bottom of file:
private func f2(_ v: Double) -> String { String(format: "%.2f", v) }
```

### 2.4: Record ATR at position entry time

In `executeAnalysis()` (Phase 2), when a BUY order is executed and position is created, compute ATR from the analysis candles and set it on the new position:

```swift
if let execution = paperEngine.execute(...) {
    inMemoryPortfolio = execution.0

    // Set ATR on newly created position for trailing stop
    if side == .buy {
        let highs = analysis.candles.map(\.high)
        let lows = analysis.candles.map(\.low)
        let closes = analysis.candles.map(\.close)
        let atrValues = TechnicalIndicators.atrSeries(highs: highs, lows: lows, closes: closes)
        let currentATR = atrValues.last ?? 0

        if let idx = inMemoryPortfolio.positions.firstIndex(where: { $0.symbol == symbol }) {
            inMemoryPortfolio.positions[idx].entryATR = currentATR
            inMemoryPortfolio.positions[idx].highWaterMark = normalizedPrice
        }
    }
    // ... persist order/trade
}
```

### 2.5: Update StateExporter and UI

In PositionDTO, add:
```swift
let trailingStopPrice: Double  // Current trailing SL level (hwm * (1 - distance))
let highWaterMark: Double
```

In PositionsView, show trailing stop info:
- "Trail SL" column showing current trailing stop level
- "HWM" column showing highest price since entry
- Color-code: green if price > entry (trailing protecting profits), red if price < entry

### 2.6: Update PaperTradingEngine if needed

Verify that `PaperTradingEngine.execute()` preserves position fields when updating quantity/avgPrice. If it creates a new Position struct, ensure `highWaterMark` and `entryATR` are carried over for position additions (averaging up).

After Task 2: run `swift build` and verify zero errors.

---

## TASK 3: PYTHON ML TRAINING PIPELINE (~300 lines, new directory)

### WHAT THIS IS:
Create a minimal but functional Python ML inference server that the Swift app can call via PythonServiceClient. This is NOT a full training pipeline — it's a lightweight FastAPI server that:
1. Accepts the 6-feature vector from Toth
2. Runs inference through a pre-trained model (XGBoost or LightGBM)
3. Returns buy/sell/hold signal
4. Ships with a synthetic model for immediate testing

### 3.1: Create toth-ml/ directory structure

```
toth-ml/
├── requirements.txt
├── server.py           # FastAPI inference server
├── train.py           # Model training script (offline)
├── model/
│   └── .gitkeep       # Models stored here after training
└── README.md          # Setup instructions
```

### 3.2: requirements.txt

```
fastapi==0.115.0
uvicorn[standard]==0.32.0
xgboost==2.1.0
numpy==2.1.0
pandas==2.2.0
scikit-learn==1.5.0
joblib==1.4.0
```

### 3.3: server.py — FastAPI inference server

```python
"""
Toth ML Inference Server
Accepts 6-feature vectors, returns buy/sell/hold signals.
Runs on http://127.0.0.1:8000 (matches AppConfig.pythonServiceURL)

Usage:
    cd toth-ml && pip install -r requirements.txt
    uvicorn server:app --host 127.0.0.1 --port 8000
"""
import os
import logging
from pathlib import Path
from contextlib import asynccontextmanager

import numpy as np
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, field_validator
import joblib

logger = logging.getLogger("toth-ml")

# --- Models ---

class PredictRequest(BaseModel):
    features: list[float]

    @field_validator("features")
    @classmethod
    def validate_features(cls, v):
        if len(v) != 6:
            raise ValueError(f"Expected 6 features, got {len(v)}")
        if any(np.isnan(x) or np.isinf(x) for x in v):
            raise ValueError("Features must be finite numbers")
        return v

class PredictResponse(BaseModel):
    signal: str  # "buy" | "sell" | "hold"
    confidence: float  # 0-1
    probabilities: dict[str, float]  # per-class probabilities

class HealthResponse(BaseModel):
    status: str
    model_loaded: bool
    model_type: str | None
    feature_count: int

# --- App ---

MODEL_DIR = Path(__file__).parent / "model"
_model = None
_model_type = None

@asynccontextmanager
async def lifespan(app: FastAPI):
    global _model, _model_type
    model_path = MODEL_DIR / "model.joblib"
    if model_path.exists():
        _model = joblib.load(model_path)
        _model_type = type(_model).__name__
        logger.info(f"Loaded model: {_model_type} from {model_path}")
    else:
        logger.warning(f"No model found at {model_path}. Using threshold-based fallback.")
        _model = None
        _model_type = "fallback"
    yield

app = FastAPI(title="Toth ML Server", version="0.1.0", lifespan=lifespan)

SIGNAL_MAP = {0: "sell", 1: "hold", 2: "buy"}
SIGNAL_REVERSE = {"sell": 0, "hold": 1, "buy": 2}

@app.post("/predict", response_model=PredictResponse)
async def predict(req: PredictRequest):
    features = np.array(req.features).reshape(1, -1)

    if _model is not None:
        try:
            proba = _model.predict_proba(features)[0]  # [P(sell), P(hold), P(buy)]
            pred_idx = int(np.argmax(proba))
            signal = SIGNAL_MAP[pred_idx]
            confidence = float(proba[pred_idx])
            probabilities = {
                "sell": float(proba[0]),
                "hold": float(proba[1]),
                "buy": float(proba[2])
            }
        except Exception as e:
            logger.error(f"Model inference failed: {e}")
            raise HTTPException(status_code=500, detail=str(e))
    else:
        # Fallback: momentum + RSI threshold-based signal
        # features = [return, volatility, rsi, macd, socialLag1, socialLag3]
        ret, vol, rsi, macd, social1, social3 = req.features
        score = (ret * 100) + (macd * 50) + ((social1 + social3) * 10) - (vol * 30)

        if rsi < 30 and score > 0:
            signal, confidence = "buy", min(0.7, 0.5 + abs(score) / 100)
        elif rsi > 70 and score < 0:
            signal, confidence = "sell", min(0.7, 0.5 + abs(score) / 100)
        else:
            signal, confidence = "hold", 0.6

        probabilities = {"sell": 0.0, "hold": 0.0, "buy": 0.0}
        probabilities[signal] = confidence
        remaining = 1.0 - confidence
        for k in probabilities:
            if k != signal:
                probabilities[k] = remaining / 2

    return PredictResponse(signal=signal, confidence=confidence, probabilities=probabilities)

@app.get("/health", response_model=HealthResponse)
async def health():
    return HealthResponse(
        status="ok",
        model_loaded=_model is not None,
        model_type=_model_type,
        feature_count=6
    )
```

### 3.4: train.py — Offline model training script

```python
"""
Toth ML Model Training
Trains XGBoost classifier on historical feature data.

Usage:
    python train.py --data features.csv --output model/model.joblib

The features.csv should have columns:
    return, volatility, rsi, macd, social_lag1, social_lag3, label
Where label is: 0=sell, 1=hold, 2=buy

For initial testing, generates synthetic data if --data not provided.
"""
import argparse
import logging
from pathlib import Path

import numpy as np
import pandas as pd
import joblib
from sklearn.model_selection import TimeSeriesSplit
from sklearn.metrics import classification_report, accuracy_score
from xgboost import XGBClassifier

logger = logging.getLogger("toth-train")

FEATURE_COLS = ["return", "volatility", "rsi", "macd", "social_lag1", "social_lag3"]

def generate_synthetic_data(n_samples: int = 5000, seed: int = 42) -> pd.DataFrame:
    """Generate synthetic feature data that mimics crypto market patterns."""
    rng = np.random.default_rng(seed)

    # Simulate returns with fat tails (Student-t)
    returns = rng.standard_t(df=5, size=n_samples) * 0.02
    volatility = np.abs(rng.normal(0.03, 0.015, n_samples))
    rsi = rng.uniform(10, 90, n_samples)
    macd = rng.normal(0, 0.005, n_samples)
    social_lag1 = rng.uniform(-1, 1, n_samples)
    social_lag3 = rng.uniform(-1, 1, n_samples)

    # Generate labels based on simple rules with noise
    labels = np.ones(n_samples, dtype=int)  # default: hold

    buy_mask = (returns > 0.005) & (rsi < 65) & (macd > 0)
    sell_mask = (returns < -0.005) & (rsi > 35) & (macd < 0)

    labels[buy_mask] = 2   # buy
    labels[sell_mask] = 0  # sell

    # Add noise: flip 15% of labels
    noise_idx = rng.choice(n_samples, size=int(0.15 * n_samples), replace=False)
    labels[noise_idx] = rng.integers(0, 3, size=len(noise_idx))

    return pd.DataFrame({
        "return": returns,
        "volatility": volatility,
        "rsi": rsi,
        "macd": macd,
        "social_lag1": social_lag1,
        "social_lag3": social_lag3,
        "label": labels
    })


def train_model(df: pd.DataFrame, output_path: Path):
    X = df[FEATURE_COLS].values
    y = df["label"].values

    # Time-series cross-validation (no shuffling — respects temporal order)
    tscv = TimeSeriesSplit(n_splits=5)

    model = XGBClassifier(
        n_estimators=200,
        max_depth=4,
        learning_rate=0.05,
        subsample=0.8,
        colsample_bytree=0.8,
        min_child_weight=5,
        objective="multi:softprob",
        num_class=3,
        eval_metric="mlogloss",
        use_label_encoder=False,
        random_state=42,
        n_jobs=-1
    )

    # Evaluate with time-series CV
    cv_scores = []
    for fold, (train_idx, val_idx) in enumerate(tscv.split(X)):
        X_train, X_val = X[train_idx], X[val_idx]
        y_train, y_val = y[train_idx], y[val_idx]

        model.fit(X_train, y_train, eval_set=[(X_val, y_val)], verbose=False)
        val_pred = model.predict(X_val)
        acc = accuracy_score(y_val, val_pred)
        cv_scores.append(acc)
        print(f"  Fold {fold + 1}: accuracy = {acc:.4f}")

    print(f"\n  Mean CV Accuracy: {np.mean(cv_scores):.4f} ± {np.std(cv_scores):.4f}")

    # Final training on all data
    model.fit(X, y, verbose=False)

    # Save model
    output_path.parent.mkdir(parents=True, exist_ok=True)
    joblib.dump(model, output_path)
    print(f"\n  Model saved to {output_path}")

    # Feature importance
    importance = dict(zip(FEATURE_COLS, model.feature_importances_))
    print("\n  Feature Importance:")
    for feat, imp in sorted(importance.items(), key=lambda x: -x[1]):
        print(f"    {feat}: {imp:.4f}")


def main():
    parser = argparse.ArgumentParser(description="Toth ML Model Training")
    parser.add_argument("--data", type=str, help="Path to features CSV")
    parser.add_argument("--output", type=str, default="model/model.joblib")
    parser.add_argument("--synthetic-samples", type=int, default=5000)
    args = parser.parse_args()

    if args.data:
        print(f"Loading data from {args.data}")
        df = pd.read_csv(args.data)
    else:
        print(f"Generating {args.synthetic_samples} synthetic samples for initial model...")
        df = generate_synthetic_data(n_samples=args.synthetic_samples)

    print(f"\n  Dataset: {len(df)} samples")
    print(f"  Label distribution: {dict(df['label'].value_counts().sort_index())}")
    print(f"\nTraining XGBoost classifier...")

    train_model(df, Path(args.output))


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO)
    main()
```

### 3.5: Create README.md for toth-ml

```markdown
# Toth ML Server

Lightweight ML inference server for the Toth Trading Terminal.

## Quick Start

```bash
cd toth-ml
pip install -r requirements.txt

# Train initial model (synthetic data)
python train.py

# Start server
uvicorn server:app --host 127.0.0.1 --port 8000
```

## API

### POST /predict
```json
{"features": [0.01, 0.03, 45.0, 0.002, 0.5, 0.3]}
```
Response:
```json
{"signal": "buy", "confidence": 0.72, "probabilities": {"sell": 0.1, "hold": 0.18, "buy": 0.72}}
```

### GET /health
Returns server status and model info.

## Feature Vector (order matters!)
| Index | Feature | Description |
|-------|---------|-------------|
| 0 | return | Period-over-period return |
| 1 | volatility | (High-Low)/Close |
| 2 | rsi | RSI-14 |
| 3 | macd | EMA(12) - EMA(26) |
| 4 | social_lag1 | Social composite score @ -1hr |
| 5 | social_lag3 | Social composite avg @ -3hrs |
```

### 3.6: Enhance PythonServiceClient with confidence

Update `MLInferenceClient.swift` to support confidence:

```swift
protocol MLInferenceClient {
    func predict(features: FeatureVector) async throws -> MLPrediction
}

struct MLPrediction: Sendable, Hashable {
    let signal: MLSignal
    let confidence: Double  // 0-1
}
```

Update PythonServiceClient to parse the new response format:
```swift
struct PythonServiceClient: MLInferenceClient {
    let baseURL: URL

    func predict(features: FeatureVector) async throws -> MLPrediction {
        var request = URLRequest(url: baseURL.appendingPathComponent("predict"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["features": Array(features.values)]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            return MLPrediction(signal: .hold, confidence: 0)
        }
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let signalStr = decoded?["signal"] as? String ?? "hold"
        let confidence = decoded?["confidence"] as? Double ?? 0
        let signal = MLSignal(rawValue: signalStr) ?? .hold
        return MLPrediction(signal: signal, confidence: confidence)
    }
}
```

Update CoreMLInferenceClient:
```swift
struct CoreMLInferenceClient: MLInferenceClient {
    func predict(features: FeatureVector) async throws -> MLPrediction {
        return MLPrediction(signal: .hold, confidence: 0)
    }
}
```

IMPORTANT: Update ALL callers of `mlClient.predict()` — currently in TradingCoordinator.analyzeSymbol() — to use `.signal` from the new MLPrediction type. The confidence can be used to modulate edge:

```swift
let prediction = try await mlClient.predict(features: features)
guard prediction.signal != .hold else { return nil }

// Confidence-weighted edge: higher confidence → stronger edge signal
let confidenceMultiplier = 0.5 + (prediction.confidence * 0.5)  // Range: 0.5 - 1.0
```

Use `confidenceMultiplier` in `estimateEdgeBps` or pass it through.

After Task 3: run `swift build` and verify zero errors. DO NOT try to run the Python server — just ensure the Swift code compiles.

---

## TASK 4: FIX EXECUTIONGATE SPANISH STRINGS (~5 lines)

Replace the Spanish strings in `toth/Trading/ExecutionGate.swift`:

Line 34: `"Edge neto positivo..."` → `"Positive net edge (\(String(format: "%.2f", netEdge)) bps)"`
Line 36: `"Bloqueado: edge neto..."` → `"Blocked: net edge \(String(format: "%.2f", netEdge)) bps < minimum \(String(format: "%.2f", requiredNet)) bps"`

After Task 4: run `swift build` and verify zero errors.

---

## VERIFICATION CHECKLIST

1. `swift build` — zero errors, zero warnings
2. All existing tests pass (12/12 minimum)
3. Verify MeanVarianceOptimizer produces non-equal weights for assets with different volatilities:
   - Create test: 3 assets, asset 1 low vol, asset 2 medium vol, asset 3 high vol
   - Verify: weight(asset1) > weight(asset2) > weight(asset3) (inverse-variance)
4. Verify RiskParityOptimizer produces inverse-vol weights
5. Verify trailing stop updates highWaterMark when price increases
6. Verify trailing SL is computed from HWM, not entry price
7. Verify ATR is recorded on position entry
8. Verify PythonServiceClient parses new response format (signal + confidence)
9. Verify backward compatibility: CoreMLInferenceClient returns MLPrediction
10. Verify ExecutionGate strings are now in English
11. Verify toth-ml/ directory exists with server.py, train.py, requirements.txt
12. `grep -r "TODO\|FIXME\|HACK\|STUB" toth/` — report count
13. Verify all SymbolDecision construction sites include regime field

## DESIGN CONSTRAINTS

- DO NOT change the MLSignal enum (buy, sell, hold) — it's used everywhere
- DO NOT modify SQLite schema — Position trailing fields are in-memory only (not persisted to DB)
- DO NOT start or run the Python server — just create the files
- DO NOT modify BacktestEngine — trailing stop is LIVE TRADING ONLY (backtest uses fixed SL for reproducibility)
- DO NOT remove any existing AppConfig properties — only add new ones
- Keep PaperTradingEngine.execute() signature unchanged
- All new types must be Sendable and Hashable where appropriate
- The optimizer MUST fallback to equal weights if insufficient data (< 30 return observations)

## FINAL OUTPUT (REQUIRED)

Provide:
1. Complete list of every file created or modified
2. For each: what changed and why
3. Compilation errors encountered and resolutions
4. Any design decisions not specified in this prompt
5. Current stub/TODO count
6. `swift build` final output
7. Test output for optimizer weights (show computed weights for 3 test assets)
8. Recommendation for NEXT prompt (Phase 4 candidates: CoreML on-device model, Feature Store with SQLite persistence, Notification system Telegram/Discord, Binance Futures USDT-M support, Web Dashboard SSE enhancements)
```
