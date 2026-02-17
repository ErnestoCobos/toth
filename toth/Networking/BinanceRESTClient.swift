import Foundation

enum BinanceAPIError: Error, CustomStringConvertible {
    case missingCredentials
    case invalidResponse
    case apiError(code: Int, message: String)
    case rateLimited(retryAfterSeconds: Int)
    case ipBanned(retryAfterSeconds: Int)
    case timeout

    var description: String {
        switch self {
        case .missingCredentials:
            return "Missing API credentials"
        case .invalidResponse:
            return "Invalid response"
        case .apiError(let code, let message):
            return "Binance API error \(code): \(message)"
        case .rateLimited(let seconds):
            return "Rate limited (retry after \(seconds)s)"
        case .ipBanned(let seconds):
            return "IP banned (retry after \(seconds)s)"
        case .timeout:
            return "Request timed out"
        }
    }

    /// Whether this error is safe to retry.
    var isRetryable: Bool {
        switch self {
        case .rateLimited, .timeout:
            return true
        case .apiError(let code, _):
            return code >= 500
        case .ipBanned, .missingCredentials, .invalidResponse:
            return false
        }
    }
}

private struct BinanceAPIErrorPayload: Decodable {
    let code: Int
    let msg: String
}

private struct ExchangeInfoResponse: Decodable {
    let symbols: [ExchangeSymbolPayload]
}

private struct ExchangeSymbolPayload: Decodable {
    let symbol: String
    let filters: [ExchangeFilterPayload]
}

private struct ExchangeFilterPayload: Decodable {
    let filterType: String
    let minNotional: String?
    let stepSize: String?
    let tickSize: String?
}

final class BinanceRESTClient {
    private let config: AppConfig
    private let signer: BinanceSigner
    private let rateLimiter: RateLimiter
    private let keychain: KeychainStore
    private let urlSession: URLSession

    /// Maximum retry attempts for transient failures.
    private nonisolated static let maxRetries = 3
    /// Base delay for exponential backoff (seconds).
    private nonisolated static let baseRetryDelay: TimeInterval = 1.0
    /// Jitter fraction applied to retry delays (0.25 = +/-25%).
    private nonisolated static let jitterFraction: Double = 0.25

    init(config: AppConfig, signer: BinanceSigner, rateLimiter: RateLimiter, keychain: KeychainStore, urlSession: URLSession = .shared) {
        self.config = config
        self.signer = signer
        self.rateLimiter = rateLimiter
        self.keychain = keychain
        self.urlSession = urlSession
    }

    // MARK: - Public API

    func fetchPriceTicker(symbol: String) async throws -> PriceTicker {
        let endpoint = "/api/v3/ticker/price"
        let query = "symbol=\(symbol)"
        let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: false)

        let (data, _) = try await performWithRetry(request: request, rateLimitCost: 1)
        return try JSONDecoder().decode(PriceTicker.self, from: data)
    }

    func placeOrder(symbol: String, side: OrderSide, type: OrderType, quantity: Double, price: Double? = nil) async throws -> Data {
        let endpoint = "/api/v3/order"
        var params: [String] = [
            "symbol=\(symbol)",
            "side=\(side.rawValue)",
            "type=\(type.rawValue)",
            "quantity=\(quantity)",
            "timestamp=\(timestampMillis())"
        ]
        if let price {
            params.append("price=\(price)")
            params.append("timeInForce=GTC")
        }
        let query = params.joined(separator: "&")
        let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: true, httpMethod: "POST")

        // Orders should NOT be retried to avoid duplicate fills
        let (data, _) = try await performWithRetry(request: request, rateLimitCost: 1, maxRetries: 0)
        return data
    }

    func fetchExchangeFilters(symbol: String) async throws -> ExchangeSymbolFilters {
        let endpoint = "/api/v3/exchangeInfo"
        let query = "symbol=\(symbol)"
        let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: false)

        let (data, _) = try await performWithRetry(request: request, rateLimitCost: 10)

        let decoded = try JSONDecoder().decode(ExchangeInfoResponse.self, from: data)
        guard let target = decoded.symbols.first(where: { $0.symbol == symbol }) else {
            throw BinanceAPIError.invalidResponse
        }

        var minNotional = 0.0
        var stepSize = 0.0
        var tickSize = 0.0
        for filter in target.filters {
            switch filter.filterType {
            case "MIN_NOTIONAL":
                minNotional = Double(filter.minNotional ?? "") ?? minNotional
            case "NOTIONAL":
                minNotional = Double(filter.minNotional ?? "") ?? minNotional
            case "LOT_SIZE":
                stepSize = Double(filter.stepSize ?? "") ?? stepSize
            case "PRICE_FILTER":
                tickSize = Double(filter.tickSize ?? "") ?? tickSize
            default:
                continue
            }
        }

        return ExchangeSymbolFilters(
            symbol: symbol,
            minNotional: max(minNotional, 0),
            stepSize: max(stepSize, 0.00000001),
            tickSize: max(tickSize, 0.00000001)
        )
    }

    /// Fetch kline/candlestick data from Binance REST API.
    /// GET /api/v3/klines — weight: 2 per call, max limit: 1000.
    /// Response is array-of-arrays: [openTime, open, high, low, close, volume, closeTime, ...]
    func fetchKlines(
        symbol: String,
        interval: String = "1h",
        limit: Int = 1000,
        startTime: Int64? = nil,
        endTime: Int64? = nil
    ) async throws -> [Candle] {
        let endpoint = "/api/v3/klines"
        var params: [String] = [
            "symbol=\(symbol)",
            "interval=\(interval)",
            "limit=\(min(limit, 1000))"
        ]
        if let startTime { params.append("startTime=\(startTime)") }
        if let endTime { params.append("endTime=\(endTime)") }
        let query = params.joined(separator: "&")
        let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: false)

        let (data, _) = try await performWithRetry(request: request, rateLimitCost: 2)

        // Response format: [[openTime, open, high, low, close, volume, closeTime, ...], ...]
        guard let rawArrays = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else {
            throw BinanceAPIError.invalidResponse
        }

        var candles: [Candle] = []
        candles.reserveCapacity(rawArrays.count)

        for arr in rawArrays {
            guard arr.count >= 7 else { continue }
            guard let openTimeMs = arr[0] as? Int64 ?? (arr[0] as? Double).map({ Int64($0) }),
                  let openStr = arr[1] as? String,
                  let highStr = arr[2] as? String,
                  let lowStr = arr[3] as? String,
                  let closeStr = arr[4] as? String,
                  let volStr = arr[5] as? String,
                  let closeTimeMs = arr[6] as? Int64 ?? (arr[6] as? Double).map({ Int64($0) }) else {
                continue
            }
            guard let openVal = Double(openStr),
                  let highVal = Double(highStr),
                  let lowVal = Double(lowStr),
                  let closeVal = Double(closeStr),
                  let volVal = Double(volStr) else {
                continue
            }

            let candle = Candle(
                symbol: symbol,
                openTime: Date(timeIntervalSince1970: Double(openTimeMs) / 1000.0),
                closeTime: Date(timeIntervalSince1970: Double(closeTimeMs) / 1000.0),
                open: openVal,
                high: highVal,
                low: lowVal,
                close: closeVal,
                volume: volVal
            )
            candles.append(candle)
        }
        return candles
    }

    // MARK: - Account & Order Management

    /// GET /api/v3/account — Fetch account info (balances, permissions).
    func fetchAccount() async throws -> BinanceAccountInfo {
        let endpoint = "/api/v3/account"
        let query = "timestamp=\(timestampMillis())"
        let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: true)

        let (data, _) = try await performWithRetry(request: request, rateLimitCost: 10)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = BinanceAccountInfo.from(json: json) else {
            throw BinanceAPIError.invalidResponse
        }
        return account
    }

    /// GET /api/v3/openOrders — Fetch all open orders (optionally filtered by symbol).
    func fetchOpenOrders(symbol: String? = nil) async throws -> [BinanceOrderResponse] {
        let endpoint = "/api/v3/openOrders"
        var params = ["timestamp=\(timestampMillis())"]
        if let symbol { params.append("symbol=\(symbol)") }
        let query = params.joined(separator: "&")
        let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: true)

        let (data, _) = try await performWithRetry(request: request, rateLimitCost: symbol != nil ? 3 : 40)
        guard let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw BinanceAPIError.invalidResponse
        }
        return jsonArray.compactMap { BinanceOrderResponse.from(json: $0) }
    }

    /// GET /api/v3/order — Query a specific order by symbol and orderId.
    func queryOrder(symbol: String, orderId: Int64) async throws -> BinanceOrderResponse {
        let endpoint = "/api/v3/order"
        let query = "symbol=\(symbol)&orderId=\(orderId)&timestamp=\(timestampMillis())"
        let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: true)

        let (data, _) = try await performWithRetry(request: request, rateLimitCost: 2)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let order = BinanceOrderResponse.from(json: json) else {
            throw BinanceAPIError.invalidResponse
        }
        return order
    }

    /// DELETE /api/v3/order — Cancel an open order.
    func cancelOrder(symbol: String, orderId: Int64) async throws -> BinanceOrderResponse {
        let endpoint = "/api/v3/order"
        let query = "symbol=\(symbol)&orderId=\(orderId)&timestamp=\(timestampMillis())"
        let request = try makeRequest(endpoint: endpoint, query: query, requiresSignature: true, httpMethod: "DELETE")

        // Cancel is idempotent-ish but don't retry to avoid confusion
        let (data, _) = try await performWithRetry(request: request, rateLimitCost: 1, maxRetries: 0)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let order = BinanceOrderResponse.from(json: json) else {
            throw BinanceAPIError.invalidResponse
        }
        return order
    }

    // MARK: - Retry with Exponential Backoff

    /// Executes a request with automatic retry on transient failures.
    /// Parses Binance rate limit headers and handles 429/418 responses.
    private func performWithRetry(
        request: URLRequest,
        rateLimitCost: Int,
        maxRetries: Int = BinanceRESTClient.maxRetries
    ) async throws -> (Data, HTTPURLResponse) {
        var lastError: Error = BinanceAPIError.invalidResponse
        let attempts = maxRetries + 1

        for attempt in 0..<attempts {
            await rateLimiter.acquire(cost: rateLimitCost)

            do {
                let (data, response) = try await urlSession.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw BinanceAPIError.invalidResponse
                }

                // Parse rate limit headers from every response
                parseRateLimitHeaders(httpResponse)

                switch httpResponse.statusCode {
                case 200..<300:
                    return (data, httpResponse)

                case 429:
                    let retryAfter = retryAfterSeconds(from: httpResponse)
                    AppLogger.warn("Binance 429: rate limited, retry after \(retryAfter)s")
                    let error = BinanceAPIError.rateLimited(retryAfterSeconds: retryAfter)
                    if attempt < maxRetries {
                        let delay = Self.withJitter(TimeInterval(retryAfter))
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        lastError = error
                        continue
                    }
                    throw error

                case 418:
                    let retryAfter = retryAfterSeconds(from: httpResponse)
                    AppLogger.error("Binance 418: IP banned for \(retryAfter)s")
                    throw BinanceAPIError.ipBanned(retryAfterSeconds: retryAfter)

                default:
                    let apiError = decodeAPIError(from: data, statusCode: httpResponse.statusCode)
                    if apiError.isRetryable, attempt < maxRetries {
                        let delay = Self.withJitter(Self.baseRetryDelay * pow(2.0, Double(attempt)))
                        AppLogger.warn("Binance HTTP \(httpResponse.statusCode): retrying in \(String(format: "%.1f", delay))s (attempt \(attempt + 1)/\(attempts))")
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        lastError = apiError
                        continue
                    }
                    throw apiError
                }

            } catch let error as BinanceAPIError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Network error (timeout, DNS failure, etc.)
                if attempt < maxRetries {
                    let delay = Self.withJitter(Self.baseRetryDelay * pow(2.0, Double(attempt)))
                    AppLogger.warn("Network error: \(error.localizedDescription), retrying in \(String(format: "%.1f", delay))s (attempt \(attempt + 1)/\(attempts))")
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    lastError = error
                    continue
                }
                throw BinanceAPIError.timeout
            }
        }

        throw lastError
    }

    // MARK: - Rate Limit Header Parsing

    private func parseRateLimitHeaders(_ response: HTTPURLResponse) {
        if let usedWeightStr = response.value(forHTTPHeaderField: "X-MBX-USED-WEIGHT-1M"),
           let usedWeight = Int(usedWeightStr) {
            Task {
                await rateLimiter.updateFromServer(usedWeight: usedWeight)
            }
        }
    }

    private func retryAfterSeconds(from response: HTTPURLResponse) -> Int {
        if let retryStr = response.value(forHTTPHeaderField: "Retry-After"),
           let seconds = Int(retryStr) {
            return max(seconds, 1)
        }
        return 60 // Conservative default
    }

    // MARK: - Request Building

    private func makeRequest(endpoint: String, query: String, requiresSignature: Bool, httpMethod: String = "GET") throws -> URLRequest {
        let baseURL = config.environment == .testnet ? "https://testnet.binance.vision" : "https://api.binance.com"
        var signedQuery = query
        if requiresSignature {
            guard let apiSecret = try keychain.read(key: "BINANCE_API_SECRET").flatMap({ String(data: $0, encoding: .utf8) }) else {
                throw BinanceAPIError.missingCredentials
            }
            let signature = signer.sign(query: query, secret: apiSecret)
            signedQuery += "&signature=\(signature)"
        }
        guard let url = URL(string: baseURL + endpoint + "?" + signedQuery) else {
            throw BinanceAPIError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = httpMethod
        request.timeoutInterval = 15 // 15-second timeout
        if requiresSignature {
            if let apiKey = try keychain.read(key: "BINANCE_API_KEY").flatMap({ String(data: $0, encoding: .utf8) }) {
                request.setValue(apiKey, forHTTPHeaderField: "X-MBX-APIKEY")
            }
        }
        return request
    }

    /// Adds random jitter to a delay to prevent thundering herd.
    private nonisolated static func withJitter(_ delay: TimeInterval) -> TimeInterval {
        let jitter = delay * jitterFraction * (Double.random(in: -1...1))
        return max(0.1, delay + jitter)
    }

    private func timestampMillis() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func decodeAPIError(from data: Data, statusCode: Int = 400) -> BinanceAPIError {
        if let payload = try? JSONDecoder().decode(BinanceAPIErrorPayload.self, from: data) {
            return .apiError(code: payload.code, message: payload.msg)
        }
        return .invalidResponse
    }
}
