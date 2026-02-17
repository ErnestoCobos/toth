import Foundation
import Testing
@testable import toth

private final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = MockURLProtocol.handler else {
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

struct BinanceRESTClientTests {
    @Test
    @MainActor
    func fetchPriceTickerParsesBinanceResponse() async throws {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        MockURLProtocol.handler = { request in
            #expect(request.url?.absoluteString.contains("/api/v3/ticker/price?symbol=BTCUSDT") == true)
            let json = #"{"symbol":"BTCUSDT","price":"42000.12"}"#
            let data = Data(json.utf8)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }
        defer { MockURLProtocol.handler = nil }

        let client = BinanceRESTClient(
            config: AppConfig(),
            signer: BinanceSigner(),
            rateLimiter: RateLimiter(maxTokens: 10, refillIntervalSeconds: 1),
            keychain: KeychainStore(),
            urlSession: session
        )

        let ticker = try await client.fetchPriceTicker(symbol: "BTCUSDT")

        #expect(ticker.symbol == "BTCUSDT")
        #expect(ticker.price == "42000.12")
    }
}
