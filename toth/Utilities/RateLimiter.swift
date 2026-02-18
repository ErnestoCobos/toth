import Foundation

actor RateLimiter {
    private let maxTokens: Int
    private let refillIntervalSeconds: TimeInterval
    private var tokens: Int
    private var lastRefill: Date
    private var lastReportedUsedWeight: Int = 0

    init(maxTokens: Int, refillIntervalSeconds: TimeInterval) {
        precondition(maxTokens > 0, "RateLimiter maxTokens must be > 0")
        precondition(refillIntervalSeconds > 0, "RateLimiter refillIntervalSeconds must be > 0")
        self.maxTokens = maxTokens
        self.refillIntervalSeconds = refillIntervalSeconds
        self.tokens = maxTokens
        self.lastRefill = Date()
    }

    func acquire(cost: Int = 1) async {
        refillIfNeeded()

        // Preemptive throttling based on server-reported weight
        let usagePct = Double(lastReportedUsedWeight) / Double(maxTokens)
        if usagePct > 0.91 {
            try? await Task.sleep(nanoseconds: 2_000_000_000) // 2s
        } else if usagePct > 0.80 {
            try? await Task.sleep(nanoseconds: 500_000_000) // 500ms
        }

        while tokens < cost {
            let sleepTime = max(0.1, refillIntervalSeconds / Double(maxTokens))
            try? await Task.sleep(nanoseconds: UInt64(sleepTime * 1_000_000_000))
            refillIfNeeded()
        }
        tokens -= cost
    }

    /// Sync local token count with Binance's `X-MBX-USED-WEIGHT-1M` header.
    /// If the server says we've used N tokens, set remaining to max - N.
    func updateFromServer(usedWeight: Int) {
        lastReportedUsedWeight = usedWeight
        let remaining = max(0, maxTokens - usedWeight)
        // Only lower our token count (never inflate it beyond the refill boundary)
        if remaining < tokens {
            tokens = remaining
        }
    }

    private func refillIfNeeded() {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastRefill)
        guard elapsed >= refillIntervalSeconds else { return }
        let cycles = Int(elapsed / refillIntervalSeconds)
        if cycles > 0 {
            tokens = maxTokens
            lastReportedUsedWeight = 0
            lastRefill = now
        }
    }
}
