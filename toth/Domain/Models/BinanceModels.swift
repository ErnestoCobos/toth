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
              let orderId = parseInt64(json["orderId"]) else {
            return nil
        }
        let clientOrderId = json["clientOrderId"] as? String ?? ""
        let transactTime = parseInt64(json["transactTime"])
        let price = parseDouble(json["price"])
        let origQty = parseDouble(json["origQty"])
        let executedQty = parseDouble(json["executedQty"])
        let cummQty = parseDouble(json["cummulativeQuoteQty"])
        let status = json["status"] as? String ?? "UNKNOWN"
        let side = json["side"] as? String ?? "BUY"
        let type = json["type"] as? String ?? "MARKET"

        var fills: [BinanceFill] = []
        if let fillsArr = json["fills"] as? [[String: Any]] {
            for f in fillsArr {
                let fp = parseDouble(f["price"])
                let fq = parseDouble(f["qty"])
                let fc = parseDouble(f["commission"])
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

    private static func parseInt64(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber { return n.int64Value }
        if let i = value as? Int64 { return i }
        if let i = value as? Int { return Int64(i) }
        if let s = value as? String { return Int64(s) }
        return nil
    }

    private static func parseDouble(_ value: Any?) -> Double {
        if let n = value as? NSNumber { return n.doubleValue }
        if let d = value as? Double { return d }
        if let s = value as? String { return Double(s) ?? 0 }
        return 0
    }
}
