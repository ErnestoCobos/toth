import Foundation
import Testing
@testable import toth

struct TechnicalIndicatorsTests {
    @Test
    func wilderSmoothKeepsConstantSeriesStable() {
        let values = [Double](repeating: 1.0, count: 6)
        let smoothed = TechnicalIndicators.wilderSmooth(values, period: 3)

        #expect(smoothed.count == values.count)
        #expect(approximatelyEqual(smoothed[2], 1.0))
        #expect(approximatelyEqual(smoothed[3], 1.0))
        #expect(approximatelyEqual(smoothed[4], 1.0))
        #expect(approximatelyEqual(smoothed[5], 1.0))
    }

    @Test
    func atrSeriesRemainsStableWhenTrueRangeIsConstant() {
        let highs: [Double] = [11, 12, 13, 14, 15]
        let lows: [Double] = [9, 10, 11, 12, 13]
        let closes: [Double] = [10, 11, 12, 13, 14]

        let atr = TechnicalIndicators.atrSeries(highs: highs, lows: lows, closes: closes, period: 2)

        #expect(atr.count == highs.count)
        #expect(approximatelyEqual(atr[1], 2.0))
        #expect(approximatelyEqual(atr[2], 2.0))
        #expect(approximatelyEqual(atr[3], 2.0))
        #expect(approximatelyEqual(atr[4], 2.0))
    }

    private func approximatelyEqual(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9) -> Bool {
        if lhs.isNaN && rhs.isNaN { return true }
        if lhs.isInfinite || rhs.isInfinite { return lhs == rhs }
        return abs(lhs - rhs) <= tolerance
    }
}
