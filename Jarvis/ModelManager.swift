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

// MARK: - Question complexity (smart model routing)

/// How demanding a request is. Decides which models are tried first, so light questions
/// never wake a heavy model and hard ones don't get a shallow answer.
enum QueryComplexity: Int, Comparable, CustomStringConvertible {
    case simple = 0     // greetings, quick commands, one-line facts
    case standard = 1   // normal questions
    case complex = 2    // explanations, code, analysis, multi-step research

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    var description: String { ["simple", "standard", "complex"][rawValue] }

    /// Classifies locally (no API call, instant).
    /// - Parameters:
    ///   - typed: typed in the chat window (people type harder questions than they speak).
    ///   - previous: complexity of the last request, used for short follow-ups ("why?", "go on").
    static func classify(_ input: String, typed: Bool, previous: QueryComplexity? = nil) -> QueryComplexity {
        let text = input.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        let wordSet = Set(words)
        let has = { (phrases: [String]) in phrases.contains { p in p.contains(" ") ? text.contains(p) : wordSet.contains(p) } }

        // Short follow-up to an earlier answer: keep the same tier as the conversation.
        let followUps = ["why", "how come", "elaborate", "explain more", "more detail", "go on", "continue",
                         "tell me more", "expand", "what about", "and then", "example", "examples", "again"]
        if let previous, words.count <= 8, has(followUps) {
            return max(previous, .standard)
        }

        // --- Complex: deep reasoning, code, long-form writing, multi-step research ---
        if text.contains("```") || words.count > 60 { return .complex }
        let heavy = ["explain", "compare", "analyze", "analyse", "analysis", "design", "architecture", "debug",
                     "refactor", "optimize", "optimise", "algorithm", "prove", "derive", "evaluate", "critique",
                     "pros and cons", "step by step", "in detail", "detailed", "essay", "report", "strategy",
                     "research", "scrape", "summarize", "summarise", "difference between", "trade-off", "tradeoff",
                     "plan for", "write a program", "write code", "write a function", "write a script",
                     "implement", "code for", "swift", "python", "javascript", "sql", "kotlin", "java",
                     "error", "bug", "crash", "exception", "conferences", "deadlines"]
        let heavyHits = heavy.filter { p in p.contains(" ") ? text.contains(p) : wordSet.contains(p) }.count
        if heavyHits >= 2 || (heavyHits == 1 && (typed || words.count > 12)) { return .complex }

        // --- Simple: greetings, small talk, device commands, one-liners ---
        let greetings = ["hi", "hello", "hey", "thanks", "thank you", "good morning", "good night",
                         "good evening", "how are you", "what's up", "bye", "ok", "okay", "cool", "nice"]
        let commands = ["timer", "alarm", "remind", "reminder", "volume", "mute", "unmute", "play", "pause",
                        "stop", "skip", "next song", "open", "quit", "close", "launch", "lock", "sleep",
                        "dark mode", "light mode", "screenshot", "weather", "time", "date", "battery",
                        "news", "headlines", "clipboard", "cancel"]
        if words.count <= 4 && has(greetings) { return .simple }
        if words.count <= 14 && has(commands) { return .simple }
        if heavyHits == 1 { return .standard }   // e.g. a short spoken "explain …": real thinking, but keep it quick
        if words.count <= 6 { return .simple }

        return .standard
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
        candidateModels(for: .standard, typed: false)
    }

    /// Model order for a request of this complexity. Light models lead for light questions,
    /// and Claude Opus (the heaviest) is only ever a last resort, never used for simple ones.
    func candidateModels(for complexity: QueryComplexity, typed: Bool) -> [AppModel] {
        let order: [AppModel]
        switch complexity {
        case .simple:
            // Fastest and cheapest first; no Opus at all.
            order = [.geminiLite, .geminiFlash, .geminiPro, .claude1]
        case .standard:
            order = [.geminiFlash, .geminiLite, .geminiPro, .claude1, .claude2]
        case .complex where typed:
            // Typed and hard: the strongest Gemini first (it can take ~30 s, fine for a chat answer).
            order = [.geminiPro, .geminiFlash, .claude1, .claude2, .geminiLite]
        case .complex:
            // Spoken and hard: still needs a quick reply, so a capable-but-fast model leads.
            order = [.geminiFlash, .geminiPro, .claude1, .claude2, .geminiLite]
        }
        let available  = order.filter { !isModelRateLimited($0) }
        let cooledDown = order.filter {  isModelRateLimited($0) }
        return available + cooledDown
    }
}
