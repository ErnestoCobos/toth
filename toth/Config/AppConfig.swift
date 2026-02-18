import Foundation

struct AppConfig: Sendable {
    enum Environment: String, Sendable {
        case testnet
        case mainnet
    }

    enum MLMode: String, Sendable {
        case coreML
        case pythonService
        case deepSeek
        case ensemble
    }

    var environment: Environment = .testnet
    var mlMode: MLMode = .pythonService
    var baseCurrency: String = "USDT"
    var startingCapitalUSDT: Decimal = 100

    var timeFrame: String = "1h"
    var universeSize: Int = 20
    var tradingSymbols: [String] = ["BTCUSDT", "ETHUSDT", "SOLUSDT"]

    var maxPositionPct: Decimal = 0.10
    var maxDailyLossPct: Decimal = 0.02
    var maxDrawdownPct: Decimal = 0.10
    var perTradeRiskPct: Decimal = 0.01
    var stopLossPct: Decimal = 0.02
    var takeProfitPct: Decimal = 0.04
    var trailingStopATRMultiplier: Double = 2.0  // Trailing SL offset = ATR * multiplier

    var slippageBps: Decimal = 5
    var feeBps: Decimal = 10
    var minNotionalUSDT: Decimal = 5
    var minEdgeOverCostBps: Decimal = 8

    var backtestSeed: UInt64 = 42
    var riskFreeRateAnnual: Double = 0.0

    var lunarCrushEnabled: Bool = false
    var socialStalenessThresholdSeconds: TimeInterval = 7_200
    var loopIntervalSeconds: TimeInterval = 3600

    var pythonServiceURL: String = "http://127.0.0.1:8000"
    var liveTradingEnabled: Bool = false

    // DeepSeek LLM config
    var deepSeekBaseURL: String = "https://api.deepseek.com"
    var deepSeekModel: String = "deepseek-chat"

    // Social signal weights (must sum to ~1.0)
    var socialSentimentWeight: Double = 0.40
    var socialGalaxyScoreWeight: Double = 0.30
    var socialAltRankWeight: Double = 0.20
    var socialDominanceWeight: Double = 0.10
    var socialEdgeMultiplierBps: Double = 30.0
    var socialBullishSentimentThreshold: Double = 65.0
    var socialBearishSentimentThreshold: Double = 35.0

    // Reconciliation (live trading only)
    var reconciliationIntervalCycles: Int = 10       // Reconcile every N cycles
    var reconciliationTolerancePct: Double = 0.5     // Ignore <0.5% discrepancies
    var reconciliationHaltThresholdPct: Double = 5.0 // Halt if >5% discrepancy

    // Social weight auto-tuning (DeepSeek Reasoner)
    var socialWeightAutoTuning: Bool = false
    var socialWeightTuningIntervalCycles: Int = 10

    // Notifications
    var notificationsEnabled: Bool = false
    var telegramChatId: String = ""

    // MARK: - Persistence

    func save() {
        let d = UserDefaults.standard
        d.set(environment.rawValue, forKey: "toth.environment")
        d.set(mlMode.rawValue, forKey: "toth.mlMode")
        d.set(baseCurrency, forKey: "toth.baseCurrency")
        d.set(timeFrame, forKey: "toth.timeFrame")
        d.set(universeSize, forKey: "toth.universeSize")
        d.set(tradingSymbols, forKey: "toth.tradingSymbols")
        d.set(liveTradingEnabled, forKey: "toth.liveTradingEnabled")
        d.set(lunarCrushEnabled, forKey: "toth.lunarCrushEnabled")
        d.set(loopIntervalSeconds, forKey: "toth.loopIntervalSeconds")
        d.set(pythonServiceURL, forKey: "toth.pythonServiceURL")
        d.set(deepSeekBaseURL, forKey: "toth.deepSeekBaseURL")
        d.set(deepSeekModel, forKey: "toth.deepSeekModel")
        d.set(trailingStopATRMultiplier, forKey: "toth.trailingStopATRMultiplier")
        d.set(backtestSeed, forKey: "toth.backtestSeed")
        d.set(riskFreeRateAnnual, forKey: "toth.riskFreeRateAnnual")
        d.set(socialSentimentWeight, forKey: "toth.socialSentimentWeight")
        d.set(socialGalaxyScoreWeight, forKey: "toth.socialGalaxyScoreWeight")
        d.set(socialAltRankWeight, forKey: "toth.socialAltRankWeight")
        d.set(socialDominanceWeight, forKey: "toth.socialDominanceWeight")
        d.set(socialEdgeMultiplierBps, forKey: "toth.socialEdgeMultiplierBps")
        d.set(socialBullishSentimentThreshold, forKey: "toth.socialBullishSentimentThreshold")
        d.set(socialBearishSentimentThreshold, forKey: "toth.socialBearishSentimentThreshold")
        d.set(socialStalenessThresholdSeconds, forKey: "toth.socialStalenessThresholdSeconds")
        d.set(socialWeightAutoTuning, forKey: "toth.socialWeightAutoTuning")
        d.set(socialWeightTuningIntervalCycles, forKey: "toth.socialWeightTuningIntervalCycles")
        d.set(notificationsEnabled, forKey: "toth.notificationsEnabled")
        d.set(telegramChatId, forKey: "toth.telegramChatId")
        // Decimals → Double for storage
        d.set(NSDecimalNumber(decimal: startingCapitalUSDT).doubleValue, forKey: "toth.startingCapitalUSDT")
        d.set(NSDecimalNumber(decimal: maxPositionPct).doubleValue, forKey: "toth.maxPositionPct")
        d.set(NSDecimalNumber(decimal: maxDailyLossPct).doubleValue, forKey: "toth.maxDailyLossPct")
        d.set(NSDecimalNumber(decimal: maxDrawdownPct).doubleValue, forKey: "toth.maxDrawdownPct")
        d.set(NSDecimalNumber(decimal: perTradeRiskPct).doubleValue, forKey: "toth.perTradeRiskPct")
        d.set(NSDecimalNumber(decimal: stopLossPct).doubleValue, forKey: "toth.stopLossPct")
        d.set(NSDecimalNumber(decimal: takeProfitPct).doubleValue, forKey: "toth.takeProfitPct")
        d.set(NSDecimalNumber(decimal: slippageBps).doubleValue, forKey: "toth.slippageBps")
        d.set(NSDecimalNumber(decimal: feeBps).doubleValue, forKey: "toth.feeBps")
        d.set(NSDecimalNumber(decimal: minNotionalUSDT).doubleValue, forKey: "toth.minNotionalUSDT")
        d.set(NSDecimalNumber(decimal: minEdgeOverCostBps).doubleValue, forKey: "toth.minEdgeOverCostBps")
    }

    static func load() -> AppConfig {
        var c = AppConfig()
        let d = UserDefaults.standard
        if let env = d.string(forKey: "toth.environment"), let e = Environment(rawValue: env) { c.environment = e }
        if let ml = d.string(forKey: "toth.mlMode"), let m = MLMode(rawValue: ml) { c.mlMode = m }
        if let s = d.string(forKey: "toth.baseCurrency"), !s.isEmpty { c.baseCurrency = s }
        if let s = d.string(forKey: "toth.timeFrame"), !s.isEmpty { c.timeFrame = s }
        if let arr = d.array(forKey: "toth.tradingSymbols") as? [String], !arr.isEmpty { c.tradingSymbols = arr }
        if let s = d.string(forKey: "toth.pythonServiceURL"), !s.isEmpty { c.pythonServiceURL = s }
        if let s = d.string(forKey: "toth.deepSeekBaseURL"), !s.isEmpty { c.deepSeekBaseURL = s }
        if let s = d.string(forKey: "toth.deepSeekModel"), !s.isEmpty { c.deepSeekModel = s }
        if let s = d.string(forKey: "toth.telegramChatId") { c.telegramChatId = s }
        // Bool keys — only override if key exists
        if d.object(forKey: "toth.liveTradingEnabled") != nil { c.liveTradingEnabled = d.bool(forKey: "toth.liveTradingEnabled") }
        if d.object(forKey: "toth.lunarCrushEnabled") != nil { c.lunarCrushEnabled = d.bool(forKey: "toth.lunarCrushEnabled") }
        if d.object(forKey: "toth.socialWeightAutoTuning") != nil { c.socialWeightAutoTuning = d.bool(forKey: "toth.socialWeightAutoTuning") }
        if d.object(forKey: "toth.notificationsEnabled") != nil { c.notificationsEnabled = d.bool(forKey: "toth.notificationsEnabled") }
        // Double keys — only override if non-zero (UserDefaults returns 0 for missing keys)
        let dblKeys: [(WritableKeyPath<AppConfig, Double>, String)] = [
            (\.loopIntervalSeconds, "toth.loopIntervalSeconds"),
            (\.trailingStopATRMultiplier, "toth.trailingStopATRMultiplier"),
            (\.riskFreeRateAnnual, "toth.riskFreeRateAnnual"),
            (\.socialSentimentWeight, "toth.socialSentimentWeight"),
            (\.socialGalaxyScoreWeight, "toth.socialGalaxyScoreWeight"),
            (\.socialAltRankWeight, "toth.socialAltRankWeight"),
            (\.socialDominanceWeight, "toth.socialDominanceWeight"),
            (\.socialEdgeMultiplierBps, "toth.socialEdgeMultiplierBps"),
            (\.socialBullishSentimentThreshold, "toth.socialBullishSentimentThreshold"),
            (\.socialBearishSentimentThreshold, "toth.socialBearishSentimentThreshold"),
            (\.socialStalenessThresholdSeconds, "toth.socialStalenessThresholdSeconds"),
        ]
        for (kp, key) in dblKeys {
            if d.object(forKey: key) != nil { c[keyPath: kp] = d.double(forKey: key) }
        }
        // Int keys
        if d.object(forKey: "toth.universeSize") != nil { c.universeSize = d.integer(forKey: "toth.universeSize") }
        if d.object(forKey: "toth.backtestSeed") != nil { c.backtestSeed = UInt64(d.integer(forKey: "toth.backtestSeed")) }
        if d.object(forKey: "toth.socialWeightTuningIntervalCycles") != nil { c.socialWeightTuningIntervalCycles = d.integer(forKey: "toth.socialWeightTuningIntervalCycles") }
        // Decimal keys (stored as Double)
        let decKeys: [(WritableKeyPath<AppConfig, Decimal>, String)] = [
            (\.startingCapitalUSDT, "toth.startingCapitalUSDT"),
            (\.maxPositionPct, "toth.maxPositionPct"),
            (\.maxDailyLossPct, "toth.maxDailyLossPct"),
            (\.maxDrawdownPct, "toth.maxDrawdownPct"),
            (\.perTradeRiskPct, "toth.perTradeRiskPct"),
            (\.stopLossPct, "toth.stopLossPct"),
            (\.takeProfitPct, "toth.takeProfitPct"),
            (\.slippageBps, "toth.slippageBps"),
            (\.feeBps, "toth.feeBps"),
            (\.minNotionalUSDT, "toth.minNotionalUSDT"),
            (\.minEdgeOverCostBps, "toth.minEdgeOverCostBps"),
        ]
        for (kp, key) in decKeys {
            if d.object(forKey: key) != nil { c[keyPath: kp] = Decimal(d.double(forKey: key)) }
        }
        return c
    }

    func validate() throws {
        guard startingCapitalUSDT > 0 else {
            throw ConfigError.invalid("startingCapitalUSDT must be > 0")
        }
        guard !tradingSymbols.isEmpty else {
            throw ConfigError.invalid("tradingSymbols must not be empty")
        }
        guard maxPositionPct > 0, maxPositionPct <= 1 else {
            throw ConfigError.invalid("maxPositionPct must be in (0, 1]")
        }
        guard maxDailyLossPct > 0, maxDailyLossPct <= 1 else {
            throw ConfigError.invalid("maxDailyLossPct must be in (0, 1]")
        }
        guard maxDrawdownPct > 0, maxDrawdownPct <= 1 else {
            throw ConfigError.invalid("maxDrawdownPct must be in (0, 1]")
        }
        guard perTradeRiskPct > 0, perTradeRiskPct <= 1 else {
            throw ConfigError.invalid("perTradeRiskPct must be in (0, 1]")
        }
        guard stopLossPct > 0, stopLossPct < 1 else {
            throw ConfigError.invalid("stopLossPct must be in (0, 1)")
        }
        guard takeProfitPct > 0, takeProfitPct < 1 else {
            throw ConfigError.invalid("takeProfitPct must be in (0, 1)")
        }
        guard feeBps >= 0 else {
            throw ConfigError.invalid("feeBps must be >= 0")
        }
        guard slippageBps >= 0 else {
            throw ConfigError.invalid("slippageBps must be >= 0")
        }
        guard minNotionalUSDT > 0 else {
            throw ConfigError.invalid("minNotionalUSDT must be > 0")
        }
        guard loopIntervalSeconds >= 1 else {
            throw ConfigError.invalid("loopIntervalSeconds must be >= 1")
        }
        guard universeSize > 0 else {
            throw ConfigError.invalid("universeSize must be > 0")
        }
    }

    enum ConfigError: Error, CustomStringConvertible {
        case invalid(String)

        var description: String {
            switch self {
            case .invalid(let detail):
                return "Invalid configuration: \(detail)"
            }
        }
    }
}
