import SwiftUI

struct RiskView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                HStack {
                    Text("Risk Controls")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                    Spacer()
                }

                // Live trading warning banner
                if appState.isLiveTradingEnabled {
                    warningBanner
                }

                HStack(spacing: 16) {
                    tradingModeCard
                    executionGateCard
                }

                riskParametersCard
            }
            .padding(24)
        }
        .background(TothTheme.viewBackground)
    }

    // MARK: - Warning Banner

    private var warningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(TothTheme.loss)
            VStack(alignment: .leading, spacing: 2) {
                Text("Live Trading Enabled")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(TothTheme.loss)
                Text("Real orders will be placed. Real money is at risk.")
                    .font(.caption)
                    .foregroundStyle(TothTheme.loss.opacity(0.8))
            }
            Spacer()
        }
        .padding(14)
        .background(TothTheme.loss.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(TothTheme.loss.opacity(0.2), lineWidth: 1)
        )
    }

    // MARK: - Trading Mode

    private var tradingModeCard: some View {
        TCard(title: "Trading Mode", icon: "shield.lefthalf.filled") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title2)
                        .foregroundStyle(TothTheme.profit)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Paper Trading")
                            .font(.subheadline.weight(.semibold))
                        Text("Simulated trades, no real money.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                Divider()

                Toggle(isOn: $appState.userAcknowledgedRisk) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("I understand the risks")
                            .font(.subheadline)
                        Text("Required before enabling live trading.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .toggleStyle(.switch)
                .tint(TothTheme.warn)

                Toggle(isOn: $appState.liveTradingRequested) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable live trading")
                            .font(.subheadline)
                        Text("Execute real orders on Binance.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .toggleStyle(.switch)
                .tint(TothTheme.loss)
                .disabled(!appState.userAcknowledgedRisk)
                .onChange(of: appState.liveTradingRequested) { _, newValue in
                    appState.toggleLiveTrading(newValue)
                }
            }
        }
    }

    // MARK: - Execution Gate

    private var executionGateCard: some View {
        let config = appState.container.config
        return TCard(title: "Execution Gate", icon: "lock.shield.fill") {
            VStack(spacing: 14) {
                riskRow("Fee", value: "\(config.feeBps) bps", icon: "percent")
                Divider()
                riskRow("Slippage", value: "\(config.slippageBps) bps", icon: "waveform.path")
                Divider()
                riskRow("Min Edge", value: "\(config.minEdgeOverCostBps) bps", icon: "arrow.up.right")
                Divider()
                riskRow("Min Notional", value: "\(config.minNotionalUSDT) USDT", icon: "dollarsign.circle")
            }
        }
    }

    // MARK: - Risk Parameters

    private var riskParametersCard: some View {
        let config = appState.container.config
        return TCard(title: "Risk Parameters", icon: "slider.horizontal.3") {
            HStack(alignment: .top, spacing: 32) {
                VStack(spacing: 14) {
                    riskRow("Max Position", value: formatPct(config.maxPositionPct), icon: "chart.pie")
                    Divider()
                    riskRow("Per Trade Risk", value: formatPct(config.perTradeRiskPct), icon: "target")
                    Divider()
                    riskRow("Max Daily Loss", value: formatPct(config.maxDailyLossPct), icon: "calendar.badge.exclamationmark")
                }
                Divider()
                VStack(spacing: 14) {
                    riskRow("Max Drawdown", value: formatPct(config.maxDrawdownPct), icon: "arrow.down.to.line")
                    Divider()
                    riskRow("Stop Loss", value: formatPct(config.stopLossPct), icon: "hand.raised")
                    Divider()
                    riskRow("Take Profit", value: formatPct(config.takeProfitPct), icon: "star.circle")
                }
            }
        }
    }

    // MARK: - Helpers

    private func riskRow(_ label: String, value: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(width: 16)
            Text(label)
                .font(.subheadline)
                .foregroundStyle(TothTheme.subtle)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
    }

    private func formatPct(_ value: Decimal) -> String {
        let pct = NSDecimalNumber(decimal: value * 100).doubleValue
        return String(format: "%.1f%%", pct)
    }
}

#Preview("Risk Controls") {
    RiskView()
        .environmentObject(AppState.preview)
        .frame(width: 740, height: 600)
}
