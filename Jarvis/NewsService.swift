//
//  NewsService.swift
//  Jarvis
//
//  Created by Jaanu Megalathan on 2026-06-01.
//


//
//  NewsService.swift
//  Jarvis
//

import Foundation

class NewsService {
    private let apiKey = Config.newsAPIKey

    func fetchHeadlines(category: String = "general",
                        country: String = "us",
                        count: Int = 5) async -> [String] {
        let url = URL(string:
            "https://newsapi.org/v2/top-headlines"
            + "?country=\(country)"
            + "&category=\(category)"
            + "&pageSize=\(count)"
            + "&apiKey=\(apiKey)"
        )!

        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let json     = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let articles = json["articles"] as? [[String: Any]] else {
            return ["Could not fetch news right now"]
        }

        return articles.compactMap { $0["title"] as? String }
            .filter { !$0.contains("[Removed]") }
            .prefix(count)
            .map { $0 }
    }
}