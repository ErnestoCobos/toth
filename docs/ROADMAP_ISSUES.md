# Roadmap + Suggested GitHub Issues

## Phase 1 (Week 1-2): MVP Hardening

1. [P0] Implement `/exchangeInfo` filters and enforce `LOT_SIZE` / `PRICE_FILTER` / `MIN_NOTIONAL` in order builder
2. [P0] Add robust REST error taxonomy (429/418/network/timeouts) with retry/backoff policy
3. [P0] Build deterministic backtest fixtures and golden outputs
4. [P1] Implement SQLite schema + repository methods for candles, orders, trades, positions
5. [P1] Add UI error surfacing and operator event log panel
6. [P1] Add paper-trading orchestration loop (timer + decision + execution + persistence)

## Phase 2 (Week 3-5): Strategy and Data Maturity

1. [P0] Build WebSocket kline parser with reconnect and heartbeat monitoring
2. [P1] Add regime detector (trend/range/volatility) and adaptive frequency policy
3. [P1] Implement walk-forward evaluation and train/validation/test splits
4. [P1] Add slippage model variants (fixed bps, volatility-based, spread proxy)
5. [P2] Add strategy parameter search with reproducible seeds

## Phase 3 (Week 6-8): V1 Operations and Safety

1. [P0] Add pre-live checklist gate and dry-run certification flow
2. [P0] Add circuit breaker controls (max daily loss, drawdown stop, manual kill switch)
3. [P1] Add model versioning + rollback and inference health checks
4. [P1] Add exposure dashboard (symbol, sector proxy, correlation) + optimizer selection
5. [P2] Add exportable reports (backtest summary, trade blotter, risk report)

## Issue Template Suggestions

Use these labels:
- `type:bug`, `type:feature`, `type:test`, `type:docs`
- `area:networking`, `area:trading`, `area:risk`, `area:ui`, `area:ml`, `area:storage`
- `priority:P0|P1|P2`

Acceptance criteria pattern:
1. Deterministic behavior with fixed seed where relevant.
2. Unit tests for edge cases and integration test for happy path.
3. Clear log messages for failures and operator actions.
4. Explicit note of what remains stubbed.
