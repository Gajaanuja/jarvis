//
//  GeminiService.swift
//  Jarvis
//
//  Created by Jaanu Megalathan on 2026-05-20.
//

import Foundation

// 3 Gemini models supported in Jarvis
enum GeminiModel: String, CaseIterable {
    case pro       = "gemini-3.5-flash"
    case flash     = "gemini-2.5-flash"
    case flashLite = "gemini-3.1-flash-lite-preview"
}

/// One function call requested by Gemini.
struct GeminiFunctionCall {
    let name: String
    let args: [String: Any]
}

/// A parsed Gemini turn.
///
/// `rawContent` is the model's `content` object exactly as returned. It MUST be sent back
/// unchanged in the next request when a function call is involved: Gemini 2.5+/3.x attach a
/// `thoughtSignature` to function-call parts, and the API rejects follow-up requests with
/// "Function call is missing a thought_signature" if the part is rebuilt by hand.
struct GeminiTurn {
    let text: String
    let functionCalls: [GeminiFunctionCall]
    let rawContent: [String: Any]
}

class GeminiService {
    private let apiKey: String
    private let base = "https://generativelanguage.googleapis.com/v1beta/models"
    private let session: URLSession

    // Local rate-limit tracking per model (free-tier RPM guard)
    private var requestTimestamps: [GeminiModel: [Date]] = [:]
    private let rpmLimits: [GeminiModel: Int] = [.pro: 10, .flash: 10, .flashLite: 15]

    init(apiKey: String) {
        self.apiKey = apiKey
        let config = URLSessionConfiguration.default
        // Per-request timeouts are set in generate(): short for voice, long for typed chat.
        config.timeoutIntervalForRequest  = 90
        config.timeoutIntervalForResource = 120
        session = URLSession(configuration: config)
    }

    // MARK: - Rate Limit Check

    func isRateLimited(_ model: GeminiModel) -> Bool {
        let windowStart = Date().addingTimeInterval(-60)
        let recent = (requestTimestamps[model] ?? []).filter { $0 > windowStart }
        requestTimestamps[model] = recent
        return recent.count >= (rpmLimits[model] ?? 10)
    }

    private func recordRequest(_ model: GeminiModel) {
        requestTimestamps[model, default: []].append(Date())
    }

    // MARK: - Generate

    /// Sends one generateContent request and returns the parsed turn.
    func generate(
        contents: [[String: Any]],
        system: String? = nil,
        tools: [[String: Any]] = [],
        model: GeminiModel,
        fast: Bool = true
    ) async throws -> GeminiTurn {
        guard !apiKey.isEmpty, !apiKey.hasPrefix("YOUR_") else {
            throw AIQuotaError.invalidKey(model: model.rawValue, message: "Gemini API key is not configured in Config.swift")
        }
        if isRateLimited(model) {
            throw AIQuotaError.rateLimited(model: model.rawValue, message: "Local RPM limit reached")
        }
        recordRequest(model)
        print("🧠 [Gemini] → \(model.rawValue)")

        guard let url = URL(string: "\(base)/\(model.rawValue):generateContent") else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Key in a header, not the URL, so it never ends up in logs or crash reports.
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        var body: [String: Any] = ["contents": contents]
        if let system, !system.isEmpty {
            body["systemInstruction"] = ["parts": [["text": system]]]
        }
        if !tools.isEmpty {
            body["tools"] = [["function_declarations": tools]]
        }
        if fast {
            // Voice needs fast answers: keep thinking light. (3.x uses thinkingLevel, 2.5 uses thinkingBudget.)
            let thinking: [String: Any] = model.rawValue.hasPrefix("gemini-2.5")
                ? ["thinkingBudget": 512]
                : ["thinkingLevel": "low"]
            body["generationConfig"] = ["thinkingConfig": thinking]
            req.timeoutInterval = 20       // a voice assistant must never hang
        } else {
            // Typed chat: let the model think as much as it needs, like the web app does.
            req.timeoutInterval = 90
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let error as URLError where error.code == .timedOut {
            throw AIQuotaError.apiError(model: model.rawValue, statusCode: 504, message: "Request timed out")
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        if let error = json?["error"] as? [String: Any] ?? (statusCode >= 400 ? [:] : nil) {
            let code   = error["code"] as? Int ?? statusCode
            let msg    = error["message"] as? String ?? "HTTP \(statusCode)"
            let status = error["status"] as? String ?? ""
            print("🔴 [Gemini] \(model.rawValue) HTTP \(code) \(status): \(msg)")

            if code == 429 || status == "RESOURCE_EXHAUSTED" || AIQuotaError.isQuotaMessage(msg) {
                throw AIQuotaError.quotaExhausted(model: model.rawValue, message: msg)
            }
            if code == 401 || code == 403 || status == "PERMISSION_DENIED" || status == "UNAUTHENTICATED" {
                throw AIQuotaError.invalidKey(model: model.rawValue, message: msg)
            }
            throw AIQuotaError.apiError(model: model.rawValue, statusCode: code, message: msg)
        }

        guard let json else { throw AIQuotaError.noResponse(model: model.rawValue) }
        return try parse(json, model: model)
    }

    // MARK: - Parse

    private func parse(_ json: [String: Any], model: GeminiModel) throws -> GeminiTurn {
        // Prompt blocked by safety filters
        if let feedback = json["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String {
            return GeminiTurn(
                text: "Sorry, I can't help with that one.",
                functionCalls: [],
                rawContent: ["role": "model", "parts": [["text": "(blocked: \(reason))"]]]
            )
        }

        guard let candidate = (json["candidates"] as? [[String: Any]])?.first else {
            throw AIQuotaError.noResponse(model: model.rawValue)
        }

        let content = candidate["content"] as? [String: Any] ?? [:]
        let parts   = content["parts"] as? [[String: Any]] ?? []

        // Collect EVERY part (thinking models may return several text parts and/or parallel calls).
        // Skip internal "thought" parts.
        let text = parts
            .filter { ($0["thought"] as? Bool) != true }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let calls = parts.compactMap { part -> GeminiFunctionCall? in
            guard let fc = part["functionCall"] as? [String: Any],
                  let name = fc["name"] as? String else { return nil }
            return GeminiFunctionCall(name: name, args: fc["args"] as? [String: Any] ?? [:])
        }

        if text.isEmpty && calls.isEmpty {
            let reason = candidate["finishReason"] as? String ?? "unknown"
            print("⚠️ [Gemini] Empty response, finishReason=\(reason)")
            if reason == "SAFETY" || reason == "PROHIBITED_CONTENT" {
                return GeminiTurn(text: "Sorry, I can't help with that one.", functionCalls: [],
                                  rawContent: ["role": "model", "parts": [["text": "(blocked)"]]])
            }
            throw AIQuotaError.noResponse(model: model.rawValue)
        }

        var raw = content
        raw["role"] = "model"
        return GeminiTurn(text: text, functionCalls: calls, rawContent: raw)
    }
}
