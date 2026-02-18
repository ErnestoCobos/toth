import Testing
@testable import toth

struct BinanceSignerTests {
    @Test
    @MainActor
    func signerProducesStableHMACSHA256() {
        let signer = BinanceSigner()
        let query = "symbol=BTCUSDT&timestamp=1620000000000"
        let secret = "testsecret"

        let signature = signer.sign(query: query, secret: secret)

        #expect(signature == "f3d1b633eeb5f12b0b4a6c37d36ba0ebc3180d7bca15c4aa8b08c286e6e54971")
    }
}
