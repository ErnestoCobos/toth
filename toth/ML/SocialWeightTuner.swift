import Foundation

// MARK: - Tuning Context

/// Context sent to DeepSeek Reasoner for social weight optimization.
struct TuningContext: Sendable {
    let currentWeights: CurrentWeights
    let regimeDistribution: [String: Int]
    let recentTradeOutcomes: RecentTradeOutcomes
    let socialDataQuality: SocialDataQuality

    struct CurrentWeights: Sendable {
        let sentiment: Double
        let galaxyScore: Double
        let altRank: Double
        let dominance: Double
        let edgeMultiplierBps: Double
        let bullishThreshold: Double
        let bearishThreshold: Double
    }

    struct RecentTradeOutcomes: Sendable {
        let totalTrades: Int
        let winRate: Double          // 0-100
        let avgPnLPerTrade: Double   // in USDT
    }

    struct SocialDataQuality: Sendable {
        let avgSentiment: Double     // 0-100
        let avgGalaxyScore: Double   // 0-100
        let symbolsWithData: Int
        let totalSymbols: Int
    }
}

// MARK: - Recommendation

/// A validated weight recommendation from DeepSeek Reasoner.
struct SocialWeightRecommendation: Sendable {
    let sentimentWeight: Double
    let galaxyScoreWeight: Double
    let altRankWeight: Double
    let dominanceWeight: Double
    let edgeMultiplierBps: Double
    let bullishThreshold: Double
    let bearishThreshold: Double
    let reasoning: String
    let timestamp: Date
}

// MARK: - Raw JSON response (internal, accessible for testing)

struct RawRecommendation {
    let sentimentWeight: Double
    let galaxyScoreWeight: Double
    let altRankWeight: Double
    let dominanceWeight: Double
    let edgeMultiplierBps: Double
    let bullishThreshold: Double
    let bearishThreshold: Double
    let reasoning: String
}

// MARK: - Tuner

/// Calls DeepSeek Reasoner to recommend optimal social signal weights based on market conditions.
struct SocialWeightTuner {
    // Keep a clear neutral zone between bullish and bearish triggers to reduce
    // oscillation/flapping when sentiment hovers near a boundary.
    private static let minimumThresholdGap: Double = 10
    let apiKey: String
    let baseURL: String
    private let urlSession: URLSession

    init(apiKey: String, baseURL: String = "https://api.deepseek.com") {
        self.apiKey = apiKey
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 30
        self.urlSession = URLSession(configuration: config)
    }

    /// Ask DeepSeek Reasoner to recommend optimal social weights.
    /// Returns nil on any failure (caller keeps current weights).
    nonisolated func tune(context: TuningContext) async -> SocialWeightRecommendation? {
        let systemPrompt = """
        You are a quantitative analyst optimizing social signal weights for a cryptocurrency trading system.

        The system uses 4 social indicators from LunarCrush:
        - Sentiment (0-100): crowd mood
        - Galaxy Score (0-100): overall social health
        - AltRank (1-100, lower = better): social strength relative to peers
        - Social Dominance (0-10%): share of social volume

        These are combined as: composite = sentW*sentNorm + galaxyW*galaxyNorm + altRankW*altRankNorm + domW*domNorm
        The composite is scaled by an edge multiplier (in basis points) to produce a trading edge contribution.
        Bullish/bearish thresholds classify raw sentiment into directional signals.

        RULES:
        - Respond ONLY with valid JSON matching the schema below
        - Each weight must be in [0.05, 0.60]
        - Weights must sum to approximately 1.0 (tolerance +/- 0.05)
        - edgeMultiplierBps must be in [10, 100]
        - bullishThreshold must be in [55, 85]
        - bearishThreshold must be in [15, 45]
        - bearishThreshold must be at least \(Int(Self.minimumThresholdGap)) points below bullishThreshold
        - In high-volatility or downtrend regimes, consider reducing edgeMultiplierBps (less trust in social)
        - If recent win rate is low, consider reducing edgeMultiplierBps
        - If social data coverage is poor, reduce weights for metrics with low quality
        - Prefer small incremental changes from current weights unless data strongly supports larger shifts

        Response JSON schema:
        {"sentimentWeight": 0.40, "galaxyScoreWeight": 0.30, "altRankWeight": 0.20, "dominanceWeight": 0.10, "edgeMultiplierBps": 30, "bullishThreshold": 65, "bearishThreshold": 35, "reasoning": "brief explanation"}
        """

        let cw = context.currentWeights
        let rd = context.regimeDistribution
        let to = context.recentTradeOutcomes
        let sq = context.socialDataQuality

        var userLines: [String] = [
            "CURRENT WEIGHTS:",
            "  Sentiment: \(String(format: "%.2f", cw.sentiment))",
            "  Galaxy Score: \(String(format: "%.2f", cw.galaxyScore))",
            "  AltRank: \(String(format: "%.2f", cw.altRank))",
            "  Dominance: \(String(format: "%.2f", cw.dominance))",
            "  Edge Multiplier: \(String(format: "%.0f", cw.edgeMultiplierBps)) bps",
            "  Bullish Threshold: \(String(format: "%.0f", cw.bullishThreshold))",
            "  Bearish Threshold: \(String(format: "%.0f", cw.bearishThreshold))",
            "",
            "MARKET REGIME DISTRIBUTION (recent cycles):"
        ]
        for (regime, count) in rd.sorted(by: { $0.value > $1.value }) {
            userLines.append("  \(regime): \(count) cycles")
        }

        userLines.append(contentsOf: [
            "",
            "RECENT TRADE OUTCOMES:",
            "  Total trades: \(to.totalTrades)",
            "  Win rate: \(String(format: "%.1f", to.winRate))%",
            "  Avg P&L per trade: \(String(format: "%.2f", to.avgPnLPerTrade)) USDT",
            "",
            "SOCIAL DATA QUALITY:",
            "  Avg Sentiment: \(String(format: "%.1f", sq.avgSentiment))",
            "  Avg Galaxy Score: \(String(format: "%.1f", sq.avgGalaxyScore))",
            "  Data coverage: \(sq.symbolsWithData)/\(sq.totalSymbols) symbols"
        ])

        let userPrompt = userLines.joined(separator: "\n")

        let requestBody: [String: Any] = [
            "model": "deepseek-reasoner",
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ],
            "temperature": 0.1,
            "max_tokens": 300,
            "response_format": ["type": "json_object"]
        ]

        guard let url = URL(string: "\(baseURL)/v1/chat/completions") else {
            AppLogger.warn("SocialWeightTuner: Invalid base URL")
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)
        } catch {
            AppLogger.warn("SocialWeightTuner: Failed to serialize request body")
            return nil
        }

        do {
            let (data, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                AppLogger.warn("SocialWeightTuner: non-200 response (\(code))")
                return nil
            }

            return parseAndValidate(data: data)
        } catch {
            AppLogger.warn("SocialWeightTuner: Network error — \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Parse & Validate

    private nonisolated func parseAndValidate(data: Data) -> SocialWeightRecommendation? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            AppLogger.warn("SocialWeightTuner: Failed to parse ChatCompletion response")
            return nil
        }

        guard let contentData = content.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: contentData) as? [String: Any] else {
            AppLogger.warn("SocialWeightTuner: Failed to parse content JSON: \(content.prefix(100))")
            return nil
        }

        guard let sw = parsed["sentimentWeight"] as? Double,
              let gw = parsed["galaxyScoreWeight"] as? Double,
              let aw = parsed["altRankWeight"] as? Double,
              let dw = parsed["dominanceWeight"] as? Double,
              let edge = parsed["edgeMultiplierBps"] as? Double,
              let bull = parsed["bullishThreshold"] as? Double,
              let bear = parsed["bearishThreshold"] as? Double else {
            AppLogger.warn("SocialWeightTuner: Missing required fields in recommendation")
            return nil
        }

        let reasoning = parsed["reasoning"] as? String ?? ""

        let raw = RawRecommendation(
            sentimentWeight: sw, galaxyScoreWeight: gw,
            altRankWeight: aw, dominanceWeight: dw,
            edgeMultiplierBps: edge,
            bullishThreshold: bull, bearishThreshold: bear,
            reasoning: reasoning
        )

        return validate(raw)
    }

    /// Validate and normalize the raw recommendation. Returns nil if fundamentally invalid.
    static func validate(_ raw: RawRecommendation) -> SocialWeightRecommendation? {
        // Clamp each weight to [0.05, 0.60]
        let sw = min(max(raw.sentimentWeight, 0.05), 0.60)
        let gw = min(max(raw.galaxyScoreWeight, 0.05), 0.60)
        let aw = min(max(raw.altRankWeight, 0.05), 0.60)
        let dw = min(max(raw.dominanceWeight, 0.05), 0.60)

        // Normalize to sum 1.0
        let total = sw + gw + aw + dw
        guard total > 0 else { return nil }
        let normSW = sw / total
        let normGW = gw / total
        let normAW = aw / total
        let normDW = dw / total

        // Clamp edge and thresholds
        let edgeBps = min(max(raw.edgeMultiplierBps, 10), 100)
        let bullish = min(max(raw.bullishThreshold, 55), 85)
        let bearish = min(max(raw.bearishThreshold, 15), 45)

        // Ensure gap ≥ 10
        guard bearish + Self.minimumThresholdGap <= bullish else {
            AppLogger.warn("SocialWeightTuner: Invalid threshold gap (bearish=\(bearish), bullish=\(bullish))")
            return nil
        }

        AppLogger.info("SocialWeightTuner: Validated recommendation — sent=\(String(format: "%.2f", normSW)) gal=\(String(format: "%.2f", normGW)) alt=\(String(format: "%.2f", normAW)) dom=\(String(format: "%.2f", normDW)) edge=\(String(format: "%.0f", edgeBps))bps bull=\(String(format: "%.0f", bullish)) bear=\(String(format: "%.0f", bearish))")

        return SocialWeightRecommendation(
            sentimentWeight: normSW,
            galaxyScoreWeight: normGW,
            altRankWeight: normAW,
            dominanceWeight: normDW,
            edgeMultiplierBps: edgeBps,
            bullishThreshold: bullish,
            bearishThreshold: bearish,
            reasoning: raw.reasoning,
            timestamp: Date()
        )
    }

    /// Instance wrapper for validate (calls static version).
    private nonisolated func validate(_ raw: RawRecommendation) -> SocialWeightRecommendation? {
        Self.validate(raw)
    }
}
