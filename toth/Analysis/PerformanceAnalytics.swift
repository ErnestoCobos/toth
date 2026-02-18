import Foundation

/// Aggregated performance analytics computed from trade history.
struct PerformanceAnalytics: Sendable {
    // Overall
    let totalTrades: Int
    let winCount: Int
    let lossCount: Int
    let winRate: Double               // 0-100
    let totalPnL: Double              // sum of realized P&L
    let totalFees: Double
    let netPnL: Double                // totalPnL - totalFees
    let averagePnLPerTrade: Double
    let profitFactor: Double          // gross profit / gross loss

    // Risk
    let maxDrawdownPct: Double        // from equity curve
    let sharpeRatio: Double
    let sortinoRatio: Double
    let averageWin: Double
    let averageLoss: Double
    let largestWin: Double
    let largestLoss: Double
    let maxConsecutiveWins: Int
    let maxConsecutiveLosses: Int

    // Per-symbol breakdown
    let symbolBreakdown: [SymbolPerformance]

    // Equity curve
    let equityCurve: [EquityPoint]

    // Time analysis
    let averageHoldingPeriodSeconds: TimeInterval
    let tradesPerDay: Double

    static let empty = PerformanceAnalytics(
        totalTrades: 0, winCount: 0, lossCount: 0, winRate: 0, totalPnL: 0,
        totalFees: 0, netPnL: 0, averagePnLPerTrade: 0, profitFactor: 0,
        maxDrawdownPct: 0, sharpeRatio: 0, sortinoRatio: 0,
        averageWin: 0, averageLoss: 0, largestWin: 0, largestLoss: 0,
        maxConsecutiveWins: 0, maxConsecutiveLosses: 0,
        symbolBreakdown: [], equityCurve: [], averageHoldingPeriodSeconds: 0, tradesPerDay: 0
    )
}

struct SymbolPerformance: Identifiable, Sendable {
    var id: String { symbol }
    let symbol: String
    let trades: Int
    let pnl: Double
    let winRate: Double
    let averagePnL: Double
}

struct EquityPoint: Identifiable, Sendable {
    let id: Int
    let date: Date
    let equity: Double
}

/// Computes PerformanceAnalytics from a list of trades and starting capital.
enum PerformanceCalculator {

    /// Round-trip: a buy followed by a sell (or vice versa) for the same symbol.
    struct RoundTrip {
        let symbol: String
        let entryPrice: Double
        let exitPrice: Double
        let quantity: Double
        let entryFee: Double
        let exitFee: Double
        let entryTime: Date
        let exitTime: Date

        var grossPnL: Double { (exitPrice - entryPrice) * quantity }
        var fees: Double { entryFee + exitFee }
        var netPnL: Double { grossPnL - fees }
        var isWin: Bool { netPnL > 0 }
        var holdingPeriod: TimeInterval { exitTime.timeIntervalSince(entryTime) }
    }

    /// Main computation entry point.
    static func compute(trades: [Trade], startingCapital: Double) -> PerformanceAnalytics {
        guard !trades.isEmpty else { return .empty }

        let roundTrips = buildRoundTrips(trades: trades)
        guard !roundTrips.isEmpty else {
            return PerformanceAnalytics(
                totalTrades: trades.count, winCount: 0, lossCount: 0, winRate: 0,
                totalPnL: 0, totalFees: trades.reduce(0) { $0 + $1.fee }, netPnL: 0,
                averagePnLPerTrade: 0, profitFactor: 0,
                maxDrawdownPct: 0, sharpeRatio: 0, sortinoRatio: 0,
                averageWin: 0, averageLoss: 0, largestWin: 0, largestLoss: 0,
                maxConsecutiveWins: 0, maxConsecutiveLosses: 0,
                symbolBreakdown: [], equityCurve: [], averageHoldingPeriodSeconds: 0, tradesPerDay: 0
            )
        }

        // Win/Loss
        let wins = roundTrips.filter(\.isWin)
        let losses = roundTrips.filter { !$0.isWin }
        let winRate = Double(wins.count) / Double(roundTrips.count) * 100
        let totalPnL = roundTrips.reduce(0.0) { $0 + $1.grossPnL }
        let totalFees = roundTrips.reduce(0.0) { $0 + $1.fees }
        let netPnL = totalPnL - totalFees
        let avgPnL = netPnL / Double(roundTrips.count)

        let grossProfit = wins.reduce(0.0) { $0 + $1.netPnL }
        let grossLoss = abs(losses.reduce(0.0) { $0 + $1.netPnL })
        let profitFactor = grossLoss > 0 ? grossProfit / grossLoss : (grossProfit > 0 ? Double.infinity : 0)

        let avgWin = wins.isEmpty ? 0 : wins.reduce(0.0) { $0 + $1.netPnL } / Double(wins.count)
        let avgLoss = losses.isEmpty ? 0 : losses.reduce(0.0) { $0 + $1.netPnL } / Double(losses.count)
        let largestWin = roundTrips.map(\.netPnL).max() ?? 0
        let largestLoss = roundTrips.map(\.netPnL).min() ?? 0

        // Consecutive wins/losses
        let (maxConsWins, maxConsLosses) = consecutiveStreaks(roundTrips: roundTrips)

        // Equity curve
        var equity = startingCapital
        var equityCurve: [EquityPoint] = [EquityPoint(id: 0, date: roundTrips.first!.entryTime, equity: equity)]
        for (i, rt) in roundTrips.enumerated() {
            equity += rt.netPnL
            equityCurve.append(EquityPoint(id: i + 1, date: rt.exitTime, equity: equity))
        }

        let equityValues = equityCurve.map(\.equity)
        let maxDD = TechnicalIndicators.maxDrawdown(equityCurve: equityValues) * 100

        // Returns for Sharpe/Sortino
        let returns = roundTrips.map { $0.netPnL / startingCapital }
        let sharpe = computeSharpe(returns: returns)
        let sortino = computeSortino(returns: returns)

        // Per-symbol breakdown
        let symbolBreakdown = computeSymbolBreakdown(roundTrips: roundTrips)

        // Time analysis
        let avgHolding = roundTrips.reduce(0.0) { $0 + $1.holdingPeriod } / Double(roundTrips.count)
        let sortedDates = roundTrips.map(\.exitTime).sorted()
        let tradesPerDay: Double
        if let first = sortedDates.first, let last = sortedDates.last {
            let days = max(1, last.timeIntervalSince(first) / 86400)
            tradesPerDay = Double(roundTrips.count) / days
        } else {
            tradesPerDay = 0
        }

        return PerformanceAnalytics(
            totalTrades: roundTrips.count,
            winCount: wins.count,
            lossCount: losses.count,
            winRate: winRate,
            totalPnL: totalPnL,
            totalFees: totalFees,
            netPnL: netPnL,
            averagePnLPerTrade: avgPnL,
            profitFactor: profitFactor,
            maxDrawdownPct: maxDD,
            sharpeRatio: sharpe,
            sortinoRatio: sortino,
            averageWin: avgWin,
            averageLoss: avgLoss,
            largestWin: largestWin,
            largestLoss: largestLoss,
            maxConsecutiveWins: maxConsWins,
            maxConsecutiveLosses: maxConsLosses,
            symbolBreakdown: symbolBreakdown,
            equityCurve: equityCurve,
            averageHoldingPeriodSeconds: avgHolding,
            tradesPerDay: tradesPerDay
        )
    }

    // MARK: - Round-trip Builder

    /// Match buys and sells into round trips (FIFO).
    static func buildRoundTrips(trades: [Trade]) -> [RoundTrip] {
        var openPositions: [String: [(trade: Trade, remaining: Double)]] = [:]
        var roundTrips: [RoundTrip] = []

        let sorted = trades.sorted { $0.executedAt < $1.executedAt }

        for trade in sorted {
            if trade.side == .buy {
                openPositions[trade.symbol, default: []].append((trade: trade, remaining: trade.quantity))
            } else {
                // Sell — match against open buys FIFO
                var sellQty = trade.quantity
                while sellQty > 1e-12, var opens = openPositions[trade.symbol], !opens.isEmpty {
                    var entry = opens.removeFirst()
                    let matchQty = min(entry.remaining, sellQty)

                    let entryFee = entry.trade.fee * (matchQty / entry.trade.quantity)
                    let exitFee = trade.fee * (matchQty / trade.quantity)

                    roundTrips.append(RoundTrip(
                        symbol: trade.symbol,
                        entryPrice: entry.trade.price,
                        exitPrice: trade.price,
                        quantity: matchQty,
                        entryFee: entryFee,
                        exitFee: exitFee,
                        entryTime: entry.trade.executedAt,
                        exitTime: trade.executedAt
                    ))

                    entry.remaining -= matchQty
                    sellQty -= matchQty

                    if entry.remaining > 1e-12 {
                        opens.insert(entry, at: 0)
                    }
                    openPositions[trade.symbol] = opens
                }
            }
        }
        return roundTrips
    }

    // MARK: - Helpers

    private static func consecutiveStreaks(roundTrips: [RoundTrip]) -> (wins: Int, losses: Int) {
        var maxWins = 0, maxLosses = 0
        var currentWins = 0, currentLosses = 0
        for rt in roundTrips {
            if rt.isWin {
                currentWins += 1
                currentLosses = 0
                maxWins = max(maxWins, currentWins)
            } else {
                currentLosses += 1
                currentWins = 0
                maxLosses = max(maxLosses, currentLosses)
            }
        }
        return (maxWins, maxLosses)
    }

    private static func computeSharpe(returns: [Double]) -> Double {
        guard returns.count > 1 else { return 0 }
        let mean = returns.reduce(0, +) / Double(returns.count)
        let variance = returns.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(returns.count - 1)
        let stdDev = sqrt(variance)
        guard stdDev > 1e-10 else { return 0 }
        return (mean / stdDev) * sqrt(Double(returns.count))
    }

    private static func computeSortino(returns: [Double]) -> Double {
        guard returns.count > 1 else { return 0 }
        let mean = returns.reduce(0, +) / Double(returns.count)
        let downsideReturns = returns.filter { $0 < 0 }
        guard !downsideReturns.isEmpty else { return mean > 0 ? Double.infinity : 0 }
        let downsideVariance = downsideReturns.reduce(0.0) { $0 + $1 * $1 } / Double(downsideReturns.count)
        let downsideDev = sqrt(downsideVariance)
        guard downsideDev > 1e-10 else { return 0 }
        return (mean / downsideDev) * sqrt(Double(returns.count))
    }

    private static func computeSymbolBreakdown(roundTrips: [RoundTrip]) -> [SymbolPerformance] {
        var bySymbol: [String: [RoundTrip]] = [:]
        for rt in roundTrips {
            bySymbol[rt.symbol, default: []].append(rt)
        }
        return bySymbol.map { symbol, rts in
            let wins = rts.filter(\.isWin).count
            let pnl = rts.reduce(0.0) { $0 + $1.netPnL }
            let avgPnl = pnl / Double(rts.count)
            return SymbolPerformance(
                symbol: symbol,
                trades: rts.count,
                pnl: pnl,
                winRate: Double(wins) / Double(rts.count) * 100,
                averagePnL: avgPnl
            )
        }.sorted { $0.pnl > $1.pnl }
    }
}
