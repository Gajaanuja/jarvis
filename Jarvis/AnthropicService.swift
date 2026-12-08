//
//  AnthropicService.swift
//  Jarvis
//
//  Created by Jaanu Megalathan on 2026-05-20.
//

import Foundation

struct AnthropicToolCall {
    let id: String
    let name: String
    let args: [String: Any]
}

/// A parsed Claude turn. `rawContent` must be echoed back verbatim as the assistant
/// message when answering tool calls.
struct AnthropicTurn {
    let text: String
    let toolCalls: [AnthropicToolCall]
    let rawContent: [[String: Any]]
}

class AnthropicService {
    private let apiKey: String
    private let endpoint = "https://api.anthropic.com/v1/messages"

    private let session: URLSession

    init(apiKey: String) {
        self.apiKey = apiKey
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest  = 60    // long, detailed chat answers take a while
        config.timeoutIntervalForResource = 120
        session = URLSession(configuration: config)
    }

    func chat(
        messages: [[String: Any]],
        tools: [[String: Any]] = [],
        model: String = Config.claudeModel1,
        system: String = "You are Jarvis, a concise AI assistant.",
        maxTokens: Int = 1024
    ) async throws -> AnthropicTurn {
        // Fast-fail if API key is not configured or placeholder
        guard !apiKey.isEmpty, apiKey != "YOUR_ANTHROPIC_KEY" else {
            throw AIQuotaError.invalidKey(model: model, message: "Anthropic API key is not configured in Config.swift")
        }

        guard let url = URL(string: endpoint) else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey,             forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01",       forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "model":      model,
            "max_tokens": maxTokens,
            "system":     system,
            "messages":   messages
        ]

        if !tools.isEmpty {
            body["tools"] = tools.map { tool -> [String: Any] in
                var t: [String: Any] = [
                    "name": tool["name"] as? String ?? "",
                    "description": tool["description"] as? String ?? ""
                ]
                if let params = tool["parameters"] as? [String: Any] {
                    t["input_schema"] = params
                } else {
                    t["input_schema"] = ["type": "object", "properties": [:]]
                }
                return t
            }
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let httpResponse = response as? HTTPURLResponse
        let statusCode = httpResponse?.statusCode ?? 500

        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        // Handle Quota, Rate Limit, or Service errors
        if statusCode != 200 {
            let errorObj = json?["error"] as? [String: Any]
            let errorType = errorObj?["type"] as? String ?? "api_error"
            let errorMsg = errorObj?["message"] as? String ?? (String(data: data, encoding: .utf8) ?? "HTTP \(statusCode)")

            if statusCode == 429 || statusCode == 529 || errorType == "rate_limit_error" || errorType == "overloaded_error" || AIQuotaError.isQuotaMessage(errorMsg) {
                print("🔴 [Anthropic] Quota/Rate limit returned by \(model): \(errorMsg)")
                throw AIQuotaError.quotaExhausted(model: model, message: errorMsg)
            } else if errorType == "authentication_error" {
                print("🔴 [Anthropic] Authentication error on \(model): \(errorMsg)")
                throw AIQuotaError.invalidKey(model: model, message: errorMsg)
            } else {
                print("🔴 [Anthropic] HTTP \(statusCode) error: \(errorMsg)")
                throw AIQuotaError.apiError(model: model, statusCode: statusCode, message: errorMsg)
            }
        }

        guard let content = json?["content"] as? [[String: Any]] else {
            throw AIQuotaError.noResponse(model: model)
        }

        let toolCalls = content.compactMap { item -> AnthropicToolCall? in
            guard (item["type"] as? String) == "tool_use",
                  let id = item["id"] as? String,
                  let name = item["name"] as? String else { return nil }
            return AnthropicToolCall(id: id, name: name, args: item["input"] as? [String: Any] ?? [:])
        }

        let text = content
            .compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if text.isEmpty && toolCalls.isEmpty {
            throw AIQuotaError.noResponse(model: model)
        }
        return AnthropicTurn(text: text, toolCalls: toolCalls, rawContent: content)
    }
}
