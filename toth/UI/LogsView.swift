import SwiftUI

struct LogsView: View {
    @EnvironmentObject private var appState: AppState

    @State private var searchText: String = ""
    @State private var activeLevels: Set<String> = ["info", "warn", "error", "audit"]
    @State private var autoRefresh: Bool = false
    @State private var refreshTimer: Timer?
    @State private var expandedEntryIDs: Set<UUID> = []

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                header
                summaryStrip
                filterBar
                logListCard
            }
            .padding(24)
        }
        .background(TothTheme.viewBackground)
        .onAppear { appState.refreshLogs() }
        .onDisappear { stopAutoRefresh() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Text("Logs")
                .font(.system(size: 28, weight: .bold, design: .rounded))
            Spacer()

            Toggle(isOn: $autoRefresh) {
                Label("Auto", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption.weight(.medium))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .onChange(of: autoRefresh) { _, on in
                if on { startAutoRefresh() } else { stopAutoRefresh() }
            }

            Button {
                appState.refreshLogs()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Text("\(appState.logEntries.count) entries")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Summary Strip

    private var summaryStrip: some View {
        let entries = appState.logEntries
        let infoCount = entries.filter { $0.level == "info" }.count
        let warnCount = entries.filter { $0.level == "warn" }.count
        let errorCount = entries.filter { $0.level == "error" }.count
        let auditCount = entries.filter { $0.level == "audit" }.count

        return HStack(spacing: 16) {
            summaryTile("Info", count: infoCount, color: TothTheme.profit, icon: "info.circle.fill")
            summaryTile("Warn", count: warnCount, color: TothTheme.warn, icon: "exclamationmark.triangle.fill")
            summaryTile("Error", count: errorCount, color: TothTheme.loss, icon: "xmark.octagon.fill")
            summaryTile("Audit", count: auditCount, color: TothTheme.accent, icon: "checkmark.seal.fill")
        }
    }

    private func summaryTile(_ label: String, count: Int, color: Color, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(count)")
                    .font(.title3.weight(.bold).monospacedDigit())
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.15), lineWidth: 1)
        )
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        HStack(spacing: 10) {
            ForEach(AuditLogger.Level.allCases, id: \.rawValue) { level in
                let active = activeLevels.contains(level.rawValue)
                Button {
                    if active { activeLevels.remove(level.rawValue) }
                    else { activeLevels.insert(level.rawValue) }
                } label: {
                    Text(level.rawValue.uppercased())
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .background(active ? colorForLevel(level.rawValue).opacity(0.15) : Color.clear)
                .foregroundStyle(active ? colorForLevel(level.rawValue) : Color.secondary.opacity(0.5))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(colorForLevel(level.rawValue).opacity(active ? 0.4 : 0.15), lineWidth: 1))
            }

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                TextField("Search logs...", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .frame(width: 180)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(TothTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    // MARK: - Log List

    private var filteredEntries: [AuditLogger.Entry] {
        appState.logEntries.filter { entry in
            guard activeLevels.contains(entry.level) else { return false }
            if searchText.isEmpty { return true }
            let query = searchText.lowercased()
            return entry.message.lowercased().contains(query)
                || entry.category.lowercased().contains(query)
                || (entry.data?.values.joined(separator: " ").lowercased().contains(query) ?? false)
        }
    }

    private var logListCard: some View {
        TCard(title: "Recent Activity (\(filteredEntries.count))", icon: "list.clipboard.fill") {
            if filteredEntries.isEmpty {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.largeTitle)
                            .foregroundStyle(.quaternary)
                        Text("No matching log entries")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 32)
                    Spacer()
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(filteredEntries) { entry in
                        logRow(entry)
                        if entry.id != filteredEntries.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Log Row (2-line layout)

    private func logRow(_ entry: AuditLogger.Entry) -> some View {
        let isExpanded = expandedEntryIDs.contains(entry.id)
        let hasData = entry.data != nil && !(entry.data?.isEmpty ?? true)
        let levelColor = colorForLevel(entry.level)

        return VStack(alignment: .leading, spacing: 4) {
            // Line 1: level indicator + timestamp + category + expand
            HStack(spacing: 8) {
                // Color dot
                Circle()
                    .fill(levelColor)
                    .frame(width: 8, height: 8)

                // Level badge
                Text(entry.level.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundStyle(.white)
                    .background(levelColor)
                    .clipShape(Capsule())

                // Timestamp
                Text(formatTimestamp(entry.ts))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)

                // Category tag
                Text(entry.category)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(Capsule())

                Spacer()

                // Expand chevron
                if hasData {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            if isExpanded { expandedEntryIDs.remove(entry.id) }
                            else { expandedEntryIDs.insert(entry.id) }
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Line 2: message (full width)
            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(isExpanded ? nil : 3)
                .padding(.leading, 16)

            // Line 3 (optional): expanded data dict
            if isExpanded, let data = entry.data, !data.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(data.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                        HStack(spacing: 4) {
                            Text("\(key):")
                                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                .foregroundStyle(TothTheme.accent)
                            Text(value)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.leading, 16)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    // MARK: - Helpers

    private func colorForLevel(_ level: String) -> Color {
        switch level {
        case "info":  return TothTheme.profit
        case "warn":  return TothTheme.warn
        case "error": return TothTheme.loss
        case "audit": return TothTheme.accent
        default:      return .secondary
        }
    }

    private func formatTimestamp(_ iso: String) -> String {
        // Display HH:mm:ss from ISO8601 timestamp
        if let tIndex = iso.firstIndex(of: "T") {
            let time = iso[iso.index(after: tIndex)...]
            let clean = time.replacingOccurrences(of: "Z", with: "")
            let parts = clean.split(separator: ":")
            if parts.count >= 3 {
                return "\(parts[0]):\(parts[1]):\(parts[2].prefix(2))"
            }
            return String(clean.prefix(8))
        }
        return String(iso.suffix(8))
    }

    private func startAutoRefresh() {
        stopAutoRefresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            Task { @MainActor in
                appState.refreshLogs()
            }
        }
    }

    private func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}

#Preview("Logs") {
    LogsView()
        .environmentObject(AppState.preview)
        .frame(width: 900, height: 700)
}
