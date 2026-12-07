//
//  PermissionManager.swift
//  Jarvis
//
//  Jarvis's own permission layer for acting on the Mac. Before any tool touches files, apps,
//  settings, messages or the shell, Jarvis asks: Allow Once / Always Allow / Don't Allow.
//  "Always" is remembered per capability (and per exact command for the shell) and can be
//  revoked any time in Settings → Permissions.
//
//  This sits on top of macOS's own privacy prompts (TCC), which Jarvis can't bypass —
//  see SystemAccess below for those.
//

import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

// MARK: - Capabilities

enum MacCapability: String, CaseIterable, Codable, Identifiable {
    case readFiles, modifyFiles, controlApps, systemControl, systemInfo,
         screenshot, clipboard, messaging, network, shell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readFiles:     return "Read files"
        case .modifyFiles:   return "Change files"
        case .controlApps:   return "Open & quit apps"
        case .systemControl: return "System controls"
        case .systemInfo:    return "System information"
        case .screenshot:    return "Screenshots"
        case .clipboard:     return "Clipboard"
        case .messaging:     return "Send messages"
        case .network:       return "Scan network"
        case .shell:         return "Terminal commands"
        }
    }

    var explanation: String {
        switch self {
        case .readFiles:     return "List, search, open and read your files"
        case .modifyFiles:   return "Create, move, rename, write files and move them to the Trash"
        case .controlApps:   return "Open, switch to and quit applications"
        case .systemControl: return "Volume, dark mode, sleep and lock"
        case .systemInfo:    return "Battery, storage, memory and running apps"
        case .screenshot:    return "Capture your screen"
        case .clipboard:     return "Read and replace what you've copied"
        case .messaging:     return "Send email and WhatsApp messages for you"
        case .network:       return "See devices and open ports on your network"
        case .shell:         return "Run Terminal commands (asked per command)"
        }
    }

    var icon: String {
        switch self {
        case .readFiles:     return "doc.text.magnifyingglass"
        case .modifyFiles:   return "folder.badge.gearshape"
        case .controlApps:   return "app.badge"
        case .systemControl: return "slider.horizontal.3"
        case .systemInfo:    return "info.circle"
        case .screenshot:    return "camera.viewfinder"
        case .clipboard:     return "doc.on.clipboard"
        case .messaging:     return "paperplane"
        case .network:       return "network"
        case .shell:         return "terminal"
        }
    }

    /// Higher-risk capabilities get a warning colour in the prompt.
    var isSensitive: Bool { [.modifyFiles, .messaging, .shell, .network].contains(self) }
}

enum PermissionDecision {
    case allowOnce, allowAlways, deny
}

struct PermissionRequest: Identifiable {
    let id = UUID()
    let capability: MacCapability
    /// Human description of the exact action, e.g. "move “report.pdf” to the Trash".
    let detail: String
    /// For the shell, "Always" is remembered for this exact command only.
    let scope: String?
}

// MARK: - Manager

@MainActor
final class PermissionManager: ObservableObject {
    static let shared = PermissionManager()

    @Published private(set) var alwaysAllowed: Set<MacCapability> = []
    @Published private(set) var alwaysAllowedCommands: Set<String> = []
    @Published private(set) var pending: PermissionRequest?
    /// "Allow once" covers the rest of the current request (e.g. search, then open), not just one tool call.
    private var requestGrants: Set<MacCapability> = []

    /// The agent hooks this to speak / show the question.
    var onRequest: ((PermissionRequest) -> Void)?

    private var continuation: CheckedContinuation<PermissionDecision, Never>?
    private let capsKey = "jarvis.permissions.always"
    private let cmdsKey = "jarvis.permissions.shellCommands"
    private let timeout: Duration = .seconds(60)

    private init() {
        let caps = UserDefaults.standard.stringArray(forKey: capsKey) ?? []
        alwaysAllowed = Set(caps.compactMap(MacCapability.init(rawValue:)))
        alwaysAllowedCommands = Set(UserDefaults.standard.stringArray(forKey: cmdsKey) ?? [])
    }

    func isAlwaysAllowed(_ cap: MacCapability, scope: String? = nil) -> Bool {
        if cap == .shell {
            guard let scope else { return false }
            return alwaysAllowedCommands.contains(Self.normalize(scope))
        }
        return alwaysAllowed.contains(cap)
    }

    /// Returns true if the action may proceed. Asks the user when there is no standing "Always".
    func authorize(_ cap: MacCapability, detail: String, scope: String? = nil) async -> Bool {
        if isAlwaysAllowed(cap, scope: scope) { return true }
        if cap != .shell, requestGrants.contains(cap) { return true }   // shell: every command is asked
        guard pending == nil else { return false }          // one question at a time

        let request = PermissionRequest(capability: cap, detail: detail, scope: scope)
        let decision = await withCheckedContinuation { (cont: CheckedContinuation<PermissionDecision, Never>) in
            continuation = cont
            pending = request
            onRequest?(request)
            // No answer → treat as "Don't Allow".
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: self?.timeout ?? .seconds(60))
                if self?.pending?.id == request.id { self?.resolve(.deny) }
            }
        }

        switch decision {
        case .allowAlways:
            if cap == .shell, let scope { alwaysAllowedCommands.insert(Self.normalize(scope)) }
            else { alwaysAllowed.insert(cap) }
            save()
            return true
        case .allowOnce:
            requestGrants.insert(cap)
            return true
        case .deny:
            return false
        }
    }

    /// Called when a new user request starts: one-time grants from the previous request expire.
    func beginRequest() { requestGrants.removeAll() }

    /// Answer the pending question (from a button, typed text or voice).
    func resolve(_ decision: PermissionDecision) {
        guard let cont = continuation else { return }
        continuation = nil
        pending = nil
        cont.resume(returning: decision)
    }

    // MARK: Settings

    func setAlways(_ cap: MacCapability, _ on: Bool) {
        if on { alwaysAllowed.insert(cap) } else { alwaysAllowed.remove(cap) }
        if cap == .shell && !on { alwaysAllowedCommands.removeAll() }
        save()
    }

    func revokeCommand(_ cmd: String) {
        alwaysAllowedCommands.remove(cmd)
        save()
    }

    func revokeAll() {
        alwaysAllowed.removeAll()
        alwaysAllowedCommands.removeAll()
        save()
    }

    private func save() {
        UserDefaults.standard.set(alwaysAllowed.map(\.rawValue), forKey: capsKey)
        UserDefaults.standard.set(Array(alwaysAllowedCommands), forKey: cmdsKey)
    }

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Voice / text answers

    /// Understands spoken or typed answers like "always", "just once", "yes", "no, don't".
    static func parseAnswer(_ text: String) -> PermissionDecision? {
        let t = text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let words = Set(t.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
                         .filter { !$0.isEmpty })
        let hasWord   = { (list: [String]) in list.contains { words.contains($0) } }
        let hasPhrase = { (list: [String]) in list.contains { t.contains($0) } }

        // Order matters: "don't allow" contains "allow"; "not always" contains "always".
        if hasWord(["no", "nope", "don't", "dont", "deny", "never", "cancel", "stop", "reject", "decline", "not"])
            || hasPhrase(["do not", "not now"]) { return .deny }
        if hasWord(["always", "forever", "permanently"]) || hasPhrase(["every time", "from now on"]) { return .allowAlways }
        if hasWord(["once", "yes", "yeah", "yep", "sure", "ok", "okay", "allow", "proceed", "fine", "approve"])
            || hasPhrase(["this time", "one time", "go ahead", "do it"]) {
            return .allowOnce
        }
        return nil
    }
}

// MARK: - macOS system permissions (TCC)

/// macOS-level privacy permissions. Apps can't grant these to themselves — Jarvis can only
/// check them, trigger the system prompt where Apple allows it, and open the right Settings pane.
enum SystemAccess: String, CaseIterable, Identifiable {
    case accessibility, automation, fullDisk, screenRecording, microphone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility:   return "Accessibility"
        case .automation:      return "Automation"
        case .fullDisk:        return "Full Disk Access"
        case .screenRecording: return "Screen Recording"
        case .microphone:      return "Microphone"
        }
    }

    var why: String {
        switch self {
        case .accessibility:   return "Lock screen and keyboard shortcuts in other apps"
        case .automation:      return "Control Music, Spotify, Mail, System Events (asked per app)"
        case .fullDisk:        return "Read files outside your home folders (optional)"
        case .screenRecording: return "Screenshots that include app windows"
        case .microphone:      return "Hear your voice commands"
        }
    }

    /// nil = macOS doesn't let apps check this one.
    var isGranted: Bool? {
        switch self {
        case .accessibility:   return AXIsProcessTrusted()
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        case .microphone:      return AVCaptureDeviceStatus.microphoneAuthorized
        case .fullDisk:
            // Heuristic: TCC-protected file readable only with Full Disk Access.
            let probe = NSHomeDirectory() + "/Library/Safari/Bookmarks.plist"
            return FileManager.default.isReadableFile(atPath: probe)
        case .automation:      return nil
        }
    }

    private var settingsAnchor: String {
        switch self {
        case .accessibility:   return "Privacy_Accessibility"
        case .automation:      return "Privacy_Automation"
        case .fullDisk:        return "Privacy_AllFiles"
        case .screenRecording: return "Privacy_ScreenCapture"
        case .microphone:      return "Privacy_Microphone"
        }
    }

    /// Show Apple's own prompt where possible, otherwise open System Settings at the right pane.
    func request() {
        switch self {
        case .accessibility:
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if AXIsProcessTrustedWithOptions(opts) { return }
        case .screenRecording:
            if CGRequestScreenCaptureAccess() { return }
        default: break
        }
        openSettings()
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsAnchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

import AVFoundation
private enum AVCaptureDeviceStatus {
    static var microphoneAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
}
