import Foundation

enum LunarCrushError: Error, LocalizedError, CustomStringConvertible {
    case missingAPIKey
    case invalidURL
    case invalidResponse(statusCode: Int)

    var description: String { errorDescription ?? "LunarCrush error" }

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Missing LunarCrush API key"
        case .invalidURL:
            return "Invalid LunarCrush URL"
        case .invalidResponse(let code):
            switch code {
            case 401: return "LunarCrush API key invalid or expired (HTTP 401). Regenerate at lunarcrush.com/developers"
            case 402: return "LunarCrush API requires paid subscription (HTTP 402). Upgrade at lunarcrush.com/pricing"
            case 403: return "LunarCrush API forbidden (HTTP 403). Check subscription tier"
            case 429: return "LunarCrush rate limit exceeded (HTTP 429)"
            default:  return "LunarCrush API error (HTTP \(code))"
            }
        }
    }
}

private struct LunarCrushSnapshotResponse: Decodable {
    let data: [LunarCrushCoinPayload]
}

private struct LunarCrushSingleCoinResponse: Decodable {
    let config: LunarCrushConfigPayload?
    let data: LunarCrushCoinPayload?
}

private struct LunarCrushConfigPayload: Decodable {
    let generated: Double?
}

private struct LunarCrushCoinPayload: Decodable {
    let symbol: String?
    let time: Double?
    let generated: Double?
    let sentiment: Double?
    let galaxyScore: Double?
    let altRank: Double?
    let socialDominance: Double?
    let interactions24h: Double?

    enum CodingKeys: String, CodingKey {
        case symbol
        case time
        case generated
        case sentiment
        case galaxyScore = "galaxy_score"
        case altRank = "alt_rank"
        case socialDominance = "social_dominance"
        case interactions24h = "interactions_24h"
    }
}

final class LunarCrushClient {
    private let apiKey: String?
    private let baseURL: URL
    private let urlSession: URLSession

    init(apiKey: String?, baseURL: URL = URL(string: "https://lunarcrush.com/api4")!, urlSession: URLSession = .shared) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.urlSession = urlSession
    }

    func fetchSnapshot(symbols: [String]) async throws -> [SocialSignalSnapshot] {
        guard let apiKey, !apiKey.isEmpty else {
            throw LunarCrushError.missingAPIKey
        }

        let requested = Array(Set(symbols.map { $0.uppercased() }))
        if requested.isEmpty {
            return try await fetchListSnapshot(apiKey: apiKey)
        }

        // Parallel fetch using TaskGroup (M4: up to 10 concurrent tasks)
        let snapshots = try await withThrowingTaskGroup(of: SocialSignalSnapshot?.self) { group in
            for symbol in requested {
                group.addTask {
                    try await self.fetchCoinSnapshot(symbol: symbol, apiKey: apiKey)
                }
            }
            var results: [SocialSignalSnapshot] = []
            for try await snapshot in group {
                if let snapshot { results.append(snapshot) }
            }
            return results
        }
        return snapshots
    }

    func resolveFreshSnapshots(
        fetched: [SocialSignalSnapshot],
        persisted: [String: SocialSignalSnapshot],
        stalenessThresholdSeconds: TimeInterval,
        referenceTime: Date = Date()
    ) -> [String: SocialSignalSnapshot] {
        let fetchedMap = Dictionary(uniqueKeysWithValues: fetched.map { ($0.symbol, $0) })
        let allSymbols = Set(fetchedMap.keys).union(persisted.keys)
        var result: [String: SocialSignalSnapshot] = [:]

        for symbol in allSymbols {
            if let freshFetched = fetchedMap[symbol], isFresh(freshFetched, threshold: stalenessThresholdSeconds, referenceTime: referenceTime) {
                result[symbol] = freshFetched
                continue
            }
            if let fallback = persisted[symbol], isFresh(fallback, threshold: stalenessThresholdSeconds, referenceTime: referenceTime) {
                result[symbol] = fallback
            }
        }
        return result
    }

    func isFresh(_ snapshot: SocialSignalSnapshot, threshold: TimeInterval, referenceTime: Date = Date()) -> Bool {
        snapshot.stalenessSeconds(reference: referenceTime) <= threshold
    }

    private func fetchListSnapshot(apiKey: String) async throws -> [SocialSignalSnapshot] {
        guard let url = URLComponents(url: baseURL.appendingPathComponent("public/coins/list/v2"), resolvingAgainstBaseURL: false)?.url else {
            throw LunarCrushError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await urlSession.data(for: request)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard httpStatus == 200 else {
            throw LunarCrushError.invalidResponse(statusCode: httpStatus)
        }
        let payload = try JSONDecoder().decode(LunarCrushSnapshotResponse.self, from: data)
        let now = Date()
        return payload.data.compactMap { row in
            snapshot(from: row, fallbackGeneratedAt: now)
        }
    }

    private func fetchCoinSnapshot(symbol: String, apiKey: String) async throws -> SocialSignalSnapshot? {
        guard let url = URLComponents(url: baseURL.appendingPathComponent("public/coins/\(symbol)/v1"), resolvingAgainstBaseURL: false)?.url else {
            throw LunarCrushError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await urlSession.data(for: request)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard httpStatus == 200 else {
            throw LunarCrushError.invalidResponse(statusCode: httpStatus)
        }

        let decoded = try JSONDecoder().decode(LunarCrushSingleCoinResponse.self, from: data)
        let generatedFallback = Date(timeIntervalSince1970: decoded.config?.generated ?? Date().timeIntervalSince1970)
        guard let payload = decoded.data else { return nil }
        return snapshot(from: payload, fallbackGeneratedAt: generatedFallback)
    }

    private func snapshot(from payload: LunarCrushCoinPayload, fallbackGeneratedAt: Date) -> SocialSignalSnapshot? {
        guard let symbol = payload.symbol else { return nil }
        let generatedSeconds = payload.generated ?? fallbackGeneratedAt.timeIntervalSince1970
        let generatedAt = Date(timeIntervalSince1970: generatedSeconds)
        let metricSeconds = payload.time ?? generatedSeconds
        let metricTime = Date(timeIntervalSince1970: metricSeconds)
        return SocialSignalSnapshot(
            symbol: symbol.uppercased(),
            time: metricTime,
            sentiment: payload.sentiment ?? 50,
            galaxyScore: payload.galaxyScore ?? 50,
            altRank: payload.altRank ?? 100,
            socialDominance: payload.socialDominance ?? 0,
            interactions24h: payload.interactions24h ?? 0,
            generatedAt: generatedAt,
            source: .lunarCrush
        )
    }
}
