//
//  AIAgent.swift
//  Jarvis
//
//  Created by Jaanu Megalathan on 2026-05-20.
//

import Foundation

/// AI provider family. Model choice and fallback order live in ModelManager (Gemini first).
enum AIAgent: String {
    case gemini = "Gemini"
    case claude = "Claude"
}
