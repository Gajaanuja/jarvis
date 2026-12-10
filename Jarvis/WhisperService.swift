//
//  WhisperService.swift
//  Jarvis
//
//  Speech-to-text. (Historical name — this uses Gemini audio understanding, not OpenAI Whisper.)
//

import Foundation

class WhisperService {
    private let apiKey = Config.geminiAPIKey
    /// Tried in order; the second is a fallback if the first is rate-limited or down.
    private let models = [Config.geminiModelLite, Config.geminiModelFlash]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest  = 15
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

    private let prompt = """
        Transcribe this audio exactly as spoken, in the language it was spoken in. Do not translate. \
        Write each language in its own script: Tamil in Tamil script (தமிழ்), Hindi in Devanagari, \
        English in Latin letters; keep mixed Tamil–English speech mixed, as spoken. Preserve song names, \
        movie names and artist names exactly as heard. If there is no intelligible speech, return \
        an empty response. Return only the transcription, nothing else.
        """

    func transcribe(audioURL: URL) async -> String? {
        guard let audioData = try? Data(contentsOf: audioURL) else {
            print("❌ Could not read audio file")
            return nil
        }
        // Too small = silence
        guard audioData.count > 5000 else {
            print("🔇 Audio too short (\(audioData.count) bytes), skipping")
            return nil
        }

        let body: [String: Any] = [
            "contents": [[
                "role": "user",
                "parts": [
                    ["inline_data": ["mime_type": "audio/mp4", "data": audioData.base64EncodedString()]],
                    ["text": prompt]
                ]
            ]]
        ]
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        for model in models {
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            request.httpBody = httpBody

            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

                if status != 200 {
                    let msg = (json?["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
                    print("⚠️ [Transcribe] \(model) failed (\(status)): \(msg)")
                    continue
                }

                let parts = (((json?["candidates"] as? [[String: Any]])?.first?["content"]
                              as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
                let text = parts
                    .filter { ($0["thought"] as? Bool) != true }
                    .compactMap { $0["text"] as? String }
                    .joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                print("🎤 Transcribed (\(model)): \(text)")
                return text
            } catch {
                print("⚠️ [Transcribe] \(model) network error: \(error.localizedDescription)")
            }
        }
        return nil
    }
}
