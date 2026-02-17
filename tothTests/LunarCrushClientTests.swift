import Foundation
import Testing
@testable import toth

private final class LunarCrushMockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = LunarCrushMockURLProtocol.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

struct LunarCrushClientTests {
    @Test
    @MainActor
    func fetchSnapshotParsesResponse() async throws {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [LunarCrushMockURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        LunarCrushMockURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            let json = """
            {
              "config": { "generated": 1700000050 },
              "data": {
                "symbol": "BTC",
                "time": 1700000000,
                "generated": 1700000050,
                "sentiment": 63.1,
                "galaxy_score": 71.4,
                "alt_rank": 14,
                "social_dominance": 2.2,
                "interactions_24h": 125000
              }
            }
            """
            let data = Data(json.utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }
        defer { LunarCrushMockURLProtocol.handler = nil }

        let client = LunarCrushClient(
            apiKey: "test-key",
            baseURL: URL(string: "https://example.com/api4")!,
            urlSession: session
        )
        let snapshots = try await client.fetchSnapshot(symbols: ["BTC"])

        #expect(snapshots.count == 1)
        #expect(snapshots[0].symbol == "BTC")
        #expect(abs(snapshots[0].sentiment - 63.1) < 0.000001)
    }

    @Test
    @MainActor
    func resolveFreshSnapshotsFallsBackToPersistedWhenFetchedIsStale() {
        let client = LunarCrushClient(apiKey: "test-key")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let staleFetched = SocialSignalSnapshot(
            symbol: "BTCUSDT",
            time: now.addingTimeInterval(-10_000),
            sentiment: 80,
            galaxyScore: 80,
            altRank: 8,
            socialDominance: 3,
            interactions24h: 200_000,
            generatedAt: now.addingTimeInterval(-10_000),
            source: .lunarCrush
        )

        let persistedFresh = SocialSignalSnapshot(
            symbol: "BTCUSDT",
            time: now.addingTimeInterval(-300),
            sentiment: 55,
            galaxyScore: 58,
            altRank: 20,
            socialDominance: 1.5,
            interactions24h: 120_000,
            generatedAt: now.addingTimeInterval(-300),
            source: .lunarCrush
        )

        let resolved = client.resolveFreshSnapshots(
            fetched: [staleFetched],
            persisted: ["BTCUSDT": persistedFresh],
            stalenessThresholdSeconds: 600,
            referenceTime: now
        )

        #expect(resolved["BTCUSDT"]?.sentiment == 55)
    }
}
