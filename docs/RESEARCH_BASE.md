# Research Basis (Internet + GitHub)

This document captures external references used to guide defaults and architecture choices.

## 1. Exchange and Execution Constraints

- Binance Spot API request security and signed endpoints:
  - <https://developers.binance.com/docs/binance-spot-api-docs/rest-api/request-security>
- General API behavior and limits:
  - <https://developers.binance.com/docs/binance-spot-api-docs/rest-api/general-api-information>
  - <https://developers.binance.com/docs/binance-spot-api-docs/rest-api/limits>
- Symbol/execution filters:
  - <https://developers.binance.com/docs/binance-spot-api-docs/filters>
- WebSocket market streams:
  - <https://developers.binance.com/docs/binance-spot-api-docs/web-socket-streams>
- Spot testnet:
  - <https://developers.binance.com/docs/binance-spot-api-docs/testnet>

Why this matters:
- Order sizing must respect exchange filters to avoid preventable rejects.
- Rate limit handling and signed request correctness are non-negotiable for stability.

## 2. Math/Quant Foundations

- Long-horizon trend-following evidence:
  - AQR, "A Century of Evidence on Trend-Following Investing"
  - <https://www.aqr.com/Insights/Research/White-Papers/A-Century-of-Evidence-on-Trend-Following-Investing>
- Overfitting risk in strategy selection:
  - "The Probability of Backtest Overfitting" (SSRN)
  - <https://papers.ssrn.com/sol3/papers.cfm?abstract_id=2326253>
- Portfolio optimization implementation references:
  - PyPortfolioOpt documentation (mean-variance, risk models)
  - <https://pyportfolioopt.readthedocs.io/en/latest/>

Why this matters:
- Use robust baselines (trend + risk controls), then validate with anti-overfitting practices.
- Keep optimizer constraints explicit (max weights, no leverage by default).

## 3. GitHub Implementations Reviewed

- Freqtrade (open-source crypto bot framework):
  - <https://github.com/freqtrade/freqtrade>
  - docs: lookahead-bias analysis and strategy checks
  - <https://www.freqtrade.io/en/stable/lookahead-analysis/>
- vectorbt (fast backtesting/research framework):
  - <https://github.com/polakowo/vectorbt>
- Hummingbot (market making/execution automation):
  - <https://github.com/hummingbot/hummingbot>

Why this matters:
- Mature projects converge on the same concerns: data quality, bias checks, execution/risk guardrails, and reproducibility.

## 4. Practical Conclusion for This Project

Default architecture should remain:
1. Spot-first paper trading with strict risk constraints.
2. Deterministic backtests and anti-bias checks before any live toggle.
3. Hybrid signals (simple TA baseline + ML override/confirmation).
4. Constraint-aware optimizer and explicit execution limits.
