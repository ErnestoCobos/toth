import Foundation

enum TradeExporter {

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    // MARK: - CSV Export (Raw Trades)

    /// Export trades as CSV string.
    static func exportCSV(trades: [Trade]) -> String {
        var lines: [String] = []
        lines.append("Date,Symbol,Side,Quantity,Price,Fee,Total")

        for t in trades {
            let date = iso.string(from: t.executedAt)
            let total: Double
            switch t.side {
            case .buy:  total = t.quantity * t.price + t.fee
            case .sell: total = -(t.quantity * t.price) + t.fee
            }
            lines.append("\(date),\(t.symbol),\(t.side.rawValue),\(String(format: "%.8f", t.quantity)),\(String(format: "%.8f", t.price)),\(String(format: "%.8f", t.fee)),\(String(format: "%.8f", total))")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Round-Trip CSV Export

    /// Export round-trip analysis as CSV.
    static func exportRoundTripsCSV(trades: [Trade], startingCapital: Double) -> String {
        let roundTrips = PerformanceCalculator.buildRoundTrips(trades: trades)
        var lines: [String] = []
        lines.append("Symbol,EntryDate,ExitDate,EntryPrice,ExitPrice,Quantity,GrossPnL,Fees,NetPnL,HoldingPeriodSec,Win")

        for rt in roundTrips {
            let entryDate = iso.string(from: rt.entryTime)
            let exitDate = iso.string(from: rt.exitTime)
            let grossPnL = (rt.exitPrice - rt.entryPrice) * rt.quantity
            let fees = rt.entryFee + rt.exitFee
            let netPnL = grossPnL - fees
            let holdingPeriod = rt.exitTime.timeIntervalSince(rt.entryTime)
            let win = netPnL > 0 ? "YES" : "NO"

            lines.append("\(rt.symbol),\(entryDate),\(exitDate),\(String(format: "%.8f", rt.entryPrice)),\(String(format: "%.8f", rt.exitPrice)),\(String(format: "%.8f", rt.quantity)),\(String(format: "%.8f", grossPnL)),\(String(format: "%.8f", fees)),\(String(format: "%.8f", netPnL)),\(Int(holdingPeriod)),\(win)")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Summary JSON Export

    /// Export performance summary as pretty-printed JSON.
    static func exportSummaryJSON(analytics: PerformanceAnalytics) -> String {
        var dict: [String: Any] = [
            "totalTrades": analytics.totalTrades,
            "winCount": analytics.winCount,
            "lossCount": analytics.lossCount,
            "winRate": analytics.winRate,
            "totalPnL": analytics.totalPnL,
            "totalFees": analytics.totalFees,
            "netPnL": analytics.netPnL,
            "profitFactor": analytics.profitFactor.isInfinite ? "Infinity" : analytics.profitFactor,
            "sharpeRatio": analytics.sharpeRatio,
            "sortinoRatio": analytics.sortinoRatio.isInfinite ? "Infinity" : analytics.sortinoRatio,
            "maxDrawdownPct": analytics.maxDrawdownPct,
            "averageWin": analytics.averageWin,
            "averageLoss": analytics.averageLoss,
            "largestWin": analytics.largestWin,
            "largestLoss": analytics.largestLoss,
            "maxConsecutiveWins": analytics.maxConsecutiveWins,
            "maxConsecutiveLosses": analytics.maxConsecutiveLosses,
            "averageHoldingPeriodSeconds": analytics.averageHoldingPeriodSeconds,
            "tradesPerDay": analytics.tradesPerDay,
            "averagePnLPerTrade": analytics.averagePnLPerTrade,
            "exportedAt": iso.string(from: Date())
        ]

        if !analytics.symbolBreakdown.isEmpty {
            dict["symbolBreakdown"] = analytics.symbolBreakdown.map { s in
                [
                    "symbol": s.symbol,
                    "trades": s.trades,
                    "winRate": s.winRate,
                    "pnl": s.pnl,
                    "averagePnL": s.averagePnL
                ] as [String: Any]
            }
        }

        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
           let jsonString = String(data: data, encoding: .utf8) {
            return jsonString
        }
        return "{}"
    }

    // MARK: - Walk-Forward Diagnostics Export

    /// Export walk-forward diagnostics as pretty-printed JSON.
    static func exportWalkForwardDiagnosticsJSON(result: WalkForwardResult) -> String {
        let aggregate: [String: Any] = [
            "totalReturnPct": result.aggregateOOS.totalReturnPct,
            "sharpeRatio": result.aggregateOOS.sharpeRatio,
            "maxDrawdownPct": result.aggregateOOS.maxDrawdownPct,
            "winRatePct": result.aggregateOOS.winRatePct
        ]

        let folds: [[String: Any]] = result.folds.map { fold in
            [
                "foldIndex": fold.foldIndex,
                "trainSize": fold.trainSize,
                "testSize": fold.testSize,
                "inSample": [
                    "totalReturnPct": fold.inSampleMetrics.totalReturnPct,
                    "sharpeRatio": fold.inSampleMetrics.sharpeRatio,
                    "maxDrawdownPct": fold.inSampleMetrics.maxDrawdownPct,
                    "winRatePct": fold.inSampleMetrics.winRatePct
                ],
                "outOfSample": [
                    "totalReturnPct": fold.outOfSampleMetrics.totalReturnPct,
                    "sharpeRatio": fold.outOfSampleMetrics.sharpeRatio,
                    "maxDrawdownPct": fold.outOfSampleMetrics.maxDrawdownPct,
                    "winRatePct": fold.outOfSampleMetrics.winRatePct
                ],
                "overfitRatio": fold.overfitRatio
            ]
        }

        let skipped: [[String: Any]] = result.skippedFolds.map { fold in
            [
                "foldIndex": fold.foldIndex,
                "reason": fold.reason
            ]
        }

        let dict: [String: Any] = [
            "mode": result.mode.rawValue,
            "requestedFoldCount": result.requestedFoldCount,
            "completedFoldCount": result.foldCount,
            "skippedFoldCount": result.skippedFoldCount,
            "aggregateOOS": aggregate,
            "meanOverfitRatio": result.meanOverfitRatio,
            "folds": folds,
            "skippedFolds": skipped,
            "exportedAt": iso.string(from: Date())
        ]

        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
           let jsonString = String(data: data, encoding: .utf8) {
            return jsonString
        }
        return "{}"
    }

    /// Export walk-forward diagnostics as CSV with summary + per-fold rows.
    static func exportWalkForwardDiagnosticsCSV(result: WalkForwardResult) -> String {
        var lines: [String] = []
        let exportedAt = iso.string(from: Date())

        lines.append("RecordType,Mode,RequestedFolds,CompletedFolds,SkippedFolds,AggregateOOSReturnPct,AggregateOOSSharpe,AggregateOOSMaxDrawdownPct,AggregateOOSWinRatePct,MeanOverfitRatio,ExportedAt")
        lines.append([
            "SUMMARY",
            result.mode.rawValue,
            "\(result.requestedFoldCount)",
            "\(result.foldCount)",
            "\(result.skippedFoldCount)",
            String(format: "%.8f", result.aggregateOOS.totalReturnPct),
            String(format: "%.8f", result.aggregateOOS.sharpeRatio),
            String(format: "%.8f", result.aggregateOOS.maxDrawdownPct),
            String(format: "%.8f", result.aggregateOOS.winRatePct),
            String(format: "%.8f", result.meanOverfitRatio),
            exportedAt
        ].map(csvEscape).joined(separator: ","))

        lines.append("")
        lines.append("Fold,Status,Reason,TrainSize,TestSize,ISReturnPct,OOSReturnPct,ISSharpe,OOSSharpe,OOSMaxDrawdownPct,OOSWinRatePct,OverfitRatio")

        let completedByFold = Dictionary(uniqueKeysWithValues: result.folds.map { ($0.foldIndex, $0) })
        let skippedByFold = Dictionary(uniqueKeysWithValues: result.skippedFolds.map { ($0.foldIndex, $0) })

        for foldIndex in 0..<result.requestedFoldCount {
            if let fold = completedByFold[foldIndex] {
                let row: [String] = [
                    "\(foldIndex + 1)",
                    "COMPLETED",
                    "",
                    "\(fold.trainSize)",
                    "\(fold.testSize)",
                    String(format: "%.8f", fold.inSampleMetrics.totalReturnPct),
                    String(format: "%.8f", fold.outOfSampleMetrics.totalReturnPct),
                    String(format: "%.8f", fold.inSampleMetrics.sharpeRatio),
                    String(format: "%.8f", fold.outOfSampleMetrics.sharpeRatio),
                    String(format: "%.8f", fold.outOfSampleMetrics.maxDrawdownPct),
                    String(format: "%.8f", fold.outOfSampleMetrics.winRatePct),
                    String(format: "%.8f", fold.overfitRatio)
                ]
                lines.append(row.map(csvEscape).joined(separator: ","))
                continue
            }

            if let skipped = skippedByFold[foldIndex] {
                let row: [String] = [
                    "\(foldIndex + 1)",
                    "SKIPPED",
                    skipped.reason,
                    "",
                    "",
                    "",
                    "",
                    "",
                    "",
                    "",
                    "",
                    ""
                ]
                lines.append(row.map(csvEscape).joined(separator: ","))
                continue
            }

            let row: [String] = [
                "\(foldIndex + 1)",
                "SKIPPED",
                "Fold did not produce output",
                "",
                "",
                "",
                "",
                "",
                "",
                "",
                "",
                ""
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - File I/O

    /// Save string to file and return URL.
    static func saveToFile(content: String, filename: String) throws -> URL {
        let fileManager = FileManager.default
        let downloadsDir = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Toth", isDirectory: true)
        do {
            try fileManager.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
            let url = downloadsDir.appendingPathComponent(filename)
            try content.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            guard shouldFallbackToTemporaryDirectory(for: error) else { throw error }
            let fallbackDir = fileManager.temporaryDirectory.appendingPathComponent("Toth", isDirectory: true)
            try fileManager.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
            let url = fallbackDir.appendingPathComponent(filename)
            try content.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    private static func shouldFallbackToTemporaryDirectory(for error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileWriteNoPermissionError {
            return true
        }

        let permissionCodes = [
            Int(POSIXErrorCode.EPERM.rawValue),
            Int(POSIXErrorCode.EACCES.rawValue)
        ]

        if nsError.domain == NSPOSIXErrorDomain, permissionCodes.contains(nsError.code) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain,
           permissionCodes.contains(underlying.code) {
            return true
        }
        return false
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return value
    }
}
