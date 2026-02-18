import Testing
@testable import toth

struct ExchangeFilterTests {
    @Test
    @MainActor
    func rejectsOrdersThatFailExchangeFilters() {
        let filters = ExchangeSymbolFilters(
            symbol: "BTCUSDT",
            minNotional: 10,
            stepSize: 0.001,
            tickSize: 0.01
        )

        let qty = filters.normalizeQuantity(0.0009)
        #expect(qty == 0)
        #expect(filters.isTradable(quantity: qty, price: 20_000) == false)

        let validQty = filters.normalizeQuantity(0.0019)
        let validPrice = filters.normalizePrice(20_000.009)
        #expect(validQty == 0.001)
        #expect(validPrice == 20_000.00)
        #expect(filters.isTradable(quantity: validQty, price: validPrice) == true)
    }
}
