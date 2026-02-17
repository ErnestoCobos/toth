# toth (macOS Binance Research Trader)

Educational/research macOS app (Apple Silicon) for Binance Spot **paper trading + backtesting**, with ML-driven signals, social filter support (LunarCrush), and strict risk/cost execution gates.

## MVP + Social Status

Implemented in this repo:
- SwiftUI macOS shell with tabs (`Dashboard`, `Positions`, `Orders`, `Risk`, `Model`, `Backtest`, `Settings`).
- Dependency-injected modules (`App`, `Trading`, `Networking`, `Storage`, `Risk`, `ML`, `Features`).
- Binance HMAC signer and REST client (`ticker`, `order`, `exchangeInfo` filters).
- `SQLiteStore` with real persistence + migrations:
  - `candles`
  - `social_metrics_hourly`
  - `orders`
  - `trades`
- `TradingCoordinator` with paper loop lifecycle:
  - `start()`, `stop()`, `runOnce()`
  - data fetch -> feature calc -> ML signal -> execution gate -> filter validation -> paper execution -> persistence
- Cost-aware gate (`ExecutionGate`): blocks orders when edge does not clear costs + threshold.
- Exchange pre-validation (`minNotional`, `stepSize`, `tickSize`).
- LunarCrush integration as **secondary filter** (not primary signal), with freshness handling and stale fallback.
- Feature engineering extended with lagged social features.
- Unit/integration tests for signing, parsing, backtest determinism, SQLite upsert/load, coordinator cycle, LunarCrush parsing/fallback, execution gate, and exchange filters.

## Safety Defaults

- Paper-first (Spot-only).
- Live trading requires explicit risk acknowledgment in UI.
- API keys are stored in macOS Keychain (never plaintext).
- This project is educational/research only (not financial advice).

## Requirements

- macOS (Apple Silicon recommended)
- Xcode 26+

## Build

```bash
xcodebuild -scheme toth -project toth.xcodeproj -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

## Run Tests

```bash
# Unit tests only (fastest, no UI runner signing requirements)
xcodebuild -scheme toth -project toth.xcodeproj -destination 'platform=macOS' -only-testing:tothTests CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test

# Full suite including UI tests (uses ad-hoc signing for test runners)
xcodebuild -scheme toth -project toth.xcodeproj -destination 'platform=macOS' -derivedDataPath /tmp/toth-dd CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='-' DEVELOPMENT_TEAM='' test
```

## Keys (Keychain)

Saved from `Settings` tab:
- `BINANCE_API_KEY`
- `BINANCE_API_SECRET`
- `LUNARCRUSH_API_KEY`

LunarCrush filter is optional. If key is missing, the engine runs with social disabled/fallback behavior.

## Operating Runbook (MVP + Social)

1. Launch app in Xcode (`toth` scheme).
2. Open `Settings` and save keys (at minimum LunarCrush key if you want real social feed).
3. Keep `Paper trading` enabled.
4. Open `Dashboard`:
   - `Run Once` to execute one full cycle.
   - `Start Loop` to run recurring cycles (`1h` by default).
   - `Stop Loop` to halt the engine.
5. Validate telemetry in dashboard:
   - Engine state
   - Social data status
   - Expected cost (bps)
   - Last decision reason
6. Inspect `Positions` and `Orders` tabs after cycles.

## Model Training / Automatic Learning Contract (Current)

Current app contract for Python inference mode:
- Endpoint: `POST http://127.0.0.1:8000/predict`
- Request: `{"features":[...]}`
- Response: `{"signal":"buy"|"sell"|"hold"}`

Current automation boundary:
- The app performs **automatic inference + execution decisions** every cycle.
- Model re-training is external in v1 (train out-of-process, deploy/replace predictor, then app consumes it).

## Safety Checklist Before Any Live Trading Toggle

1. Out-of-sample and regime-diverse backtests.
2. Data leakage/lookahead checks.
3. Exchange filter validation in production-like tests.
4. Cost/slippage sensitivity tests.
5. Dedicated least-privilege keys with IP restrictions.
6. Kill-switch and monitoring ready.

## Project Docs

- `/Users/c0305/Projects/toth/docs/MVP_V1_SCOPE.md`
- `/Users/c0305/Projects/toth/docs/ARCHITECTURE.md`
- `/Users/c0305/Projects/toth/docs/ROADMAP_ISSUES.md`
- `/Users/c0305/Projects/toth/docs/RESEARCH_BASE.md`
