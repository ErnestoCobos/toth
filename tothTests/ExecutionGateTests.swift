import Foundation
import Testing
@testable import toth

struct ExecutionGateTests {
    @Test
    @MainActor
    func blocksWhenNetEdgeIsNonPositiveAgainstThreshold() {
        let gate = ExecutionGate(
            feeBps: 10,
            slippageBps: 5,
            minEdgeOverCostBps: 8
        )

        let blocked = gate.evaluate(edgeBps: 18)
        #expect(blocked.isAllowed == false)
        #expect(blocked.netEdgeBps <= blocked.minEdgeOverCostBps)

        let allowed = gate.evaluate(edgeBps: 30)
        #expect(allowed.isAllowed == true)
        #expect(allowed.netEdgeBps > allowed.minEdgeOverCostBps)
    }
}
