import Foundation

// MARK: - Binance Account Info

struct BinanceAccountInfo: Sendable {
    let makerCommission: Int
    let takerCommission: Int
    let canTrade: Bool
    let canWithdraw: Bool
    let balances: [BinanceBalance]
}

struct BinanceBalance: Sendable {
    let asset: String
    let free: Double
    let locked: Double

    var total: Double { free + locked }
}

// MARK: - Binance Order Response

struct BinanceOrderResponse: Sendable {
    let symbol: String
    let orderId: Int64
    let clientOrderId: String
    let transactTime: Int64?
    let price: Double
    let origQty: Double
    let executedQty: Double
    let cummulativeQuoteQty: Double
    let status: String
    let side: String
    let type: String
    let fills: [BinanceFill]
}

struct BinanceFill: Sendable {
    let price: Double
    let qty: Double
    let commission: Double
    let commissionAsset: String
}

// MARK: - JSON Parsing

extension BinanceAccountInfo {
    static func from(json: [String: Any]) -> BinanceAccountInfo? {
        guard let canTrade = json["canTrade"] as? Bool else { return nil }
        let makerComm = json["makerCommission"] as? Int ?? 0
        let takerComm = json["takerCommission"] as? Int ?? 0
        let canWithdraw = json["canWithdraw"] as? Bool ?? false

        var balances: [BinanceBalance] = []
        if let bals = json["balances"] as? [[String: Any]] {
            for bal in bals {
                guard let asset = bal["asset"] as? String else { continue }
                let free = Double(bal["free"] as? String ?? "0") ?? 0
                let locked = Double(bal["locked"] as? String ?? "0") ?? 0
                if free + locked > 0 {
                    balances.append(BinanceBalance(asset: asset, free: free, locked: locked))
                }
            }
        }

        return BinanceAccountInfo(
            makerCommission: makerComm,
            takerCommission: takerComm,
            canTrade: canTrade,
            canWithdraw: canWithdraw,
            balances: balances
        )
    }
}

extension BinanceOrderResponse {
    static func from(json: [String: Any]) -> BinanceOrderResponse? {
        guard let symbol = json["symbol"] as? String,
              let orderId = json["orderId"] as? Int64 ?? (json["orderId"] as? Int).map({ Int64($0) }) else {
            return nil
        }
        let clientOrderId = json["clientOrderId"] as? String ?? ""
        let transactTime = json["transactTime"] as? Int64 ?? (json["transactTime"] as? Int).map({ Int64($0) })
        let price = Double(json["price"] as? String ?? "0") ?? 0
        let origQty = Double(json["origQty"] as? String ?? "0") ?? 0
        let executedQty = Double(json["executedQty"] as? String ?? "0") ?? 0
        let cummQty = Double(json["cummulativeQuoteQty"] as? String ?? "0") ?? 0
        let status = json["status"] as? String ?? "UNKNOWN"
        let side = json["side"] as? String ?? "BUY"
        let type = json["type"] as? String ?? "MARKET"

        var fills: [BinanceFill] = []
        if let fillsArr = json["fills"] as? [[String: Any]] {
            for f in fillsArr {
                let fp = Double(f["price"] as? String ?? "0") ?? 0
                let fq = Double(f["qty"] as? String ?? "0") ?? 0
                let fc = Double(f["commission"] as? String ?? "0") ?? 0
                let fa = f["commissionAsset"] as? String ?? ""
                fills.append(BinanceFill(price: fp, qty: fq, commission: fc, commissionAsset: fa))
            }
        }

        return BinanceOrderResponse(
            symbol: symbol,
            orderId: orderId,
            clientOrderId: clientOrderId,
            transactTime: transactTime,
            price: price,
            origQty: origQty,
            executedQty: executedQty,
            cummulativeQuoteQty: cummQty,
            status: status,
            side: side,
            type: type,
            fills: fills
        )
    }
}
