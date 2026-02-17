import SwiftUI

// MARK: - Theme

enum TothTheme {
    static let accent = Color(red: 0.20, green: 0.56, blue: 1.0)        // Electric blue
    static let profit = Color(red: 0.18, green: 0.80, blue: 0.44)       // Trading green
    static let loss   = Color(red: 0.96, green: 0.26, blue: 0.21)       // Trading red
    static let warn   = Color(red: 1.0,  green: 0.72, blue: 0.0)        // Amber
    static let subtle = Color.primary.opacity(0.55)

    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let viewBackground = Color(nsColor: .windowBackgroundColor)
    static let headerGradient = LinearGradient(
        colors: [accent, accent.opacity(0.7)],
        startPoint: .leading,
        endPoint: .trailing
    )
}

// MARK: - Sidebar

enum SidebarItem: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case positions = "Positions"
    case orders    = "Orders"
    case analytics = "Analytics"
    case backtest  = "Backtest"
    case risk      = "Risk"
    case model     = "Model"
    case logs      = "Logs"
    case settings  = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .dashboard: return "gauge.open.with.lines.needle.33percent"
        case .positions: return "chart.line.uptrend.xyaxis"
        case .orders:    return "list.bullet.rectangle.portrait"
        case .analytics: return "chart.bar.xaxis"
        case .backtest:  return "waveform.path.ecg"
        case .risk:      return "exclamationmark.shield"
        case .model:     return "brain.head.profile"
        case .logs:      return "doc.text.magnifyingglass"
        case .settings:  return "gearshape"
        }
    }
}

// MARK: - Content

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedItem: SidebarItem = .dashboard

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 960, minHeight: 640)
        .alert("Error", isPresented: showErrorBinding) {
            Button("OK") { appState.lastErrorMessage = nil }
        } message: {
            Text(appState.lastErrorMessage ?? "")
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            // Brand header
            HStack(spacing: 10) {
                Image(systemName: "chart.line.uptrend.xyaxis.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(TothTheme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("TOTH")
                        .font(.system(size: 16, weight: .black, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("Trading Terminal")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .textCase(.uppercase)
                        .tracking(1.2)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider().padding(.horizontal, 16)

            List(SidebarItem.allCases, selection: $selectedItem) { item in
                Label(item.rawValue, systemImage: item.icon)
                    .tag(item)
            }
            .listStyle(.sidebar)

            Divider().padding(.horizontal, 16)

            // Status footer
            statusFooter
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 250)
    }

    private var statusFooter: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.2))
                    .frame(width: 22, height: 22)
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(appState.coordinatorState == .running ? "Engine Active" : "Engine Idle")
                    .font(.caption.weight(.semibold))
                if let lastCycle = appState.lastCycleAt {
                    Text(lastCycle, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
        }
    }

    private var statusColor: Color {
        appState.coordinatorState == .running ? TothTheme.profit : .secondary
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailView: some View {
        switch selectedItem {
        case .dashboard: DashboardView()
        case .positions: PositionsView()
        case .orders:    OrdersView()
        case .analytics: AnalyticsView()
        case .backtest:  BacktestView()
        case .risk:      RiskView()
        case .model:     ModelView()
        case .logs:      LogsView()
        case .settings:  SettingsView()
        }
    }

    private var showErrorBinding: Binding<Bool> {
        Binding(
            get: { appState.lastErrorMessage != nil },
            set: { if !$0 { appState.lastErrorMessage = nil } }
        )
    }
}

#Preview {
    ContentView()
        .environmentObject(AppState.preview)
}
