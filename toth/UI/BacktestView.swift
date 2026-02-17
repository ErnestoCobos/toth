import SwiftUI
import Charts
import AppKit

enum BacktestMode: String, CaseIterable {
    case standard = "Standard"
    case walkForward = "Walk-Forward"
}

struct BacktestView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedSymbol: String = "BTCUSDT"
    @State private var backtestMode: BacktestMode = .standard
    @State private var walkForwardMode: WalkForwardMode = .anchored
    @State private var walkForwardFolds: Int = 5
    @State private var exportStatus: String = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                header

                if backtestMode == .standard {
                    if let summary = appState.backtestSummary {
                        resultsView(summary)
                    } else {
                        TEmptyState(
                            icon: "waveform.path.ecg",
                            title: "No Backtest Results",
                            subtitle: "Run a backtest to evaluate the\nhybrid signal strategy performance."
                        )
                    }
                } else {
                    if let wfResult = appState.walkForwardResult {
                        walkForwardResultsView(wfResult)
                    } else {
                        TEmptyState(
                            icon: "arrow.triangle.2.circlepath",
                            title: "No Walk-Forward Results",
                            subtitle: "Run walk-forward validation to detect\noverfitting across train/test folds."
                        )
                    }
                }
            }
            .padding(24)
        }
        .background(TothTheme.viewBackground)
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Backtest")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Spacer()

                HStack(spacing: 8) {
                    Picker("Mode", selection: $backtestMode) {
                        ForEach(BacktestMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 200)

                    Picker("Symbol", selection: $selectedSymbol) {
                        ForEach(appState.container.config.tradingSymbols, id: \.self) { symbol in
                            Text(symbol).tag(symbol)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 140)
                }
            }

            HStack(spacing: 8) {
                Spacer()

                if !exportStatus.isEmpty {
                    Text(exportStatus)
                        .font(.caption)
                        .foregroundStyle(TothTheme.profit)
                        .transition(.opacity)
                }

                if backtestMode == .walkForward, let _ = appState.walkForwardResult {
                    Menu {
                        Button("Export Diagnostics CSV") { exportWalkForwardDiagnosticsCSV() }
                        Button("Export Diagnostics JSON") { exportWalkForwardDiagnosticsJSON() }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                }

                if backtestMode == .walkForward {
                    Picker("WF Mode", selection: $walkForwardMode) {
                        ForEach(WalkForwardMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue.capitalized).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 120)

                    Stepper("Folds: \(walkForwardFolds)", value: $walkForwardFolds, in: 2...10)
                        .frame(width: 150)
                }

                // Download real data button
                Button {
                    if backtestMode == .walkForward {
                        runWalkForwardWithRealData()
                    } else {
                        runBacktestWithRealData()
                    }
                } label: {
                    if appState.isDownloadingData {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Downloading...")
                        }
                    } else {
                        Label("Real Data", systemImage: "arrow.down.circle.fill")
                    }
                }
                .buttonStyle(.bordered)
                .tint(TothTheme.profit)
                .disabled(isBusy)

                // Sample data button
                Button {
                    if backtestMode == .walkForward {
                        appState.runWalkForward(candles: sampleCandles(), mode: walkForwardMode, folds: walkForwardFolds)
                    } else {
                        appState.runBacktest(candles: sampleCandles())
                    }
                } label: {
                    if appState.isBacktesting || appState.isWalkForwardRunning {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Running...")
                        }
                    } else {
                        Label("Sample Data", systemImage: "play.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(TothTheme.accent)
                .disabled(isBusy)
            }
        }
    }

    private var isBusy: Bool {
        appState.isBacktesting || appState.isDownloadingData || appState.isWalkForwardRunning
    }

    private func runBacktestWithRealData() {
        let symbol = selectedSymbol
        Task {
            do {
                let candles = try await appState.downloadCandlesForBacktest(symbol: symbol)
                guard !candles.isEmpty else {
                    appState.lastErrorMessage = "No candles downloaded for \(symbol)"
                    return
                }
                appState.runBacktest(candles: candles)
            } catch {
                appState.lastErrorMessage = "Download failed: \(error.localizedDescription)"
            }
        }
    }

    private func runWalkForwardWithRealData() {
        let symbol = selectedSymbol
        let mode = walkForwardMode
        let folds = walkForwardFolds
        Task {
            do {
                let candles = try await appState.downloadCandlesForBacktest(symbol: symbol)
                guard !candles.isEmpty else {
                    appState.lastErrorMessage = "No candles downloaded for \(symbol)"
                    return
                }
                appState.runWalkForward(candles: candles, mode: mode, folds: folds)
            } catch {
                appState.lastErrorMessage = "Download failed: \(error.localizedDescription)"
            }
        }
    }

    private func exportWalkForwardDiagnosticsCSV() {
        guard let result = appState.walkForwardResult else { return }
        let csv = TradeExporter.exportWalkForwardDiagnosticsCSV(result: result)
        let dateStr = Self.fileDateFormatter.string(from: Date())
        saveAndReveal(content: csv, filename: "walkforward_diagnostics_\(dateStr).csv")
    }

    private func exportWalkForwardDiagnosticsJSON() {
        guard let result = appState.walkForwardResult else { return }
        let json = TradeExporter.exportWalkForwardDiagnosticsJSON(result: result)
        let dateStr = Self.fileDateFormatter.string(from: Date())
        saveAndReveal(content: json, filename: "walkforward_diagnostics_\(dateStr).json")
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

    // MARK: - Results

    private func resultsView(_ summary: BacktestSummary) -> some View {
        VStack(spacing: 20) {
            // Data quality warning
            if !summary.dataQuality.isClean {
                dataQualityBanner(summary.dataQuality)
            }

            // KPI tiles
            HStack(spacing: 12) {
                KPITile(
                    label: "Return",
                    value: String(format: "%+.2f%%", summary.metrics.totalReturnPct),
                    icon: "arrow.up.right.circle.fill",
                    tint: summary.metrics.totalReturnPct >= 0 ? TothTheme.profit : TothTheme.loss
                )
                KPITile(
                    label: "Sharpe",
                    value: String(format: "%.2f", summary.metrics.sharpeRatio),
                    icon: "chart.bar.fill",
                    tint: summary.metrics.sharpeRatio >= 1 ? TothTheme.profit : TothTheme.warn
                )
                KPITile(
                    label: "Drawdown",
                    value: String(format: "%.2f%%", summary.metrics.maxDrawdownPct),
                    icon: "arrow.down.right.circle.fill",
                    tint: TothTheme.loss
                )
                KPITile(
                    label: "Win Rate",
                    value: String(format: "%.1f%%", summary.metrics.winRatePct),
                    icon: "target",
                    tint: summary.metrics.winRatePct >= 50 ? TothTheme.profit : TothTheme.warn
                )
            }

            // Benchmark comparison (Alpha)
            if summary.benchmark.buyAndHoldEquityCurve.count > 1 {
                benchmarkCard(summary.benchmark)
            }

            // Summary + Extended Analytics side by side
            HStack(alignment: .top, spacing: 16) {
                summaryCard(summary)
                extendedAnalyticsCard(summary.extended)
            }

            // Equity chart with benchmark overlay
            if summary.equityCurve.count > 1 {
                equityChartCard(summary.equityCurve, benchmarkCurve: summary.benchmark.buyAndHoldEquityCurve)
            }

            // Regime breakdown
            if !summary.regimeBreakdown.isEmpty {
                regimeBreakdownCard(summary.regimeBreakdown)
            }

            // Recent trades
            if !summary.trades.isEmpty {
                tradesCard(summary.trades)
            }
        }
    }

    // MARK: - Benchmark Card

    private func benchmarkCard(_ bm: BenchmarkResult) -> some View {
        TCard(title: "vs Buy & Hold", icon: "scale.3d") {
            HStack(spacing: 24) {
                VStack(spacing: 8) {
                    Text("B&H Return")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(String(format: "%+.2f%%", bm.buyAndHoldReturnPct))
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(bm.buyAndHoldReturnPct >= 0 ? TothTheme.profit : TothTheme.loss)
                }
                Divider().frame(height: 40)
                VStack(spacing: 8) {
                    Text("B&H Sharpe")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(String(format: "%.2f", bm.buyAndHoldSharpe))
                        .font(.title3.weight(.semibold).monospacedDigit())
                }
                Divider().frame(height: 40)
                VStack(spacing: 8) {
                    Text("B&H Drawdown")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(String(format: "%.2f%%", bm.buyAndHoldMaxDrawdownPct))
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(TothTheme.loss)
                }
                Divider().frame(height: 40)
                VStack(spacing: 8) {
                    Text("Alpha")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                    Text(String(format: "%+.2f%%", bm.alphaPct))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(bm.alphaPct >= 0 ? TothTheme.profit : TothTheme.loss)
                }
                Divider().frame(height: 40)
                VStack(spacing: 8) {
                    Text("Sharpe Delta")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(String(format: "%+.2f", bm.sharpeDelta))
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(bm.sharpeDelta >= 0 ? TothTheme.profit : TothTheme.loss)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Summary Card

    private func summaryCard(_ summary: BacktestSummary) -> some View {
        TCard(title: "Summary", icon: "info.circle.fill") {
            VStack(spacing: 14) {
                TStatRow(label: "Total Trades", value: "\(summary.trades.count)")
                Divider()
                TStatRow(label: "Buy Orders", value: "\(summary.trades.filter { $0.side == .buy }.count)", tint: TothTheme.profit)
                Divider()
                TStatRow(label: "Sell Orders", value: "\(summary.trades.filter { $0.side == .sell }.count)", tint: TothTheme.loss)
                Divider()
                TStatRow(label: "Round Trips", value: "\(summary.extended.roundTripCount)")
                Divider()
                TStatRow(label: "Data Points", value: "\(summary.equityCurve.count)")
            }
        }
    }

    // MARK: - Extended Analytics Card

    private func extendedAnalyticsCard(_ ext: ExtendedAnalytics) -> some View {
        TCard(title: "Risk Analytics", icon: "shield.checkered") {
            VStack(spacing: 14) {
                HStack {
                    Text("Profit Factor")
                        .font(.subheadline)
                        .foregroundStyle(TothTheme.subtle)
                    Spacer()
                    Text(ext.profitFactor.isInfinite ? "Inf" : String(format: "%.2f", ext.profitFactor))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(ext.profitFactor >= 1.5 ? TothTheme.profit : ext.profitFactor >= 1 ? TothTheme.warn : TothTheme.loss)
                }
                Divider()
                TStatRow(label: "Sortino", value: String(format: "%.2f", ext.sortinoRatio))
                Divider()
                HStack {
                    Text("Avg Win / Loss")
                        .font(.subheadline)
                        .foregroundStyle(TothTheme.subtle)
                    Spacer()
                    Text(String(format: "$%.2f", ext.averageWin))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(TothTheme.profit)
                    Text("/")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(String(format: "$%.2f", ext.averageLoss))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(TothTheme.loss)
                }
                Divider()
                HStack {
                    Text("Win / Loss Streak")
                        .font(.subheadline)
                        .foregroundStyle(TothTheme.subtle)
                    Spacer()
                    Text("\(ext.maxConsecutiveWins)W")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(TothTheme.profit)
                    Text("/")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text("\(ext.maxConsecutiveLosses)L")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(TothTheme.loss)
                }
                Divider()
                TStatRow(label: "Total Fees", value: String(format: "$%.2f", ext.totalFees))
                Divider()
                TStatRow(
                    label: "Net P&L",
                    value: String(format: "%+$.2f", ext.netPnL),
                    tint: ext.netPnL >= 0 ? TothTheme.profit : TothTheme.loss
                )
            }
        }
    }

    // MARK: - Data Quality Banner

    private func dataQualityBanner(_ dq: DataQualityReport) -> some View {
        TCard(title: "Data Quality", icon: "exclamationmark.triangle.fill") {
            VStack(spacing: 10) {
                HStack(spacing: 16) {
                    qualityPill("Candles", value: "\(dq.totalCandles)", color: .secondary)
                    if dq.timeGaps > 0 {
                        qualityPill("Gaps", value: "\(dq.timeGaps)", color: TothTheme.warn)
                    }
                    if dq.duplicateTimestamps > 0 {
                        qualityPill("Dupes", value: "\(dq.duplicateTimestamps)", color: TothTheme.warn)
                    }
                    if dq.negativePriceCandles > 0 {
                        qualityPill("Neg Price", value: "\(dq.negativePriceCandles)", color: TothTheme.loss)
                    }
                    if dq.nanOrInfCandles > 0 {
                        qualityPill("NaN/Inf", value: "\(dq.nanOrInfCandles)", color: TothTheme.loss)
                    }
                    if dq.zeroVolumeCandles > 0 {
                        qualityPill("Zero Vol", value: "\(dq.zeroVolumeCandles)", color: .secondary)
                    }
                    Spacer()
                }
                if let start = dq.dateRangeStart, let end = dq.dateRangeEnd {
                    HStack {
                        Text("Range: \(start.formatted(.dateTime.month().day())) — \(end.formatted(.dateTime.month().day()))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Interval: \(Int(dq.expectedIntervalSeconds / 60))m")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func qualityPill(_ label: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(label): \(value)")
                .font(.caption.weight(.medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.1), in: Capsule())
    }

    // MARK: - Regime Breakdown

    private func regimeBreakdownCard(_ breakdown: [RegimeBreakdown]) -> some View {
        TCard(title: "Performance by Regime", icon: "chart.pie.fill") {
            VStack(spacing: 0) {
                // Header
                HStack(spacing: 0) {
                    Text("Regime").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Bars").frame(width: 60, alignment: .trailing)
                    Text("Trades").frame(width: 60, alignment: .trailing)
                    Text("Return").frame(width: 80, alignment: .trailing)
                    Text("Win Rate").frame(width: 80, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
                .tracking(0.5)
                .padding(.bottom, 6)

                ForEach(breakdown, id: \.regime) { item in
                    Divider()
                    HStack(spacing: 0) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(regimeBreakdownColor(item.regime))
                                .frame(width: 8, height: 8)
                            Text(item.regime.rawValue.capitalized)
                                .font(.caption.weight(.medium))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text("\(item.barCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)

                        Text("\(item.tradeCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)

                        Text(String(format: "%+.2f%%", item.returnPct))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(item.returnPct >= 0 ? TothTheme.profit : TothTheme.loss)
                            .frame(width: 80, alignment: .trailing)

                        Text(item.tradeCount > 0 ? String(format: "%.1f%%", item.winRatePct) : "—")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(item.winRatePct >= 50 ? TothTheme.profit : TothTheme.warn)
                            .frame(width: 80, alignment: .trailing)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func regimeBreakdownColor(_ regime: MarketRegime) -> Color {
        switch regime {
        case .uptrend:        return TothTheme.profit
        case .downtrend:      return TothTheme.loss
        case .ranging:        return .secondary
        case .highVolatility: return TothTheme.warn
        case .transitioning:  return TothTheme.accent
        }
    }

    // MARK: - Equity Chart (Swift Charts) with Benchmark Overlay

    private func equityChartCard(_ curve: [Double], benchmarkCurve: [Double]) -> some View {
        let isProfit = (curve.last ?? 0) >= (curve.first ?? 0)
        let lineColor = isProfit ? TothTheme.profit : TothTheme.loss
        let hasBenchmark = benchmarkCurve.count > 1

        return TCard(title: "Equity Curve", icon: "chart.xyaxis.line") {
            VStack(spacing: 8) {
                Chart {
                    // Strategy line
                    ForEach(Array(curve.enumerated()), id: \.offset) { index, value in
                        LineMark(
                            x: .value("Time", index),
                            y: .value("Equity", value),
                            series: .value("Series", "Strategy")
                        )
                        .foregroundStyle(lineColor)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }

                    // Benchmark line
                    if hasBenchmark {
                        ForEach(Array(benchmarkCurve.enumerated()), id: \.offset) { index, value in
                            LineMark(
                                x: .value("Time", index),
                                y: .value("Equity", value),
                                series: .value("Series", "Buy & Hold")
                            )
                            .foregroundStyle(.secondary.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        }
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
                .frame(height: 180)

                // Legend
                if hasBenchmark {
                    HStack(spacing: 16) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(lineColor)
                                .frame(width: 16, height: 2)
                            Text("Strategy")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.secondary.opacity(0.5))
                                .frame(width: 16, height: 2)
                            Text("Buy & Hold")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: - Trades Table

    private func tradesCard(_ trades: [Trade]) -> some View {
        TCard(title: "Recent Trades", icon: "arrow.left.arrow.right") {
            VStack(spacing: 0) {
                // Header
                HStack(spacing: 0) {
                    Text("Symbol").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Side").frame(width: 60, alignment: .center)
                    Text("Qty").frame(width: 100, alignment: .trailing)
                    Text("Price").frame(width: 100, alignment: .trailing)
                    Text("Fee").frame(width: 80, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
                .tracking(0.5)
                .padding(.bottom, 6)

                ForEach(Array(trades.suffix(10).enumerated()), id: \.offset) { _, trade in
                    Divider()
                    HStack(spacing: 0) {
                        Text(trade.symbol)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        TBadge(text: trade.side.rawValue, color: trade.side == .buy ? TothTheme.profit : TothTheme.loss)
                            .frame(width: 60)
                        Text(String(format: "%.4f", trade.quantity))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(TothTheme.subtle)
                            .frame(width: 100, alignment: .trailing)
                        Text(String(format: "$%.4f", trade.price))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(TothTheme.subtle)
                            .frame(width: 100, alignment: .trailing)
                        Text(String(format: "$%.4f", trade.fee))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 80, alignment: .trailing)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Walk-Forward Results

    private func walkForwardResultsView(_ result: WalkForwardResult) -> some View {
        VStack(spacing: 20) {
            // Aggregate OOS KPIs
            HStack(spacing: 12) {
                KPITile(
                    label: "OOS Return",
                    value: String(format: "%+.2f%%", result.aggregateOOS.totalReturnPct),
                    icon: "arrow.up.right.circle.fill",
                    tint: result.aggregateOOS.totalReturnPct >= 0 ? TothTheme.profit : TothTheme.loss
                )
                KPITile(
                    label: "OOS Sharpe",
                    value: String(format: "%.2f", result.aggregateOOS.sharpeRatio),
                    icon: "chart.bar.fill",
                    tint: result.aggregateOOS.sharpeRatio >= 1 ? TothTheme.profit : TothTheme.warn
                )
                KPITile(
                    label: "Overfit Ratio",
                    value: String(format: "%.2f", result.meanOverfitRatio),
                    icon: "exclamationmark.triangle.fill",
                    tint: result.meanOverfitRatio > 2 ? TothTheme.loss : result.meanOverfitRatio > 1.3 ? TothTheme.warn : TothTheme.profit
                )
                KPITile(
                    label: "Folds",
                    value: "\(result.foldCount)/\(result.requestedFoldCount)",
                    icon: "square.stack.3d.up.fill",
                    tint: .secondary
                )
            }

            if result.hasSkippedFolds {
                TCard(title: "Fold Diagnostics", icon: "exclamationmark.triangle.fill") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Completed \(result.foldCount) of \(result.requestedFoldCount) folds. Skipped: \(result.skippedFoldCount).")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(TothTheme.warn)

                        ForEach(Array(result.skippedFolds.prefix(5).enumerated()), id: \.offset) { _, skipped in
                            Text("Fold \(skipped.foldIndex + 1): \(skipped.reason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if result.skippedFolds.count > 5 {
                            Text("...and \(result.skippedFolds.count - 5) more")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }

            // Summary card
            TCard(title: "Walk-Forward Summary", icon: "arrow.triangle.2.circlepath") {
                VStack(spacing: 14) {
                    TStatRow(label: "Mode", value: result.mode.rawValue.capitalized)
                    Divider()
                    TStatRow(label: "Completed Folds", value: "\(result.foldCount)/\(result.requestedFoldCount)")
                    Divider()
                    TStatRow(label: "OOS Win Rate", value: String(format: "%.1f%%", result.aggregateOOS.winRatePct),
                             tint: result.aggregateOOS.winRatePct >= 50 ? TothTheme.profit : TothTheme.warn)
                    Divider()
                    TStatRow(label: "OOS Max Drawdown", value: String(format: "%.2f%%", result.aggregateOOS.maxDrawdownPct),
                             tint: TothTheme.loss)
                    Divider()
                    TStatRow(label: "Mean Overfit Ratio",
                             value: String(format: "%.2f", result.meanOverfitRatio),
                             tint: result.meanOverfitRatio > 2 ? TothTheme.loss : result.meanOverfitRatio > 1.3 ? TothTheme.warn : TothTheme.profit)
                }
            }

            // Per-fold table
            if !result.folds.isEmpty {
                walkForwardFoldsCard(result.folds)
            }
        }
    }

    private func walkForwardFoldsCard(_ folds: [WalkForwardFold]) -> some View {
        TCard(title: "Fold Results", icon: "tablecells") {
            VStack(spacing: 0) {
                // Header
                HStack(spacing: 0) {
                    Text("Fold").frame(width: 45, alignment: .leading)
                    Text("Train").frame(width: 55, alignment: .trailing)
                    Text("Test").frame(width: 50, alignment: .trailing)
                    Text("IS Return").frame(width: 80, alignment: .trailing)
                    Text("OOS Return").frame(width: 85, alignment: .trailing)
                    Text("IS Sharpe").frame(width: 75, alignment: .trailing)
                    Text("OOS Sharpe").frame(width: 85, alignment: .trailing)
                    Text("Overfit").frame(width: 65, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
                .tracking(0.3)
                .padding(.bottom, 6)

                ForEach(folds, id: \.foldIndex) { fold in
                    Divider()
                    HStack(spacing: 0) {
                        Text("#\(fold.foldIndex + 1)")
                            .font(.caption.weight(.medium))
                            .frame(width: 45, alignment: .leading)
                        Text("\(fold.trainSize)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 55, alignment: .trailing)
                        Text("\(fold.testSize)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 50, alignment: .trailing)
                        Text(String(format: "%+.1f%%", fold.inSampleMetrics.totalReturnPct))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(fold.inSampleMetrics.totalReturnPct >= 0 ? TothTheme.profit : TothTheme.loss)
                            .frame(width: 80, alignment: .trailing)
                        Text(String(format: "%+.1f%%", fold.outOfSampleMetrics.totalReturnPct))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(fold.outOfSampleMetrics.totalReturnPct >= 0 ? TothTheme.profit : TothTheme.loss)
                            .frame(width: 85, alignment: .trailing)
                        Text(String(format: "%.2f", fold.inSampleMetrics.sharpeRatio))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 75, alignment: .trailing)
                        Text(String(format: "%.2f", fold.outOfSampleMetrics.sharpeRatio))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(fold.outOfSampleMetrics.sharpeRatio >= 0.5 ? TothTheme.profit : TothTheme.warn)
                            .frame(width: 85, alignment: .trailing)
                        Text(String(format: "%.1f", fold.overfitRatio))
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(fold.overfitRatio > 2 ? TothTheme.loss : fold.overfitRatio > 1.3 ? TothTheme.warn : TothTheme.profit)
                            .frame(width: 65, alignment: .trailing)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Sample Data

    private func sampleCandles() -> [Candle] {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return (0..<240).map { index in
            let drift = Double(index) * 0.04
            let cycle = sin(Double(index) / 10.0) * 3.0
            let price = max(10, 100 + drift + cycle)
            let openTime = start.addingTimeInterval(Double(index) * 3_600)
            let closeTime = openTime.addingTimeInterval(3_600)
            return Candle(
                symbol: "BTCUSDT",
                openTime: openTime,
                closeTime: closeTime,
                open: price * 0.998,
                high: price * 1.002,
                low: price * 0.997,
                close: price,
                volume: 1_500 + Double(index % 50) * 10
            )
        }
    }
}

#Preview("Backtest — With Results") {
    BacktestView()
        .environmentObject(AppState.backtestPreview)
        .frame(width: 740, height: 800)
}

#Preview("Backtest — Empty") {
    BacktestView()
        .environmentObject(AppState.live)
        .frame(width: 740, height: 500)
}
