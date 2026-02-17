import Foundation
import Testing
@testable import toth

@MainActor
struct TradeExporterTests {

    // MARK: - Helpers

    private func makeTrade(
        symbol: String = "BTCUSDT",
        side: OrderSide,
        quantity: Double = 1.0,
        price: Double,
        fee: Double = 0.1,
        timeOffset: TimeInterval = 0
    ) -> Trade {
        Trade(
            symbol: symbol,
            side: side,
            quantity: quantity,
            price: price,
            fee: fee,
            executedAt: Date(timeIntervalSince1970: 1_700_000_000 + timeOffset)
        )
    }

    private func makeWalkForwardResultForExport() -> WalkForwardResult {
        let fold0 = WalkForwardFold(
            foldIndex: 0,
            trainSize: 40,
            testSize: 20,
            inSampleMetrics: Metrics(totalReturnPct: 5.0, sharpeRatio: 1.2, maxDrawdownPct: 3.0, winRatePct: 58),
            outOfSampleMetrics: Metrics(totalReturnPct: 2.5, sharpeRatio: 0.9, maxDrawdownPct: 4.0, winRatePct: 55),
            overfitRatio: 1.33
        )
        let skipped1 = WalkForwardSkippedFold(
            foldIndex: 1,
            reason: "Training window too small, expected >= 30"
        )
        let fold2 = WalkForwardFold(
            foldIndex: 2,
            trainSize: 60,
            testSize: 20,
            inSampleMetrics: Metrics(totalReturnPct: 6.0, sharpeRatio: 1.4, maxDrawdownPct: 2.5, winRatePct: 60),
            outOfSampleMetrics: Metrics(totalReturnPct: 3.1, sharpeRatio: 1.1, maxDrawdownPct: 3.8, winRatePct: 57),
            overfitRatio: 1.27
        )

        return WalkForwardResult(
            mode: .anchored,
            requestedFoldCount: 3,
            folds: [fold0, fold2],
            skippedFolds: [skipped1],
            aggregateOOS: Metrics(totalReturnPct: 2.8, sharpeRatio: 1.0, maxDrawdownPct: 3.9, winRatePct: 56),
            meanOverfitRatio: 1.30
        )
    }

    // MARK: - Empty CSV

    @Test
    func emptyCsvHasHeaderOnly() {
        let csv = TradeExporter.exportCSV(trades: [])
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 1)
        #expect(lines[0] == "Date,Symbol,Side,Quantity,Price,Fee,Total")
    }

    // MARK: - Walk-Forward Diagnostics JSON

    @Test
    func walkForwardDiagnosticsJsonContainsExpectedKeys() {
        let result = makeWalkForwardResultForExport()
        let json = TradeExporter.exportWalkForwardDiagnosticsJSON(result: result)

        #expect(json.contains("\"mode\""))
        #expect(json.contains("\"requestedFoldCount\""))
        #expect(json.contains("\"completedFoldCount\""))
        #expect(json.contains("\"skippedFoldCount\""))
        #expect(json.contains("\"aggregateOOS\""))
        #expect(json.contains("\"folds\""))
        #expect(json.contains("\"skippedFolds\""))
        #expect(json.contains("\"meanOverfitRatio\""))
    }

    // MARK: - Walk-Forward Diagnostics CSV

    @Test
    func walkForwardDiagnosticsCsvContainsSummaryAndFoldStatuses() {
        let result = makeWalkForwardResultForExport()
        let csv = TradeExporter.exportWalkForwardDiagnosticsCSV(result: result)

        #expect(csv.contains("RecordType,Mode,RequestedFolds,CompletedFolds,SkippedFolds"))
        #expect(csv.contains("SUMMARY,anchored,3,2,1"))
        #expect(csv.contains("Fold,Status,Reason"))
        #expect(csv.contains("1,COMPLETED"))
        #expect(csv.contains("2,SKIPPED"))
        #expect(csv.contains("3,COMPLETED"))
    }

    @Test
    func walkForwardDiagnosticsCsvEscapesReasonWithComma() {
        let result = makeWalkForwardResultForExport()
        let csv = TradeExporter.exportWalkForwardDiagnosticsCSV(result: result)

        #expect(csv.contains("\"Training window too small, expected >= 30\""))
    }

    // MARK: - Single Trade CSV

    @Test
    func singleTradeCsvHasTwoLines() {
        let trades = [makeTrade(side: .buy, price: 50_000, fee: 0.5)]
        let csv = TradeExporter.exportCSV(trades: trades)
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 2)
        #expect(lines[1].contains("BTCUSDT"))
        #expect(lines[1].contains("BUY"))
    }

    // MARK: - Three Trade CSV

    @Test
    func threeTradesProducesFourLines() {
        let trades = [
            makeTrade(side: .buy, price: 100, timeOffset: 0),
            makeTrade(side: .sell, price: 110, timeOffset: 3600),
            makeTrade(symbol: "ETHUSDT", side: .buy, price: 3000, timeOffset: 7200)
        ]
        let csv = TradeExporter.exportCSV(trades: trades)
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 4) // header + 3 trades
    }

    // MARK: - CSV Side Values

    @Test
    func csvContainsCorrectSideValues() {
        let trades = [
            makeTrade(side: .buy, price: 100),
            makeTrade(side: .sell, price: 110, timeOffset: 3600)
        ]
        let csv = TradeExporter.exportCSV(trades: trades)
        #expect(csv.contains("BUY"))
        #expect(csv.contains("SELL"))
    }

    // MARK: - Round-Trip CSV Empty Input

    @Test
    func roundTripCsvEmptyTradesHasHeaderOnly() {
        let csv = TradeExporter.exportRoundTripsCSV(trades: [], startingCapital: 10_000)
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 1)
        #expect(lines[0].hasPrefix("Symbol,EntryDate,ExitDate"))
    }

    // MARK: - Round-Trip CSV With Trades

    @Test
    func roundTripCsvWithOnePair() {
        let trades = [
            makeTrade(side: .buy, price: 100, fee: 0.5, timeOffset: 0),
            makeTrade(side: .sell, price: 110, fee: 0.5, timeOffset: 3600)
        ]
        let csv = TradeExporter.exportRoundTripsCSV(trades: trades, startingCapital: 10_000)
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 2) // header + 1 round trip
        #expect(lines[1].contains("BTCUSDT"))
        #expect(lines[1].contains("YES")) // Winning trade
    }

    // MARK: - Round-Trip Win/Loss

    @Test
    func roundTripCsvMarksWinAndLossCorrectly() {
        let trades = [
            // Win
            makeTrade(side: .buy, price: 100, fee: 0, timeOffset: 0),
            makeTrade(side: .sell, price: 120, fee: 0, timeOffset: 3600),
            // Loss
            makeTrade(side: .buy, price: 100, fee: 0, timeOffset: 7200),
            makeTrade(side: .sell, price: 90, fee: 0, timeOffset: 10800)
        ]
        let csv = TradeExporter.exportRoundTripsCSV(trades: trades, startingCapital: 10_000)
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 3) // header + 2 round trips
        #expect(lines[1].hasSuffix("YES"))
        #expect(lines[2].hasSuffix("NO"))
    }

    // MARK: - Summary JSON Contains Keys

    @Test
    func summaryJsonContainsExpectedKeys() {
        let analytics = PerformanceAnalytics(
            totalTrades: 5, winCount: 3, lossCount: 2, winRate: 60.0,
            totalPnL: 150, totalFees: 10, netPnL: 140,
            averagePnLPerTrade: 28, profitFactor: 2.5,
            maxDrawdownPct: 3.5, sharpeRatio: 1.5, sortinoRatio: 2.0,
            averageWin: 80, averageLoss: -45, largestWin: 120, largestLoss: -60,
            maxConsecutiveWins: 3, maxConsecutiveLosses: 1,
            symbolBreakdown: [], equityCurve: [],
            averageHoldingPeriodSeconds: 5400, tradesPerDay: 2.5
        )
        let json = TradeExporter.exportSummaryJSON(analytics: analytics)

        #expect(json.contains("\"totalTrades\""))
        #expect(json.contains("\"winRate\""))
        #expect(json.contains("\"netPnL\""))
        #expect(json.contains("\"profitFactor\""))
        #expect(json.contains("\"sharpeRatio\""))
        #expect(json.contains("\"maxDrawdownPct\""))
        #expect(json.contains("\"exportedAt\""))
    }

    // MARK: - Summary JSON With Symbol Breakdown

    @Test
    func summaryJsonIncludesSymbolBreakdown() {
        let analytics = PerformanceAnalytics(
            totalTrades: 3, winCount: 2, lossCount: 1, winRate: 66.7,
            totalPnL: 100, totalFees: 5, netPnL: 95,
            averagePnLPerTrade: 31.67, profitFactor: 3.0,
            maxDrawdownPct: 2.0, sharpeRatio: 1.2, sortinoRatio: 1.8,
            averageWin: 60, averageLoss: -20, largestWin: 80, largestLoss: -20,
            maxConsecutiveWins: 2, maxConsecutiveLosses: 1,
            symbolBreakdown: [
                SymbolPerformance(symbol: "BTCUSDT", trades: 2, pnl: 80, winRate: 100, averagePnL: 40),
                SymbolPerformance(symbol: "ETHUSDT", trades: 1, pnl: -20, winRate: 0, averagePnL: -20)
            ],
            equityCurve: [],
            averageHoldingPeriodSeconds: 3600, tradesPerDay: 1.0
        )
        let json = TradeExporter.exportSummaryJSON(analytics: analytics)

        #expect(json.contains("\"symbolBreakdown\""))
        #expect(json.contains("BTCUSDT"))
        #expect(json.contains("ETHUSDT"))
    }

    // MARK: - Summary JSON Handles Infinity

    @Test
    func summaryJsonHandlesInfinity() {
        let analytics = PerformanceAnalytics(
            totalTrades: 1, winCount: 1, lossCount: 0, winRate: 100,
            totalPnL: 50, totalFees: 1, netPnL: 49,
            averagePnLPerTrade: 49, profitFactor: .infinity,
            maxDrawdownPct: 0, sharpeRatio: 0, sortinoRatio: .infinity,
            averageWin: 49, averageLoss: 0, largestWin: 49, largestLoss: 0,
            maxConsecutiveWins: 1, maxConsecutiveLosses: 0,
            symbolBreakdown: [], equityCurve: [],
            averageHoldingPeriodSeconds: 3600, tradesPerDay: 1
        )
        let json = TradeExporter.exportSummaryJSON(analytics: analytics)

        // Infinity should be stringified, not cause JSON serialization failure
        #expect(json.contains("\"Infinity\""))
        #expect(!json.isEmpty)
        #expect(json != "{}")
    }

    // MARK: - Summary JSON Empty Analytics

    @Test
    func summaryJsonEmptyAnalytics() {
        let json = TradeExporter.exportSummaryJSON(analytics: .empty)
        #expect(json.contains("\"totalTrades\""))
        #expect(json.contains("\"netPnL\""))
    }

    // MARK: - File Save

    @Test
    func saveToFileCreatesFile() throws {
        let content = "test,data\n1,2"
        let filename = "toth-test-\(UUID().uuidString).csv"

        let url = try TradeExporter.saveToFile(content: content, filename: filename)
        #expect(FileManager.default.fileExists(atPath: url.path))

        // Read back
        let readBack = try String(contentsOf: url, encoding: .utf8)
        #expect(readBack == content)

        // Clean up
        try? FileManager.default.removeItem(at: url)
    }
}
