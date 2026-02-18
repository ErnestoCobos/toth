# High-Level Architecture

## System Diagram (Text)

```text
SwiftUI App (macOS)
  ├─ UI Layer
  │   ├─ Dashboard / Positions / Orders / Risk / Model / Backtest / Settings
  │   └─ AppState (observable state + orchestration)
  │
  ├─ Application Layer
  │   └─ DependencyContainer (wiring + dependency injection)
  │
  ├─ Domain Layer
  │   ├─ Models: Candle, Order, Trade, Position, Portfolio, Metrics
  │   ├─ RiskManager (position sizing + validations)
  │   ├─ Trading
  │   │   ├─ PaperTradingEngine
  │   │   └─ BacktestEngine (deterministic seed, metrics)
  │   ├─ Features: FeatureEngineering (returns/volatility/RSI/MACD)
  │   ├─ Portfolio: Optimizers (mean-variance / risk parity)
  │   └─ MLInferenceClient (Core ML or Python service)
  │
  ├─ Infrastructure Layer
  │   ├─ Networking
  │   │   ├─ BinanceRESTClient
  │   │   ├─ BinanceWebSocketClient
  │   │   └─ BinanceSigner (HMAC SHA256)
  │   ├─ Storage
  │   │   └─ SQLiteStore (stub)
  │   └─ Utilities
  │       ├─ KeychainStore
  │       ├─ RateLimiter
  │       ├─ SeededRandomNumberGenerator
  │       └─ AppLogger
  │
  └─ External Systems
      ├─ Binance Spot API (REST + WebSocket)
      └─ Optional local ML service (FastAPI /predict)
```

## Folder / Module Structure

```text
toth/
  App/
    AppState.swift
    DependencyContainer.swift
  Config/
    AppConfig.swift
  Domain/Models/
  Features/
  ML/
  Networking/
  Portfolio/
  Risk/
  Storage/
  Trading/
  UI/
  Utilities/
```

## Design Boundaries

- UI never signs requests or handles secrets directly.
- Networking is isolated behind clients and signer.
- Trading engines consume domain models and risk manager; they do not own UI state.
- ML inference is a protocol boundary (Core ML and Python service are swappable).
- Storage is isolated behind `SQLiteStore` interface for replaceability.

## What Is Implemented vs Stubbed

Implemented now:
- Module boundaries and wiring
- Keychain + signer + REST/WebSocket scaffolding
- Paper engine and deterministic backtest metrics
- Core tests for critical correctness points

Stubbed now:
- SQLite persistence implementation
- Complete WebSocket event decoding/publishing
- Advanced strategy orchestration and live execution safeguards
