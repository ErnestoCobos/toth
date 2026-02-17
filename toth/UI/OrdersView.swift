import SwiftUI

struct OrdersView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            header.padding(24)

            if appState.openOrders.isEmpty {
                TEmptyState(
                    icon: "list.bullet.rectangle.portrait",
                    title: "No Orders",
                    subtitle: "Orders from the trading engine will appear here.\nStart a paper trading cycle to see activity."
                )
            } else {
                ordersTable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(TothTheme.viewBackground)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Orders")
                .font(.system(size: 28, weight: .bold, design: .rounded))
            Spacer()
            if !appState.openOrders.isEmpty {
                Text("\(appState.openOrders.count) total")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(TothTheme.accent.opacity(0.1))
                    .clipShape(Capsule())
            }
        }
    }

    // MARK: - Table

    private var ordersTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Symbol")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Side")
                    .frame(width: 70, alignment: .center)
                Text("Type")
                    .frame(width: 70, alignment: .center)
                Text("Quantity")
                    .frame(width: 120, alignment: .trailing)
                Text("Price")
                    .frame(width: 120, alignment: .trailing)
                Text("Status")
                    .frame(width: 90, alignment: .center)
                Text("Time")
                    .frame(width: 120, alignment: .trailing)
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
                    ForEach(Array(appState.openOrders.enumerated()), id: \.element.id) { index, order in
                        orderRow(order, isAlt: index.isMultiple(of: 2))
                    }
                }
            }
        }
    }

    private func orderRow(_ order: Order, isAlt: Bool) -> some View {
        HStack(spacing: 0) {
            Text(order.symbol)
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)

            TBadge(text: order.side.rawValue, color: order.side == .buy ? TothTheme.profit : TothTheme.loss)
                .frame(width: 70)

            Text(order.type.rawValue)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(width: 70)

            Text(String(format: "%.6f", order.quantity))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(TothTheme.subtle)
                .frame(width: 120, alignment: .trailing)

            Text(String(format: "$%.4f", order.price))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(TothTheme.subtle)
                .frame(width: 120, alignment: .trailing)

            TBadge(text: order.status.rawValue, color: statusColor(order.status))
                .frame(width: 90)

            Text(order.createdAt.formatted(date: .omitted, time: .shortened))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 120, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(isAlt ? Color.primary.opacity(0.02) : Color.clear)
    }

    private func statusColor(_ status: OrderStatus) -> Color {
        switch status {
        case .filled: return TothTheme.profit
        case .new, .partiallyFilled: return TothTheme.accent
        case .canceled, .expired: return TothTheme.warn
        case .rejected: return TothTheme.loss
        }
    }
}

#Preview("Orders — With Data") {
    OrdersView()
        .environmentObject(AppState.preview)
        .frame(width: 760, height: 400)
}

#Preview("Orders — Empty") {
    OrdersView()
        .environmentObject(AppState.live)
        .frame(width: 760, height: 400)
}
