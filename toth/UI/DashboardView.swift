import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                haltedBanner
                header
                kpiStrip
                HStack(spacing: 16) {
                    portfolioCard
                    engineCard
                }
                socialMetricsCard
                if !appState.cycleDecisions.isEmpty {
                    decisionsCard
                }
            }
            .padding(24)
        }
        .background(TothTheme.viewBackground)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Dashboard")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                if let lastCycleAt = appState.lastCycleAt {
                    Text("Last cycle \(lastCycleAt, style: .relative) ago")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            engineControls
        }
    }

    private var engineControls: some View {
        HStack(spacing: 8) {
            Button {
                appState.runPaperCycleOnce()
            } label: {
                Label("Run Once", systemImage: "play.fill")
            }
            .buttonStyle(.bordered)
            .tint(TothTheme.accent)

            if appState.coordinatorState == .running {
                Button(role: .destructive) {
                    appState.stopPaperLoop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
                .tint(TothTheme.loss)
            } else {
                Button {
                    appState.startPaperLoop()
                } label: {
                    Label("Start Loop", systemImage: "repeat")
                }
                .buttonStyle(.borderedProminent)
                .tint(TothTheme.profit)
            }
        }
        .controlSize(.regular)
    }

    // MARK: - Halted Banner

    @ViewBuilder
    private var haltedBanner: some View {
        if appState.dailyLossTripped || appState.drawdownTripped {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundStyle(.white)
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TRADING HALTED")
                        .font(.headline).bold().foregroundStyle(.white)
                    if appState.dailyLossTripped {
                        Text("Daily loss limit exceeded (\(Int(NSDecimalNumber(decimal: appState.container.config.maxDailyLossPct * 100).doubleValue))%)")
                            .font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                    if appState.drawdownTripped {
                        Text("Max drawdown exceeded (\(Int(NSDecimalNumber(decimal: appState.container.config.maxDrawdownPct * 100).doubleValue))%)")
                            .font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                }
                Spacer()
                Button("Reset") {
                    appState.resetCircuitBreaker()
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
            .padding()
            .background(Color.red.gradient)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: - KPI Strip

    private var kpiStrip: some View {
        HStack(spacing: 12) {
            KPITile(
                label: "Equity",
                value: formatUSDT(appState.portfolio.equityUSDT),
                icon: "dollarsign.circle.fill",
                tint: TothTheme.accent
            )
            KPITile(
                label: "Return",
                value: String(format: "%+.2f%%", appState.metrics.totalReturnPct),
                icon: "arrow.up.right.circle.fill",
                tint: appState.metrics.totalReturnPct >= 0 ? TothTheme.profit : TothTheme.loss
            )
            KPITile(
                label: "Sharpe",
                value: String(format: "%.2f", appState.metrics.sharpeRatio),
                icon: "chart.bar.fill",
                tint: appState.metrics.sharpeRatio >= 1 ? TothTheme.profit : TothTheme.warn
            )
            KPITile(
                label: "Drawdown",
                value: String(format: "%.2f%%", appState.metrics.maxDrawdownPct),
                icon: "arrow.down.right.circle.fill",
                tint: TothTheme.loss
            )
            KPITile(
                label: "Positions",
                value: "\(appState.positions.count)",
                icon: "tray.full.fill",
                tint: .secondary
            )
            KPITile(
                label: "Daily P&L",
                value: String(format: "%+.2f%%", appState.dailyPnLPct),
                icon: "calendar.badge.clock",
                tint: appState.dailyPnLPct >= 0 ? TothTheme.profit : TothTheme.loss
            )
            KPITile(
                label: "Live DD",
                value: String(format: "%.2f%%", appState.currentDrawdownPct),
                icon: "chart.line.downtrend.xyaxis",
                tint: appState.currentDrawdownPct > 5 ? TothTheme.loss : appState.currentDrawdownPct > 2 ? TothTheme.warn : TothTheme.accent
            )
        }
    }

    // MARK: - Portfolio Card

    private var portfolioCard: some View {
        TCard(title: "Portfolio", icon: "wallet.pass.fill") {
            VStack(spacing: 14) {
                TStatRow(label: "Total Equity", value: formatUSDT(appState.portfolio.equityUSDT), tint: .primary)
                Divider()
                TStatRow(label: "Available Cash", value: formatUSDT(appState.portfolio.cashUSDT), tint: TothTheme.subtle)
                Divider()
                TStatRow(label: "Open Positions", value: "\(appState.positions.count)", tint: TothTheme.subtle)
                Divider()
                TStatRow(
                    label: "Cost (bps)",
                    value: String(format: "%.1f", appState.lastExpectedCostBps),
                    tint: TothTheme.subtle
                )
            }
        }
    }

    // MARK: - Engine Card

    private var engineCard: some View {
        TCard(title: "Engine Status", icon: "gearshape.2.fill") {
            VStack(spacing: 14) {
                HStack {
                    Text("State")
                        .font(.subheadline)
                        .foregroundStyle(TothTheme.subtle)
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(appState.coordinatorState == .running ? TothTheme.profit : .secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                        Text(appState.coordinatorState.rawValue.capitalized)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appState.coordinatorState == .running ? TothTheme.profit : .secondary)
                    }
                }
                Divider()
                HStack {
                    Text("WebSocket")
                        .font(.subheadline)
                        .foregroundStyle(TothTheme.subtle)
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(appState.webSocketConnected ? TothTheme.profit : TothTheme.loss)
                            .frame(width: 8, height: 8)
                        Text(appState.webSocketConnected ? "Connected" : "Disconnected")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appState.webSocketConnected ? TothTheme.profit : .secondary)
                    }
                }
                Divider()
                circuitBreakerRow
                Divider()
                if appState.container.config.lunarCrushEnabled {
                    TStatRow(label: "Social Data", value: appState.socialDataStatus, tint: TothTheme.subtle)
                    Divider()
                }
                TStatRow(label: "Last Reason", value: appState.lastCycleReason, tint: TothTheme.subtle)
                Divider()
                TStatRow(label: "Mode", value: appState.isPaperTradingEnabled ? "Paper" : "Live", tint: appState.isPaperTradingEnabled ? TothTheme.accent : TothTheme.loss)
            }
        }
    }

    private var circuitBreakerRow: some View {
        let anyTripped = appState.dailyLossTripped || appState.drawdownTripped
        let status: String = {
            if appState.dailyLossTripped && appState.drawdownTripped {
                return "Daily Loss + Drawdown"
            } else if appState.dailyLossTripped {
                return "Daily Loss"
            } else if appState.drawdownTripped {
                return "Drawdown"
            } else {
                return "OK"
            }
        }()
        return HStack {
            Text("Circuit Breakers")
                .font(.subheadline)
                .foregroundStyle(TothTheme.subtle)
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(anyTripped ? TothTheme.loss : TothTheme.profit)
                    .frame(width: 8, height: 8)
                Text(status)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(anyTripped ? TothTheme.loss : TothTheme.profit)
            }
        }
    }

    // MARK: - Social Metrics Card

    @ViewBuilder
    private var socialMetricsCard: some View {
        if appState.container.config.lunarCrushEnabled {
            TCard(title: "Social Signals", icon: "bubble.left.and.bubble.right.fill") {
                VStack(spacing: 14) {
                    TStatRow(
                        label: "Status",
                        value: appState.socialDataStatus,
                        tint: appState.socialDataStatus.contains("Fresh") ? TothTheme.profit : TothTheme.warn
                    )
                    Divider()
                    HStack(spacing: 12) {
                        Text("Sentiment Wt")
                            .font(.subheadline)
                            .foregroundStyle(TothTheme.subtle)
                        Spacer()
                        Text(String(format: "%.0f%%", appState.container.config.socialSentimentWeight * 100))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                    HStack(spacing: 12) {
                        Text("Galaxy Score Wt")
                            .font(.subheadline)
                            .foregroundStyle(TothTheme.subtle)
                        Spacer()
                        Text(String(format: "%.0f%%", appState.container.config.socialGalaxyScoreWeight * 100))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                    HStack(spacing: 12) {
                        Text("Edge Multiplier")
                            .font(.subheadline)
                            .foregroundStyle(TothTheme.subtle)
                        Spacer()
                        Text(String(format: "%.0f bps", appState.container.config.socialEdgeMultiplierBps))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                    Divider()
                    HStack(spacing: 12) {
                        Text("Bullish Threshold")
                            .font(.subheadline)
                            .foregroundStyle(TothTheme.subtle)
                        Spacer()
                        Text(String(format: "%.0f", appState.container.config.socialBullishSentimentThreshold))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(TothTheme.profit)
                    }
                    HStack(spacing: 12) {
                        Text("Bearish Threshold")
                            .font(.subheadline)
                            .foregroundStyle(TothTheme.subtle)
                        Spacer()
                        Text(String(format: "%.0f", appState.container.config.socialBearishSentimentThreshold))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(TothTheme.loss)
                    }
                }
            }
        }
    }

    // MARK: - Decisions Card

    private var decisionsCard: some View {
        TCard(title: "Recent Decisions", icon: "list.clipboard.fill") {
            VStack(spacing: 0) {
                ForEach(Array(appState.cycleDecisions.prefix(8).enumerated()), id: \.offset) { index, decision in
                    if index > 0 { Divider().padding(.vertical, 2) }
                    DecisionRow(decision: decision)
                }
            }
        }
    }

    private func formatUSDT(_ value: Decimal) -> String {
        let number = NSDecimalNumber(decimal: value).doubleValue
        return String(format: "$%.2f", number)
    }
}

// MARK: - Reusable Components

struct KPITile: View {
    let label: String
    let value: String
    let icon: String
    let tint: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint.opacity(0.75))
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
                .tracking(0.5)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(TothTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.12), lineWidth: 1)
        )
    }
}

struct TCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TothTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

struct TStatRow: View {
    let label: String
    let value: String
    var tint: Color = .primary

    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(TothTheme.subtle)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }
}

struct DecisionRow: View {
    let decision: SymbolDecision

    var body: some View {
        HStack(spacing: 10) {
            Text(decision.symbol)
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .frame(width: 90, alignment: .leading)

            TBadge(text: decision.signal.rawValue, color: signalColor)
            TBadge(text: decision.action.rawValue, color: actionColor)
            TBadge(text: decision.regime.rawValue, color: regimeColor)
            if decision.reason.contains("Stop-loss") {
                TBadge(text: "SL", color: TothTheme.loss)
            } else if decision.reason.contains("Take-profit") {
                TBadge(text: "TP", color: TothTheme.profit)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 1) {
                Text(String(format: "%+.1f bps", decision.netEdgeBps))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(decision.netEdgeBps >= 0 ? TothTheme.profit : TothTheme.loss)
                if decision.price > 0 {
                    Text(String(format: "$%.4f", decision.price))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 5)
    }

    private var signalColor: Color {
        switch decision.signal {
        case .buy:  return TothTheme.profit
        case .sell: return TothTheme.loss
        case .hold: return TothTheme.warn
        }
    }

    private var actionColor: Color {
        switch decision.action {
        case .executed: return TothTheme.profit
        case .skipped:  return TothTheme.warn
        case .rejected: return TothTheme.loss
        }
    }

    private var regimeColor: Color {
        switch decision.regime {
        case .uptrend:        return TothTheme.profit
        case .downtrend:      return TothTheme.loss
        case .ranging:        return .secondary
        case .highVolatility: return TothTheme.warn
        case .transitioning:  return TothTheme.accent
        }
    }
}

struct TBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

#Preview("Dashboard — Populated") {
    DashboardView()
        .environmentObject(AppState.preview)
        .frame(width: 740, height: 700)
}

#Preview("Dashboard — Empty") {
    DashboardView()
        .environmentObject(AppState.live)
        .frame(width: 740, height: 700)
}
