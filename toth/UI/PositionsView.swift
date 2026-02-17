import SwiftUI

struct PositionsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            header.padding(24)

            if appState.positions.isEmpty {
                emptyState
            } else {
                positionsTable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(TothTheme.viewBackground)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Positions")
                .font(.system(size: 28, weight: .bold, design: .rounded))
            Spacer()
            if !appState.positions.isEmpty {
                Text("\(appState.positions.count) open")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(TothTheme.accent.opacity(0.1))
                    .clipShape(Capsule())
            }
        }
    }

    // MARK: - Empty

    private var emptyState: some View {
        TEmptyState(
            icon: "chart.line.uptrend.xyaxis",
            title: "No Open Positions",
            subtitle: "Positions will appear here after executing trades.\nRun a trading cycle from the Dashboard."
        )
    }

    // MARK: - Table

    private var positionsTable: some View {
        VStack(spacing: 0) {
            // Header row
            HStack(spacing: 0) {
                Text("Symbol")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Qty")
                    .frame(width: 100, alignment: .trailing)
                Text("Avg Price")
                    .frame(width: 100, alignment: .trailing)
                Text("Cur Price")
                    .frame(width: 100, alignment: .trailing)
                Text("P&L")
                    .frame(width: 100, alignment: .trailing)
                Text("P&L %")
                    .frame(width: 70, alignment: .trailing)
                Text("SL / TP")
                    .frame(width: 110, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .textCase(.uppercase)
            .tracking(0.5)
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03))

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(appState.positions.enumerated()), id: \.element.id) { index, position in
                        positionRow(position, isAlt: index.isMultiple(of: 2))
                    }
                }
            }
        }
    }

    private func positionRow(_ position: Position, isAlt: Bool) -> some View {
        let currentPrice = appState.latestPrices[position.symbol] ?? position.averagePrice
        let pnl = (currentPrice - position.averagePrice) * position.quantity
        let pnlPct = position.averagePrice > 0 ? ((currentPrice - position.averagePrice) / position.averagePrice) * 100 : 0
        let pnlColor = pnl >= 0 ? TothTheme.profit : TothTheme.loss
        let stopLossPct = NSDecimalNumber(decimal: appState.container.config.stopLossPct).doubleValue
        let takeProfitPct = NSDecimalNumber(decimal: appState.container.config.takeProfitPct).doubleValue
        let atrMultiplier = appState.container.config.trailingStopATRMultiplier
        let hwm = max(position.highWaterMark, currentPrice)
        // Trailing SL: from HWM using ATR if available, else fixed pct from HWM
        let slPrice: Double
        if position.entryATR > 0 {
            slPrice = hwm - (position.entryATR * atrMultiplier)
        } else {
            slPrice = hwm * (1.0 - stopLossPct)
        }
        let tpPrice = position.averagePrice * (1.0 + takeProfitPct)

        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(pnlColor)
                    .frame(width: 3, height: 20)
                Text(position.symbol)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(String(format: "%.6f", position.quantity))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(TothTheme.subtle)
                .frame(width: 100, alignment: .trailing)

            Text(String(format: "%.2f", position.averagePrice))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(TothTheme.subtle)
                .frame(width: 100, alignment: .trailing)

            Text(String(format: "%.2f", currentPrice))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.primary)
                .frame(width: 100, alignment: .trailing)

            Text(String(format: "%+.2f", pnl))
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(pnlColor)
                .frame(width: 100, alignment: .trailing)

            Text(String(format: "%+.1f%%", pnlPct))
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(pnlColor)
                .frame(width: 70, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 2) {
                Text("SL: \(String(format: "%.2f", slPrice))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(TothTheme.loss)
                Text("TP: \(String(format: "%.2f", tpPrice))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(TothTheme.profit)
            }
            .frame(width: 110, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(isAlt ? Color.primary.opacity(0.02) : Color.clear)
    }
}

// MARK: - Shared Empty State

struct TEmptyState: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.quaternary)
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

#Preview("Positions — With Data") {
    PositionsView()
        .environmentObject(AppState.preview)
        .frame(width: 700, height: 400)
}

#Preview("Positions — Empty") {
    PositionsView()
        .environmentObject(AppState.live)
        .frame(width: 700, height: 400)
}
