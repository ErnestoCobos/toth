import Foundation

/// Tracks runtime risk state for circuit breaker enforcement.
/// Maintains start-of-day equity, peak equity, and trip flags.
/// Resets daily loss breaker at UTC midnight.
actor RiskState {
    // MARK: - Configuration

    private let maxDailyLossPct: Double
    private let maxDrawdownPct: Double

    // MARK: - State

    private(set) var startOfDayEquity: Double
    private(set) var peakEquity: Double
    private(set) var dailyLossTripped: Bool = false
    private(set) var drawdownTripped: Bool = false
    private var lastResetDay: Int // Day-of-year for daily reset

    // MARK: - Init

    init(maxDailyLossPct: Decimal, maxDrawdownPct: Decimal, initialEquity: Double = 0) {
        self.maxDailyLossPct = NSDecimalNumber(decimal: maxDailyLossPct).doubleValue
        self.maxDrawdownPct = NSDecimalNumber(decimal: maxDrawdownPct).doubleValue
        self.startOfDayEquity = initialEquity
        self.peakEquity = initialEquity
        self.lastResetDay = Self.utcDayOfYear()
    }

    // MARK: - Public API

    /// Call at the start of every trading cycle with current portfolio equity.
    /// Returns (allowed: Bool, reason: String).
    func checkCircuitBreakers(currentEquity: Double) -> (allowed: Bool, reason: String) {
        resetDailyIfNeeded()

        // Sticky: once tripped, stay tripped until explicit reset
        if dailyLossTripped {
            return (allowed: false, reason: "HALTED: Daily loss limit (manual reset required)")
        }
        if drawdownTripped {
            return (allowed: false, reason: "HALTED: Max drawdown limit (manual reset required)")
        }

        // Initialize start-of-day and peak on first call
        if startOfDayEquity <= 0 {
            startOfDayEquity = currentEquity
        }
        if currentEquity > peakEquity {
            peakEquity = currentEquity
        }

        // Daily loss check
        if startOfDayEquity > 0 {
            let dailyLossPct = (startOfDayEquity - currentEquity) / startOfDayEquity
            if dailyLossPct >= maxDailyLossPct {
                dailyLossTripped = true
                return (allowed: false, reason: "Daily loss limit reached (\(String(format: "%.2f", dailyLossPct * 100))%)")
            }
        }

        // Drawdown check
        if peakEquity > 0 {
            let drawdownPct = (peakEquity - currentEquity) / peakEquity
            if drawdownPct >= maxDrawdownPct {
                drawdownTripped = true
                return (allowed: false, reason: "Max drawdown limit reached (\(String(format: "%.2f", drawdownPct * 100))%)")
            }
        }

        return (allowed: true, reason: "")
    }

    /// Update peak equity after a profitable cycle.
    func updatePeakEquity(_ equity: Double) {
        if equity > peakEquity {
            peakEquity = equity
        }
    }

    /// Manually engage a sticky halt (e.g., reconciliation discrepancy).
    /// - Parameters:
    ///   - reason: Human-readable explanation for the halt.
    ///   - tripDrawdown: Whether to trip the drawdown breaker.
    ///   - tripDailyLoss: Whether to trip the daily loss breaker.
    func engageStickyHalt(
        reason: String,
        tripDrawdown: Bool = true,
        tripDailyLoss: Bool = false
    ) {
        if tripDrawdown {
            drawdownTripped = true
        }
        if tripDailyLoss {
            dailyLossTripped = true
        }
        AppLogger.audit(category: "circuit_breaker", message: "Sticky halt engaged", data: ["reason": reason])
    }

    /// Force reset (e.g., after settings change).
    func reset(equity: Double) {
        startOfDayEquity = equity
        peakEquity = equity
        dailyLossTripped = false
        drawdownTripped = false
        lastResetDay = Self.utcDayOfYear()
    }

    // MARK: - Snapshot for UI

    struct Snapshot: Sendable {
        let dailyLossTripped: Bool
        let drawdownTripped: Bool
        let startOfDayEquity: Double
        let peakEquity: Double
    }

    func snapshot() -> Snapshot {
        Snapshot(
            dailyLossTripped: dailyLossTripped,
            drawdownTripped: drawdownTripped,
            startOfDayEquity: startOfDayEquity,
            peakEquity: peakEquity
        )
    }

    // MARK: - Daily Reset

    private func resetDailyIfNeeded() {
        let today = Self.utcDayOfYear()
        if today != lastResetDay {
            lastResetDay = today
            dailyLossTripped = false
            // startOfDayEquity will be set on next checkCircuitBreakers call
            startOfDayEquity = 0
        }
    }

    private static func utcDayOfYear() -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.ordinality(of: .day, in: .year, for: Date()) ?? 0
    }
}
