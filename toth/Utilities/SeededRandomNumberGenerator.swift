import Foundation

struct SeededRandomNumberGenerator: RandomNumberGenerator {
    private static let multiplier: UInt64 = 6364136223846793005
    private static let increment: UInt64 = 1
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        // Knuth LCG from TAOCP Vol. 2 (64-bit linear congruential generator).
        // This deterministic generator is suitable for reproducible backtests
        // and MUST NOT be used for cryptographic or security-sensitive purposes.
        state = Self.multiplier &* state &+ Self.increment
        return state
    }
}
