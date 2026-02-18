import Foundation

struct ExecutionGateDecision: Hashable, Sendable {
    let isAllowed: Bool
    let edgeBps: Double
    let expectedCostBps: Double
    let minEdgeOverCostBps: Double
    let netEdgeBps: Double
    let reason: String
}

struct ExecutionGate: Sendable {
    private let feeBps: Double
    private let slippageBps: Double
    private let minEdgeOverCostBps: Double

    init(feeBps: Decimal, slippageBps: Decimal, minEdgeOverCostBps: Decimal) {
        self.feeBps = NSDecimalNumber(decimal: feeBps).doubleValue
        self.slippageBps = NSDecimalNumber(decimal: slippageBps).doubleValue
        self.minEdgeOverCostBps = NSDecimalNumber(decimal: minEdgeOverCostBps).doubleValue
    }

    func expectedCostBps() -> Double {
        max(0, feeBps + slippageBps)
    }

    func evaluate(edgeBps: Double) -> ExecutionGateDecision {
        let cost = expectedCostBps()
        let netEdge = edgeBps - cost
        let requiredNet = minEdgeOverCostBps
        let isAllowed = netEdge >= requiredNet
        let reason: String
        if isAllowed {
            reason = "Positive net edge (\(String(format: "%.2f", netEdge)) bps)"
        } else {
            reason = "Blocked: net edge \(String(format: "%.2f", netEdge)) bps < minimum \(String(format: "%.2f", requiredNet)) bps"
        }
        return ExecutionGateDecision(
            isAllowed: isAllowed,
            edgeBps: edgeBps,
            expectedCostBps: cost,
            minEdgeOverCostBps: requiredNet,
            netEdgeBps: netEdge,
            reason: reason
        )
    }
}
