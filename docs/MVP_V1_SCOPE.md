# MVP (2 Weeks) and V1 (6-8 Weeks)

## Locked Defaults (from current requirements)

- Exchange: Binance Spot (futures-ready architecture, spot-only behavior now)
- Quote currency: USDT pairs
- Starting capital (paper): 100 USDT
- Risk-first defaults: max position 10%, per-trade risk 1%, max daily loss 2%, max drawdown 10%
- Execution priority: paper mode by default, explicit live-trading acknowledgment required
- Signal mode: hybrid (TA + ML-ready interface)

## MVP Scope (2 Weeks)

1. Stable paper-trading loop on selected USDT universe.
2. Deterministic backtest engine with:
- Seeded runs
- Return, Sharpe, max drawdown, win-rate metrics
3. Binance integration baseline:
- HMAC signing
- Public ticker access
- Authenticated order endpoint contract
4. Risk gates:
- Min notional
- Max position %
- Live toggle gated by user acknowledgment
5. Basic UI workflows:
- Dashboard + Positions + Orders + Risk + Backtest + Settings
6. Quality baseline:
- Unit/integration tests for signing, response parsing, backtest determinism
- README + architecture docs

## V1 Scope (6-8 Weeks)

1. Data/Execution robustness:
- Full WebSocket kline ingestion
- SQLite persistence for candles/trades/orders
- Exchange filter compliance (`tickSize`, `stepSize`, `minNotional`)
- Retry/backoff for rate-limit and transient failures
2. Strategy maturity:
- Regime detection (trend/range/high-volatility)
- Adaptive decision frequency by regime
- Feature expansion (RSI/MACD/volatility + optional order book features)
3. ML production path:
- Training pipeline + experiment tracking
- Model versioning
- Core ML packaging or Python service SLA + health checks
4. Portfolio/risk improvements:
- Mean-variance + risk parity selectable optimizer
- Portfolio-level drawdown throttles and circuit breakers
- Symbol exposure caps and correlation-aware allocation
5. Operational controls:
- Structured logging and audit trail
- Alerting hooks
- Operator runbook for failover/kill-switch

## Out of Scope (for now)

- Leveraged futures trading
- High-frequency market making
- Automated live trading without explicit operator control
