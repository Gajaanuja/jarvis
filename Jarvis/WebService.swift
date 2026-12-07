//
//  WebService.swift
//  Jarvis
//
//  Web search + page reading, so Jarvis can research things on the internet
//  ("find IEEE security conferences whose deadlines haven't passed").
//

import Foundation

class WebService {
    private let session: URLSession
    private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// Gemini model used for Google-Search-grounded queries.
    private let searchModel = "gemini-2.5-flash"

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest  = 25
        config.timeoutIntervalForResource = 45
        session = URLSession(configuration: config)
    }

    // MARK: - Search

    /// Searches the web. Tries Gemini + Google Search grounding first (gives an up-to-date
    /// answer with sources); falls back to DuckDuckGo results if that fails.
    func search(_ query: String) async -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return "No search query given." }

        if let grounded = await groundedSearch(q) { return grounded }
        if let ddg = await duckDuckGo(q) { return ddg }
        return "Web search failed for “\(q)”. Check the internet connection and try again."
    }

    private func groundedSearch(_ query: String) async -> String? {
        let key = Config.geminiAPIKey
        guard !key.isEmpty, !key.hasPrefix("YOUR_"),
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(searchModel):generateContent")
        else { return nil }

        let today = Date().formatted(date: .complete, time: .omitted)
        let prompt = """
            Today is \(today). Search the web and answer factually: \(query)
            List every relevant item you find with its exact name, dates (deadlines, event dates) \
            and official website URL. Say clearly if a date is unknown. Do not invent anything.
            """

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "tools": [["google_search": [String: Any]()]]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let candidate = (json["candidates"] as? [[String: Any]])?.first
        else {
            print("⚠️ [Web] Grounded search failed, falling back to DuckDuckGo")
            return nil
        }

        let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let chunks = (candidate["groundingMetadata"] as? [String: Any])?["groundingChunks"] as? [[String: Any]] ?? []
        let sources = chunks.compactMap { chunk -> String? in
            guard let web = chunk["web"] as? [String: Any], let uri = web["uri"] as? String else { return nil }
            return "- \(web["title"] as? String ?? "source"): \(uri)"
        }
        print("🌐 [Web] Grounded search: \(query) (\(sources.count) sources)")
        return sources.isEmpty ? text : text + "\n\nSources:\n" + sources.prefix(10).joined(separator: "\n")
    }

    private func duckDuckGo(_ query: String) async -> String? {
        var comps = URLComponents(string: "https://html.duckduckgo.com/html/")!
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, _) = try? await session.data(for: req),
              let html = String(data: data, encoding: .utf8) else { return nil }

        let linkPattern = #"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#
        let snippetPattern = #"<a[^>]*class="result__snippet"[^>]*>(.*?)</a>"#
        let links = Self.matches(linkPattern, in: html)
        let snippets = Self.matches(snippetPattern, in: html)

        let results = links.prefix(8).enumerated().map { i, m -> String in
            let href = Self.unwrapDuckDuckGoLink(m[0])
            let title = Self.plainText(m[1])
            let snippet = i < snippets.count ? Self.plainText(snippets[i][0]) : ""
            return "\(i + 1). \(title)\n   \(href)\n   \(snippet)"
        }
        guard !results.isEmpty else { return nil }
        print("🌐 [Web] DuckDuckGo search: \(query) (\(results.count) results)")
        return "Search results for “\(query)” (open promising ones with fetch_webpage to check details):\n"
            + results.joined(separator: "\n")
    }

    // MARK: - Fetch page

    /// Downloads a page and returns its readable text (scripts, styles and tags removed).
    func fetchPage(_ urlString: String, maxChars: Int = 12_000) async -> String {
        var s = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return "Invalid URL: \(urlString)" }

        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,text/plain", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            return "Couldn't open \(s): \(error.localizedDescription)"
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<400).contains(status) else { return "Couldn't open \(s): HTTP \(status)" }

        let mime = response.mimeType ?? ""
        guard mime.isEmpty || mime.hasPrefix("text/") || mime.contains("xml") || mime.contains("json") else {
            return "\(s) is a \(mime) file, not a web page — can't read it."
        }
        let raw = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var text = mime.contains("html") || raw.contains("<html") ? Self.plainText(raw) : raw
        if text.count > maxChars { text = String(text.prefix(maxChars)) + "\n…(page truncated)" }
        print("🌐 [Web] Fetched \(s) (\(text.count) chars)")
        return "Content of \(s):\n\(text)"
    }

    // MARK: - HTML helpers

    static func plainText(_ html: String) -> String {
        var s = html
        for pattern in [#"(?is)<script.*?</script>"#, #"(?is)<style.*?</style>"#,
                        #"(?is)<noscript.*?</noscript>"#, #"(?is)<svg.*?</svg>"#, #"(?s)<!--.*?-->"#] {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"(?i)<(br|/p|/div|/li|/tr|/h[1-6])[^>]*>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
                        "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&ndash;": "–", "&mdash;": "—"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*\n\s*"#, with: "\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    /// DuckDuckGo wraps results as //duckduckgo.com/l/?uddg=<encoded real URL>.
    private static func unwrapDuckDuckGoLink(_ href: String) -> String {
        let decoded = href.replacingOccurrences(of: "&amp;", with: "&")
        let full = decoded.hasPrefix("//") ? "https:" + decoded : decoded
        if let comps = URLComponents(string: full),
           let real = comps.queryItems?.first(where: { $0.name == "uddg" })?.value {
            return real
        }
        return full
    }
}
