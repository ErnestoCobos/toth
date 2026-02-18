import SwiftUI

struct ModelView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                HStack {
                    Text("ML Model")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                    Spacer()
                }

                if appState.container.config.lunarCrushEnabled {
                    HStack(spacing: 16) {
                        inferenceCard
                        socialCard
                    }
                } else {
                    inferenceCard
                }

                strategyCard
                symbolsCard
            }
            .padding(24)
        }
        .background(TothTheme.viewBackground)
    }

    // MARK: - Inference

    private var inferenceCard: some View {
        let config = appState.container.config
        return TCard(title: "Inference Engine", icon: "cpu.fill") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(TothTheme.accent.opacity(0.12))
                            .frame(width: 40, height: 40)
                        Image(systemName: config.mlMode == .coreML ? "desktopcomputer" : "server.rack")
                            .font(.title3)
                            .foregroundStyle(TothTheme.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(config.mlMode == .coreML ? "Core ML" : "Python Service")
                            .font(.subheadline.weight(.semibold))
                        Text(config.mlMode == .coreML
                             ? "On-device inference via Apple Neural Engine"
                             : "Remote inference via HTTP endpoint")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                if config.mlMode == .pythonService {
                    Divider()
                    HStack {
                        Text("Endpoint")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text(config.pythonServiceURL)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: - Social

    private var socialCard: some View {
        let config = appState.container.config
        return TCard(title: "Social Signals", icon: "person.3.fill") {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(config.lunarCrushEnabled ? TothTheme.profit.opacity(0.12) : Color.secondary.opacity(0.08))
                            .frame(width: 40, height: 40)
                        Image(systemName: config.lunarCrushEnabled ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                            .font(.title3)
                            .foregroundStyle(config.lunarCrushEnabled ? TothTheme.profit : .secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("LunarCrush")
                            .font(.subheadline.weight(.semibold))
                        Text(config.lunarCrushEnabled ? "Active" : "Disabled")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(config.lunarCrushEnabled ? TothTheme.profit : Color.secondary)
                    }
                }

                if config.lunarCrushEnabled {
                    Divider()
                    TStatRow(
                        label: "Staleness Threshold",
                        value: formatDuration(config.socialStalenessThresholdSeconds),
                        tint: TothTheme.subtle
                    )
                    Divider()
                    TStatRow(
                        label: "Status",
                        value: appState.socialDataStatus,
                        tint: TothTheme.subtle
                    )
                }
            }
        }
    }

    // MARK: - Strategy

    private var strategyCard: some View {
        TCard(title: "Hybrid Signal Strategy", icon: "waveform.path.ecg") {
            HStack(alignment: .top, spacing: 32) {
                VStack(spacing: 14) {
                    paramRow("Fast EMA", value: "12", icon: "bolt")
                    Divider()
                    paramRow("Slow EMA", value: "26", icon: "tortoise")
                    Divider()
                    paramRow("RSI Period", value: "14", icon: "gauge.with.dots.needle.bottom.50percent")
                }
                Divider()
                VStack(spacing: 14) {
                    paramRow("Vol Lookback", value: "20", icon: "chart.bar.xaxis")
                    Divider()
                    paramRow("Time Frame", value: appState.container.config.timeFrame, icon: "clock")
                    Divider()
                    paramRow("Universe", value: "\(appState.container.config.universeSize)", icon: "globe")
                }
            }
        }
    }

    // MARK: - Symbols

    private var symbolsCard: some View {
        TCard(title: "Trading Universe", icon: "bitcoinsign.circle.fill") {
            FlowLayout(spacing: 8) {
                ForEach(appState.container.config.tradingSymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(TothTheme.accent.opacity(0.10))
                        .foregroundStyle(TothTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
    }

    // MARK: - Helpers

    private func paramRow(_ label: String, value: String, icon: String) -> some View {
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

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds) / 3600
        let mins = (Int(seconds) % 3600) / 60
        if hours > 0 && mins > 0 { return "\(hours)h \(mins)m" }
        if hours > 0 { return "\(hours)h" }
        return "\(mins)m"
    }
}

// MARK: - FlowLayout

struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(in: proposal.width ?? 0, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = layout(in: bounds.width, subviews: subviews)
        for (index, offset) in result.offsets.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + offset.x, y: bounds.minY + offset.y),
                proposal: .unspecified
            )
        }
    }

    private func layout(in width: CGFloat, subviews: Subviews) -> (offsets: [CGPoint], size: CGSize) {
        var offsets: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineH: CGFloat = 0
        var maxW: CGFloat = 0

        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x + s.width > width, x > 0 {
                x = 0; y += lineH + spacing; lineH = 0
            }
            offsets.append(CGPoint(x: x, y: y))
            lineH = max(lineH, s.height)
            x += s.width + spacing
            maxW = max(maxW, x)
        }
        return (offsets, CGSize(width: maxW, height: y + lineH))
    }
}

#Preview("ML Model") {
    ModelView()
        .environmentObject(AppState.preview)
        .frame(width: 740, height: 600)
}
