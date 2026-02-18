import SwiftUI
import Charts

struct AnalyticsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var analytics: PerformanceAnalytics = .empty
    @State private var isLoading: Bool = false
    @State private var loadError: String?
    @State private var exportStatus: String = ""
    @State private var rawTrades: [Trade] = []

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                header

                if isLoading {
                    ProgressView("Computing analytics...")
                        .padding(.top, 40)
                } else if analytics.totalTrades == 0 {
                    TEmptyState(
                        icon: "chart.bar.xaxis",
                        title: "No Trade History",
                        subtitle: "Run the paper trading engine to\ngenerate trade data for analysis."
                    )
                } else {
                    overviewKPIs
                    equityCurveCard
                    HStack(spacing: 16) {
                        winLossCard
                        riskCard
                    }
                    if !analytics.symbolBreakdown.isEmpty {
                        symbolBreakdownCard
                    }
                    timeAnalysisCard
                }
            }
            .padding(24)
        }
        .background(TothTheme.viewBackground)
        .task { await loadAnalytics() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Analytics")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                if analytics.totalTrades > 0 {
                    Text("\(analytics.totalTrades) round-trip trades analyzed")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()

            if !exportStatus.isEmpty {
                Text(exportStatus)
                    .font(.caption)
                    .foregroundStyle(TothTheme.profit)
                    .transition(.opacity)
            }

            if analytics.totalTrades > 0 {
                Menu {
                    Button("Export Trades CSV") { exportTradesCSV() }
                    Button("Export Round Trips CSV") { exportRoundTripsCSV() }
                    Button("Export Summary JSON") { exportSummaryJSON() }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }

            Button {
                Task { await loadAnalytics() }
            } label: {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .tint(TothTheme.accent)
            .disabled(isLoading)
        }
    }

    // MARK: - Overview KPIs

    private var overviewKPIs: some View {
        HStack(spacing: 12) {
            KPITile(
                label: "Net P&L",
                value: String(format: "%+.2f", analytics.netPnL),
                icon: "dollarsign.circle.fill",
                tint: analytics.netPnL >= 0 ? TothTheme.profit : TothTheme.loss
            )
            KPITile(
                label: "Win Rate",
                value: String(format: "%.1f%%", analytics.winRate),
                icon: "target",
                tint: analytics.winRate >= 50 ? TothTheme.profit : TothTheme.warn
            )
            KPITile(
                label: "Profit Factor",
                value: analytics.profitFactor.isInfinite ? "∞" : String(format: "%.2f", analytics.profitFactor),
                icon: "arrow.up.arrow.down",
                tint: analytics.profitFactor >= 1.5 ? TothTheme.profit : analytics.profitFactor >= 1.0 ? TothTheme.warn : TothTheme.loss
            )
            KPITile(
                label: "Sharpe",
                value: String(format: "%.2f", analytics.sharpeRatio),
                icon: "chart.bar.fill",
                tint: analytics.sharpeRatio >= 1 ? TothTheme.profit : TothTheme.warn
            )
            KPITile(
                label: "Sortino",
                value: analytics.sortinoRatio.isInfinite ? "∞" : String(format: "%.2f", analytics.sortinoRatio),
                icon: "chart.line.downtrend.xyaxis",
                tint: analytics.sortinoRatio >= 1.5 ? TothTheme.profit : TothTheme.warn
            )
            KPITile(
                label: "Max DD",
                value: String(format: "%.2f%%", analytics.maxDrawdownPct),
                icon: "arrow.down.right.circle.fill",
                tint: analytics.maxDrawdownPct > 10 ? TothTheme.loss : analytics.maxDrawdownPct > 5 ? TothTheme.warn : TothTheme.accent
            )
        }
    }

    // MARK: - Equity Curve

    @ViewBuilder
    private var equityCurveCard: some View {
        if analytics.equityCurve.count > 1 {
            let isProfit = (analytics.equityCurve.last?.equity ?? 0) >= (analytics.equityCurve.first?.equity ?? 0)
            let lineColor = isProfit ? TothTheme.profit : TothTheme.loss

            TCard(title: "Equity Curve", icon: "chart.xyaxis.line") {
                Chart {
                    ForEach(analytics.equityCurve) { point in
                        LineMark(
                            x: .value("Trade", point.id),
                            y: .value("Equity", point.equity)
                        )
                        .foregroundStyle(lineColor)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))

                        AreaMark(
                            x: .value("Trade", point.id),
                            y: .value("Equity", point.equity)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [lineColor.opacity(0.15), lineColor.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.3))
                            .foregroundStyle(Color.secondary.opacity(0.3))
                        AxisValueLabel()
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(height: 200)
            }
        }
    }

    // MARK: - Win/Loss Card

    private var winLossCard: some View {
        TCard(title: "Win / Loss Breakdown", icon: "chart.pie.fill") {
            VStack(spacing: 14) {
                HStack(spacing: 20) {
                    VStack(spacing: 4) {
                        Text("\(analytics.winCount)")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(TothTheme.profit)
                        Text("WINS")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    VStack(spacing: 4) {
                        Text("\(analytics.lossCount)")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(TothTheme.loss)
                        Text("LOSSES")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity)

                // Win rate bar
                GeometryReader { geo in
                    let pct = analytics.winRate / 100.0
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(TothTheme.profit)
                            .frame(width: geo.size.width * CGFloat(pct))
                        Rectangle()
                            .fill(TothTheme.loss)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .frame(height: 8)

                Divider()
                TStatRow(label: "Avg Win", value: String(format: "$%.2f", analytics.averageWin), tint: TothTheme.profit)
                Divider()
                TStatRow(label: "Avg Loss", value: String(format: "$%.2f", analytics.averageLoss), tint: TothTheme.loss)
                Divider()
                TStatRow(label: "Largest Win", value: String(format: "$%.2f", analytics.largestWin), tint: TothTheme.profit)
                Divider()
                TStatRow(label: "Largest Loss", value: String(format: "$%.2f", analytics.largestLoss), tint: TothTheme.loss)
            }
        }
    }

    // MARK: - Risk Card

    private var riskCard: some View {
        TCard(title: "Risk Metrics", icon: "exclamationmark.shield.fill") {
            VStack(spacing: 14) {
                TStatRow(
                    label: "Max Drawdown",
                    value: String(format: "%.2f%%", analytics.maxDrawdownPct),
                    tint: analytics.maxDrawdownPct > 10 ? TothTheme.loss : TothTheme.warn
                )
                Divider()
                TStatRow(
                    label: "Sharpe Ratio",
                    value: String(format: "%.2f", analytics.sharpeRatio),
                    tint: analytics.sharpeRatio >= 1 ? TothTheme.profit : TothTheme.warn
                )
                Divider()
                TStatRow(
                    label: "Sortino Ratio",
                    value: analytics.sortinoRatio.isInfinite ? "∞" : String(format: "%.2f", analytics.sortinoRatio),
                    tint: analytics.sortinoRatio >= 1.5 ? TothTheme.profit : TothTheme.warn
                )
                Divider()
                TStatRow(
                    label: "Max Consec. Wins",
                    value: "\(analytics.maxConsecutiveWins)",
                    tint: TothTheme.profit
                )
                Divider()
                TStatRow(
                    label: "Max Consec. Losses",
                    value: "\(analytics.maxConsecutiveLosses)",
                    tint: TothTheme.loss
                )
                Divider()
                TStatRow(
                    label: "Total Fees",
                    value: String(format: "$%.2f", analytics.totalFees),
                    tint: TothTheme.subtle
                )
                Divider()
                TStatRow(
                    label: "Gross P&L",
                    value: String(format: "%+.2f", analytics.totalPnL),
                    tint: analytics.totalPnL >= 0 ? TothTheme.profit : TothTheme.loss
                )
            }
        }
    }

    // MARK: - Symbol Breakdown

    private var symbolBreakdownCard: some View {
        TCard(title: "Per-Symbol Breakdown", icon: "list.number") {
            VStack(spacing: 0) {
                // Header
                HStack(spacing: 0) {
                    Text("Symbol").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Trades").frame(width: 60, alignment: .trailing)
                    Text("Win Rate").frame(width: 80, alignment: .trailing)
                    Text("P&L").frame(width: 100, alignment: .trailing)
                    Text("Avg P&L").frame(width: 100, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
                .tracking(0.5)
                .padding(.bottom, 6)

                ForEach(analytics.symbolBreakdown) { perf in
                    Divider()
                    HStack(spacing: 0) {
                        Text(perf.symbol)
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(perf.trades)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                        Text(String(format: "%.1f%%", perf.winRate))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(perf.winRate >= 50 ? TothTheme.profit : TothTheme.warn)
                            .frame(width: 80, alignment: .trailing)
                        Text(String(format: "%+.2f", perf.pnl))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(perf.pnl >= 0 ? TothTheme.profit : TothTheme.loss)
                            .frame(width: 100, alignment: .trailing)
                        Text(String(format: "%+.2f", perf.averagePnL))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(perf.averagePnL >= 0 ? TothTheme.profit : TothTheme.loss)
                            .frame(width: 100, alignment: .trailing)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Time Analysis

    private var timeAnalysisCard: some View {
        TCard(title: "Time Analysis", icon: "clock.fill") {
            VStack(spacing: 14) {
                TStatRow(
                    label: "Avg Holding Period",
                    value: formatDuration(analytics.averageHoldingPeriodSeconds),
                    tint: TothTheme.accent
                )
                Divider()
                TStatRow(
                    label: "Trades / Day",
                    value: String(format: "%.1f", analytics.tradesPerDay),
                    tint: TothTheme.subtle
                )
                Divider()
                TStatRow(
                    label: "Avg P&L / Trade",
                    value: String(format: "%+.2f", analytics.averagePnLPerTrade),
                    tint: analytics.averagePnLPerTrade >= 0 ? TothTheme.profit : TothTheme.loss
                )
            }
        }
    }

    // MARK: - Helpers

    private func loadAnalytics() async {
        isLoading = true
        loadError = nil
        do {
            let trades = try await appState.container.store.loadAllTrades()
            rawTrades = trades
            let capital = NSDecimalNumber(decimal: appState.container.config.startingCapitalUSDT).doubleValue
            let result = PerformanceCalculator.compute(trades: trades, startingCapital: capital)
            analytics = result
        } catch {
            loadError = error.localizedDescription
            appState.lastErrorMessage = "Failed to load trades: \(error.localizedDescription)"
        }
        isLoading = false
    }

    private func exportTradesCSV() {
        let csv = TradeExporter.exportCSV(trades: rawTrades)
        let dateStr = Self.fileDateFormatter.string(from: Date())
        saveAndReveal(content: csv, filename: "trades_\(dateStr).csv")
    }

    private func exportRoundTripsCSV() {
        let capital = NSDecimalNumber(decimal: appState.container.config.startingCapitalUSDT).doubleValue
        let csv = TradeExporter.exportRoundTripsCSV(trades: rawTrades, startingCapital: capital)
        let dateStr = Self.fileDateFormatter.string(from: Date())
        saveAndReveal(content: csv, filename: "round_trips_\(dateStr).csv")
    }

    private func exportSummaryJSON() {
        let json = TradeExporter.exportSummaryJSON(analytics: analytics)
        let dateStr = Self.fileDateFormatter.string(from: Date())
        saveAndReveal(content: json, filename: "summary_\(dateStr).json")
    }

    private func saveAndReveal(content: String, filename: String) {
        do {
            let url = try TradeExporter.saveToFile(content: content, filename: filename)
            NSWorkspace.shared.open(url.deletingLastPathComponent())
            withAnimation { exportStatus = "Exported \(filename)" }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                withAnimation { exportStatus = "" }
            }
        } catch {
            appState.lastErrorMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    private static let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func formatDuration(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            return String(format: "%.0fs", seconds)
        } else if seconds < 3_600 {
            return String(format: "%.0fm", seconds / 60)
        } else if seconds < 86_400 {
            let hours = seconds / 3_600
            return String(format: "%.1fh", hours)
        } else {
            let days = seconds / 86_400
            return String(format: "%.1fd", days)
        }
    }
}

#Preview("Analytics — With Data") {
    AnalyticsView()
        .environmentObject(AppState.preview)
        .frame(width: 740, height: 800)
}

#Preview("Analytics — Empty") {
    AnalyticsView()
        .environmentObject(AppState.live)
        .frame(width: 740, height: 500)
}
