import Foundation

struct MLPrediction: Sendable, Hashable {
    let signal: MLSignal
    let confidence: Double  // 0-1
}

protocol MLInferenceClient {
    func predict(features: FeatureVector) async throws -> MLPrediction
}

/// On-device inference using feature-based rules.
/// Designed as a drop-in for a real CoreML .mlmodel when available.
/// Uses the same 6-feature vector: [return, volatility, rsi, macd, socialLag1, socialLag3]
struct CoreMLInferenceClient: MLInferenceClient {
    private enum Feature: Int {
        case ret = 0, volatility, rsi, macd, socialLag1, socialLag3
    }

    func predict(features: FeatureVector) async throws -> MLPrediction {
        let vals = features.values
        guard vals.count >= 6 else {
            return MLPrediction(signal: .hold, confidence: 0)
        }

        let ret = vals[Feature.ret.rawValue]
        let vol = vals[Feature.volatility.rawValue]
        let rsi = vals[Feature.rsi.rawValue]
        let macd = vals[Feature.macd.rawValue]
        let social1 = vals[Feature.socialLag1.rawValue]
        let social3 = vals[Feature.socialLag3.rawValue]

        var buyScore = 0.0
        var sellScore = 0.0

        // RSI signals
        if rsi < 30 { buyScore += 0.30 }
        else if rsi < 45 { buyScore += 0.15 }
        else if rsi > 70 { sellScore += 0.30 }
        else if rsi > 55 { sellScore += 0.10 }

        // MACD signals
        if macd > 0.001 { buyScore += 0.20 }
        else if macd > 0 { buyScore += 0.10 }
        else if macd < -0.001 { sellScore += 0.20 }
        else if macd < 0 { sellScore += 0.10 }

        // Momentum (return)
        if ret > 0.01 { buyScore += 0.15 }
        else if ret > 0 { buyScore += 0.05 }
        else if ret < -0.01 { sellScore += 0.15 }
        else if ret < 0 { sellScore += 0.05 }

        // Social sentiment
        let avgSocial = (social1 + social3) / 2
        if avgSocial > 0.3 { buyScore += 0.10 }
        else if avgSocial < -0.3 { sellScore += 0.10 }

        // Volatility penalty
        let volPenalty = min(0.15, vol * 2)
        buyScore = max(0, buyScore - volPenalty)
        sellScore = max(0, sellScore - volPenalty)

        // Decision
        let threshold = 0.35
        if buyScore > threshold && buyScore > sellScore + 0.10 {
            return MLPrediction(signal: .buy, confidence: min(0.85, buyScore))
        } else if sellScore > threshold && sellScore > buyScore + 0.10 {
            return MLPrediction(signal: .sell, confidence: min(0.85, sellScore))
        } else {
            return MLPrediction(signal: .hold, confidence: max(buyScore, sellScore))
        }
    }
}

// MARK: - Future CoreML Model Integration
// To use a real CoreML model:
// 1. Train using toth-ml/train.py and export with coremltools:
//    import coremltools as ct
//    model = ct.converters.xgboost.convert(xgb_model, feature_names=FEATURE_COLS)
//    model.save("TothSignalModel.mlmodel")
// 2. Add TothSignalModel.mlmodel to the Xcode project
// 3. Replace the rule-based predict() above with:
//    let mlModel = try TothSignalModel(configuration: .init())
//    let input = TothSignalModelInput(features: MLMultiArray(vals))
//    let output = try mlModel.prediction(input: input)
//    return MLPrediction(signal: MLSignal(rawValue: output.signal), confidence: output.confidence)

struct PythonServiceClient: MLInferenceClient {
    let baseURL: URL

    func predict(features: FeatureVector) async throws -> MLPrediction {
        var request = URLRequest(url: baseURL.appendingPathComponent("predict"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["features": Array(features.values)]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            return MLPrediction(signal: .hold, confidence: 0)
        }
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let signalStr = decoded?["signal"] as? String ?? "hold"
        let confidence = decoded?["confidence"] as? Double ?? 0
        let signal = MLSignal(rawValue: signalStr) ?? .hold
        return MLPrediction(signal: signal, confidence: confidence)
    }
}
