//
//  ModelManager.swift
//  Jarvis
//
//  Created by Jaanu Megalathan on 2026-11-02.
//

import Foundation

// MARK: - Quota & Rate Limit Error Definition

enum AIQuotaError: LocalizedError {
    case quotaExhausted(model: String, message: String)
    case rateLimited(model: String, message: String)
    case invalidKey(model: String, message: String)
    case apiError(model: String, statusCode: Int, message: String)
    case noResponse(model: String)
    case allModelsExhausted

    var errorDescription: String? {
        switch self {
        case .quotaExhausted(let model, let msg):
            return "[\(model)] Quota limit reached: \(msg)"
        case .rateLimited(let model, let msg):
            return "[\(model)] Rate limited: \(msg)"
        case .invalidKey(let model, let msg):
            return "[\(model)] Invalid API key: \(msg)"
        case .apiError(let model, let code, let msg):
            return "[\(model)] API Error (\(code)): \(msg)"
        case .noResponse(let model):
            return "[\(model)] No response received"
        case .allModelsExhausted:
            return "All AI models are busy or unavailable right now. Please try again in a minute."
        }
    }

    /// Returns true if this error indicates quota exhaustion, rate limit, or service unavailability
    /// that should trigger automatic fallback to the next model.
    var shouldTriggerFallback: Bool {
        switch self {
        case .quotaExhausted, .rateLimited, .invalidKey:
            return true
        case .apiError(_, let statusCode, let message):
            if statusCode == 429 || statusCode == 529 || statusCode == 402 || statusCode == 403 || statusCode == 503 {
                return true
            }
            return Self.isQuotaMessage(message)
        case .noResponse:
            return true
        case .allModelsExhausted:
            return false
        }
    }

    /// Detects keywords returned by Anthropic or Google Gemini when quota / limits are reached
    static func isQuotaMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        let quotaKeywords = [
            "quota",
            "rate limit",
            "rate_limit",
            "resource_exhausted",
            "resource has been exhausted",
            "too many requests",
            "429",
            "529",
            "overloaded",
            "over capacity",
            "credit_balance_too_low",
            "insufficient_quota",
            "exceeded your current quota",
            "tokens per minute",
            "requests per minute",
            "capacity"
        ]
        return quotaKeywords.contains { lower.contains($0) }
    }
}

// MARK: - 5 Model Hierarchy (Gemini first, Claude fallback)

enum AppModel: String, CaseIterable, Identifiable {
    // Priority 1, 2, 3: Gemini (base)
    case geminiPro   = "Gemini 3.5 Flash"
    case geminiFlash = "Gemini 2.5 Flash"
    case geminiLite  = "Gemini 3.1 Flash-Lite"

    // Priority 4 & 5: Claude (fallback)
    case claude1     = "Claude Sonnet 5.5"
    case claude2     = "Claude Opus 5.5"

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .geminiPro:   return "Gemini"
        case .geminiFlash: return "Gemini Flash"
        case .geminiLite:  return "Gemini Lite"
        case .claude1:     return "Claude Sonnet"
        case .claude2:     return "Claude Opus"
        }
    }

    var agent: AIAgent {
        switch self {
        case .claude1, .claude2:                     return .claude
        case .geminiPro, .geminiFlash, .geminiLite:  return .gemini
        }
    }

    var modelID: String {
        switch self {
        case .geminiPro:   return Config.geminiModelPro
        case .geminiFlash: return Config.geminiModelFlash
        case .geminiLite:  return Config.geminiModelLite
        case .claude1:     return Config.claudeModel1
        case .claude2:     return Config.claudeModel2
        }
    }

    /// Full priority order: Gemini is the base model, Claude is only tried when every Gemini model fails.
    /// Gemini models are ordered by measured voice latency (Dec 2026, this key):
    /// 2.5 Flash ≈ 2–4 s, 3.1 Flash-Lite ≈ 1–2 s (lighter answers), 3.5 Flash ≈ 24–35 s and often 503 "high demand".
    static var priorityOrder: [AppModel] {
        [.geminiFlash, .geminiLite, .geminiPro, .claude1, .claude2]
    }
}

// MARK: - Model Manager (Automatic Switching Engine)

@MainActor
class ModelManager: ObservableObject {
    static let shared = ModelManager()

    /// Tracks cooldown timestamps when a model hits a quota limit
    @Published private(set) var quotaCooldowns: [AppModel: Date] = [:]

    /// The currently active model
    @Published var currentModel: AppModel = .geminiFlash

    /// Cooldown duration before re-testing a rate-limited model (default 60s)
    let cooldownDuration: TimeInterval = 60.0

    /// Returns whether a model is currently in a quota cooldown window
    func isModelRateLimited(_ model: AppModel) -> Bool {
        guard let cooldownUntil = quotaCooldowns[model] else { return false }
        if Date() < cooldownUntil { return true }
        quotaCooldowns.removeValue(forKey: model)
        return false
    }

    /// Mark a model as rate limited / unavailable for a while
    func recordQuotaExhausted(for model: AppModel, duration: TimeInterval? = nil) {
        let until = Date().addingTimeInterval(duration ?? cooldownDuration)
        quotaCooldowns[model] = until
        print("🛑 [ModelManager] \(model.rawValue) cooling down until \(until)")
    }

    func clearQuotaExhausted(for model: AppModel) {
        quotaCooldowns.removeValue(forKey: model)
    }

    /// Candidate models in strict priority order. Healthy models come first;
    /// cooled-down models are kept as a last resort so Jarvis never goes silent.
    func candidateModels() -> [AppModel] {
        let order = AppModel.priorityOrder
        let available  = order.filter { !isModelRateLimited($0) }
        let cooledDown = order.filter {  isModelRateLimited($0) }
        return available + cooledDown
    }
}
