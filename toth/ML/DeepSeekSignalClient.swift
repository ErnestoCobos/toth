import Foundation

/// Context passed to DeepSeek for richer signal generation.
struct MarketContext: Sendable {
    let symbol: String
    let spotPrice: Double
    let rsiLatest: Double
    let macdHistogram: Double
    let atr14: Double
    let volatility20: Double
    let regime: MarketRegime
    let socialSentiment: Double?
    let socialGalaxyScore: Double?
    let hasPosition: Bool
    let positionSide: String?   // "LONG" or nil
    let positionPnlPct: Double?
}

/// DeepSeek V3.2 LLM signal provider.
/// Sends a structured prompt with technical/social/position context and parses
/// a JSON response: {"signal": "buy"|"sell"|"hold", "confidence": 0.0-1.0, "reasoning": "..."}
struct DeepSeekSignalClient: MLInferenceClient {
    private enum FeatureIndex: Int {
        case ret = 0
        case volatility = 1
        case rsi = 2
        case macd = 3
        case socialLag1 = 4
        case socialLag3 = 5
    }

    let apiKey: String
    let baseURL: String
    let model: String
    private let urlSession: URLSession

    init(apiKey: String, baseURL: String = "https://api.deepseek.com", model: String = "deepseek-chat") {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.model = model
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        self.urlSession = URLSession(configuration: config)
    }

    /// Basic predict using only FeatureVector (fallback without MarketContext).
    nonisolated func predict(features: FeatureVector) async throws -> MLPrediction {
        let values = Array(features.values)
        guard values.count >= 6 else {
            return MLPrediction(signal: .hold, confidence: 0)
        }

        // FeatureVector contract: [return, volatility, rsi, macd, socialLag1, socialLag3]
        let ret = values[FeatureIndex.ret.rawValue]
        let vol = values[FeatureIndex.volatility.rawValue]
        let rsi = values[FeatureIndex.rsi.rawValue]
        let macd = values[FeatureIndex.macd.rawValue]
        let social1 = values[FeatureIndex.socialLag1.rawValue]
        let social3 = values[FeatureIndex.socialLag3.rawValue]

        let inferredSocialSentiment = max(0, min(100, ((social1 + social3) / 2 + 1) * 50))
        let inferredRegime: MarketRegime
        if abs(ret) > max(0.02, vol * 1.5) {
            inferredRegime = .highVolatility
        } else if ret > 0.005 {
            inferredRegime = .uptrend
        } else if ret < -0.005 {
            inferredRegime = .downtrend
        } else {
            inferredRegime = .transitioning
        }

        // For feature-only predictions, unknown fields (symbol/spot/position) remain neutral.
        let context = MarketContext(
            symbol: "UNKNOWN",
            spotPrice: 0,
            rsiLatest: rsi,
            macdHistogram: macd,
            atr14: max(0, vol),
            volatility20: max(0, vol),
            regime: inferredRegime,
            socialSentiment: inferredSocialSentiment,
            socialGalaxyScore: nil,
            hasPosition: false,
            positionSide: nil,
            positionPnlPct: nil
        )
        return try await predict(context: context)
    }

    /// Full predict with MarketContext (preferred path).
    nonisolated func predict(context: MarketContext) async throws -> MLPrediction {
        let systemPrompt = """
        You are a quantitative trading signal generator for cryptocurrency markets.
        Analyze the provided market data and return a trading signal.

        RULES:
        - Respond ONLY with valid JSON: {"signal": "buy"|"sell"|"hold", "confidence": 0.0-1.0, "reasoning": "one sentence"}
        - confidence 0.0 = no conviction, 1.0 = maximum conviction
        - Consider technical indicators, regime, social sentiment, and position context
        - In high volatility regimes, prefer hold unless signals are very strong
        - If RSI > 70 and no position, lean toward hold/sell
        - If RSI < 30 and no position, lean toward buy
        - NEVER recommend increasing a losing position
        """

        var userLines: [String] = [
            "Symbol: \(context.symbol)",
            "Price: $\(String(format: "%.4f", context.spotPrice))",
            "RSI(14): \(String(format: "%.1f", context.rsiLatest))",
            "MACD Histogram: \(String(format: "%.4f", context.macdHistogram))",
            "ATR(14): \(String(format: "%.4f", context.atr14))",
            "Volatility(20d): \(String(format: "%.4f", context.volatility20))",
            "Market Regime: \(context.regime.rawValue)"
        ]

        if let sentiment = context.socialSentiment {
            userLines.append("Social Sentiment: \(String(format: "%.1f", sentiment))/100")
        }
        if let galaxy = context.socialGalaxyScore {
            userLines.append("Galaxy Score: \(String(format: "%.1f", galaxy))/100")
        }

        if context.hasPosition {
            userLines.append("Current Position: \(context.positionSide ?? "LONG")")
            if let pnl = context.positionPnlPct {
                userLines.append("Unrealized P&L: \(String(format: "%+.2f", pnl))%")
            }
        } else {
            userLines.append("Current Position: NONE")
        }

        let userPrompt = userLines.joined(separator: "\n")

        let requestBody: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ],
            "temperature": 0.1,
            "max_tokens": 150,
            "response_format": ["type": "json_object"]
        ]

        guard let url = URL(string: "\(baseURL)/v1/chat/completions") else {
            return MLPrediction(signal: .hold, confidence: 0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)
        request.timeoutInterval = 15

        let (data, response) = try await urlSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            AppLogger.warn("DeepSeek: non-200 response (\((response as? HTTPURLResponse)?.statusCode ?? -1))")
            return MLPrediction(signal: .hold, confidence: 0)
        }

        return parseResponse(data: data)
    }

    private nonisolated func parseResponse(data: Data) -> MLPrediction {
        // Parse ChatCompletion response
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            AppLogger.warn("DeepSeek: Failed to parse ChatCompletion response")
            return MLPrediction(signal: .hold, confidence: 0)
        }

        // Parse the JSON content
        guard let contentData = content.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: contentData) as? [String: Any] else {
            AppLogger.warn("DeepSeek: Failed to parse content JSON: \(content.prefix(100))")
            return MLPrediction(signal: .hold, confidence: 0)
        }

        let signalStr = (parsed["signal"] as? String)?.lowercased() ?? "hold"
        let confidence = parsed["confidence"] as? Double ?? 0
        let reasoning = parsed["reasoning"] as? String ?? ""

        let signal = MLSignal(rawValue: signalStr) ?? .hold
        let clampedConfidence = min(max(confidence, 0), 1)

        AppLogger.info("DeepSeek: \(signalStr) (confidence: \(String(format: "%.2f", clampedConfidence))) — \(reasoning)")

        return MLPrediction(signal: signal, confidence: clampedConfidence)
    }
}
