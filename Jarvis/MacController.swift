//
//  MacController.swift
//  Jarvis
//
//  The things Jarvis can do on your Mac. Every function here is called only AFTER
//  PermissionManager has approved it (see JarvisAgent.permissionGate).
//  Deletions always go to the Trash — never permanently.
//

import Foundation
import AppKit
import PDFKit
import CoreGraphics

@MainActor
final class MacController {

    // MARK: - Tool declarations (shared by Gemini & Claude)

    static let tools: [[String: Any]] = [
        tool("list_files", "List what's inside a folder on the Mac. Use for 'what's on my desktop', 'show my downloads'.",
             ["path": str("Folder path. ~ and names like Desktop, Documents, Downloads are fine.")], required: ["path"]),
        tool("search_files", "Find files AND folders on the Mac by name (forgiving case and spacing), falling back to Spotlight content search. Results marked [folder] are folders.",
             ["query": str("Just the name or keywords, e.g. 'cybersecurity lectures' (no words like 'folder' or 'file')"), "folder": str("Optional folder to search in")], required: ["query"]),
        tool("read_file", "Read the text of a file (txt, md, code, pdf, docx, rtf) so you can summarise or answer questions about it.",
             ["path": str("File path")], required: ["path"]),
        tool("open_path", "Open a file or folder in its default app or in a specific app (e.g. open a project folder in Android Studio, Xcode or VS Code), or reveal it in Finder.",
             ["path": str("File or folder path"),
              "app": str("Optional app to open it with, e.g. Android Studio, Xcode, Visual Studio Code. Use 'Terminal' to open a Terminal window in a folder."),
              "reveal": ["type": "boolean", "description": "true = show in Finder instead of opening"]], required: ["path"]),
        tool("find_projects", "Find coding projects on the Mac: Android Studio (Gradle) and Xcode projects, recent ones first. Call this when the user asks to open a project by name and you don't know its path, then call open_path with the app.",
             ["ide": str("android, xcode, or any (default any)"), "name": str("Optional part of the project name to filter by")], required: []),
        tool("create_folder", "Create a new folder.", ["path": str("Folder path to create")], required: ["path"]),
        tool("move_file", "Move or rename a file or folder.",
             ["source": str("Current path"), "destination": str("New path or destination folder")], required: ["source", "destination"]),
        tool("copy_file", "Copy a file or folder.",
             ["source": str("Path to copy"), "destination": str("Destination path or folder")], required: ["source", "destination"]),
        tool("move_to_trash", "Move a file or folder to the Trash (recoverable).", ["path": str("Path to trash")], required: ["path"]),
        tool("quit_app", "Quit a running application.", ["appName": str("App name, e.g. Safari")], required: ["appName"]),
        tool("list_running_apps", "List the apps that are currently open.", [:], required: []),
        tool("set_volume", "Set the Mac's output volume or mute/unmute it.",
             ["level": ["type": "number", "description": "0-100. Omit when only muting."], "muted": ["type": "boolean", "description": "true to mute, false to unmute"]], required: []),
        tool("set_dark_mode", "Turn macOS dark mode on or off.", ["enabled": ["type": "boolean"]], required: ["enabled"]),
        tool("lock_or_sleep", "Lock the screen, turn the display off, or put the Mac to sleep.",
             ["action": str("lock, display_off, or sleep")], required: ["action"]),
        tool("take_screenshot", "Take a screenshot of the whole screen and save it to the Desktop.", [:], required: []),
        tool("get_system_info", "Get battery level, free storage, memory, macOS version and uptime.", [:], required: []),
        tool("read_clipboard", "Read the text currently on the clipboard.", [:], required: []),
        tool("write_clipboard", "Put text on the clipboard.", ["text": str("Text to copy")], required: ["text"]),
        tool("run_shell_command", "Run a zsh command in Terminal and return its output. Only for things no other tool can do. Prefer safe, read-only commands. Never use rm -rf, sudo, or commands that download and run code.",
             ["command": str("The exact command to run")], required: ["command"])
    ]

    private static func tool(_ name: String, _ desc: String, _ props: [String: Any], required: [String]) -> [String: Any] {
        ["name": name, "description": desc,
         "parameters": ["type": "object", "properties": props, "required": required]]
    }
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }

    static let toolNames: Set<String> = Set(tools.compactMap { $0["name"] as? String })

    // MARK: - Permission mapping

    /// Which capability a tool needs and how to describe the exact action to the user.
    static func gate(for name: String, args: [String: Any]) -> (MacCapability, String, String?)? {
        let s = { (k: String) in args[k] as? String ?? "" }
        let p = { (k: String) in displayPath(s(k)) }
        switch name {
        case "list_files":        return (.readFiles, "look inside \(p("path"))", nil)
        case "search_files":      return (.readFiles, "search your files for “\(s("query"))”", nil)
        case "read_file":         return (.readFiles, "read \(p("path"))", nil)
        case "open_path":
            let app = s("app")
            return (.readFiles, app.isEmpty ? "open \(p("path"))" : "open \(p("path")) in \(app)", nil)
        case "find_projects":     return (.readFiles, "look for your \(s("ide") == "xcode" ? "Xcode" : s("ide") == "android" ? "Android Studio" : "coding") projects", nil)
        case "create_folder":     return (.modifyFiles, "create the folder \(p("path"))", nil)
        case "move_file":         return (.modifyFiles, "move \(p("source")) to \(p("destination"))", nil)
        case "copy_file":         return (.modifyFiles, "copy \(p("source")) to \(p("destination"))", nil)
        case "move_to_trash":     return (.modifyFiles, "move \(p("path")) to the Trash", nil)
        case "write_document":    return (.modifyFiles, "save a document named “\(s("filename"))” to your Desktop", nil)
        case "open_app":          return (.controlApps, "open \(s("appName"))", nil)
        case "quit_app":          return (.controlApps, "quit \(s("appName"))", nil)
        case "list_running_apps": return (.systemInfo, "see which apps are open", nil)
        case "get_system_info":   return (.systemInfo, "check your battery, storage and memory", nil)
        case "set_volume":        return (.systemControl, "change the volume", nil)
        case "set_dark_mode":     return (.systemControl, "turn dark mode \((args["enabled"] as? Bool ?? true) ? "on" : "off")", nil)
        case "lock_or_sleep":     return (.systemControl, s("action") == "sleep" ? "put your Mac to sleep" : s("action") == "display_off" ? "turn off the display" : "lock your screen", nil)
        case "take_screenshot":   return (.screenshot, "take a screenshot", nil)
        case "read_clipboard":    return (.clipboard, "read your clipboard", nil)
        case "write_clipboard":   return (.clipboard, "replace your clipboard contents", nil)
        case "send_email":        return (.messaging, "email \(s("to")) — subject “\(s("subject"))”: \(s("body").prefix(140))", nil)
        case "send_whatsapp":     return (.messaging, "WhatsApp \(s("contact")): “\(s("message").prefix(140))”", nil)
        case "scan_network":      return (.network, "scan your network (\(s("action")))", nil)
        case "run_shell_command": return (.shell, "run this command: \(s("command"))", s("command"))
        default:                  return nil   // weather, news, music, reminders, memory, lessons
        }
    }

    // MARK: - Dispatch

    func execute(name: String, args: [String: Any]) async -> String {
        let s = { (k: String) in args[k] as? String ?? "" }
        switch name {
        case "list_files":        return listFiles(s("path"))
        case "search_files":      return await searchFiles(s("query"), folder: s("folder"))
        case "read_file":         return readFile(s("path"))
        case "open_path":         return openPath(s("path"), app: s("app"), reveal: args["reveal"] as? Bool ?? false)
        case "find_projects":     return await findProjects(ide: s("ide"), name: s("name"))
        case "create_folder":     return createFolder(s("path"))
        case "move_file":         return move(s("source"), to: s("destination"), copy: false)
        case "copy_file":         return move(s("source"), to: s("destination"), copy: true)
        case "move_to_trash":     return trash(s("path"))
        case "quit_app":          return quitApp(s("appName"))
        case "list_running_apps": return runningApps()
        case "set_volume":        return setVolume(level: (args["level"] as? NSNumber)?.intValue, muted: args["muted"] as? Bool)
        case "set_dark_mode":     return setDarkMode(args["enabled"] as? Bool ?? true)
        case "lock_or_sleep":     return await lockOrSleep(s("action"))
        case "take_screenshot":   return await screenshot()
        case "get_system_info":   return await systemInfo()
        case "read_clipboard":    return NSPasteboard.general.string(forType: .string).map { "Clipboard: \($0.prefix(4000))" } ?? "The clipboard has no text."
        case "write_clipboard":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s("text"), forType: .string)
            return "Copied to clipboard."
        case "run_shell_command": return await runShell(s("command"))
        default:                  return "Unknown Mac tool \(name)"
        }
    }

    // MARK: - Paths

    private static let home = FileManager.default.homeDirectoryForCurrentUser

    /// Accepts "/abs", "~/x", "Desktop/x", "downloads" and plain names (relative to home).
    static func resolve(_ raw: String) -> URL {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        if p.isEmpty { return home }
        if p.hasPrefix("~") { p = (p as NSString).expandingTildeInPath }
        if p.hasPrefix("/") { return URL(fileURLWithPath: p).standardizedFileURL }

        let known = ["desktop": "Desktop", "documents": "Documents", "downloads": "Downloads",
                     "pictures": "Pictures", "music": "Music", "movies": "Movies", "home": ""]
        let parts = p.split(separator: "/", maxSplits: 1).map(String.init)
        if let first = parts.first, let mapped = known[first.lowercased()] {
            var url = home.appendingPathComponent(mapped)
            if parts.count > 1 { url.appendPathComponent(parts[1]) }
            return url.standardizedFileURL
        }
        return home.appendingPathComponent(p).standardizedFileURL
    }

    static func displayPath(_ raw: String) -> String {
        let path = resolve(raw).path
        let homePath = home.path
        let pretty = path.hasPrefix(homePath) ? "~" + path.dropFirst(homePath.count) : path
        return "“\(pretty)”"
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: - Files

    private func listFiles(_ raw: String) -> String {
        let url = Self.resolve(raw)
        do {
            let items = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles])
            if items.isEmpty { return "\(Self.displayPath(raw)) is empty." }
            let sorted = items.sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
            let lines = sorted.prefix(60).map { item -> String in
                let v = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if v?.isDirectory == true { return "📁 \(item.lastPathComponent)/" }
                let size = ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
                return "\(item.lastPathComponent) (\(size))"
            }
            let more = items.count > 60 ? "\n…and \(items.count - 60) more" : ""
            return "\(items.count) items in \(Self.displayPath(raw)), newest first:\n" + lines.joined(separator: "\n") + more
        } catch {
            return permissionAware(error, action: "read", path: raw)
        }
    }

    private func searchFiles(_ rawQuery: String, folder: String) async -> String {
        let query = Self.cleanQuery(rawQuery)
        guard !query.isEmpty else { return "What should I search for?" }
        let scope = folder.isEmpty ? nil : Self.resolve(folder)
        let homePath = Self.home.path
        let pretty = { (p: String) in p.hasPrefix(homePath) ? "~" + p.dropFirst(homePath.count) : p }
        let isDir = { (p: String) -> Bool in
            var d: ObjCBool = false
            return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
        }

        // 1. Walk the usual folders directly. Works even when Spotlight is off, still indexing,
        //    or hides results from this app; also forgives case, spaces, "_" and "-".
        var hits = Self.walkForName(query, roots: scope.map { [$0] } ?? Self.searchRoots)

        // 2. Spotlight by name (whole disk).
        if hits.isEmpty {
            var args: [String] = []
            if let scope { args += ["-onlyin", scope.path] }
            hits = Self.spotlightLines(await Self.run("/usr/bin/mdfind", args + ["-name", query], timeout: 10, stderr: false).output)
        }
        // 3. Spotlight by contents.
        var byContent = false
        if hits.isEmpty {
            var args: [String] = []
            if let scope { args += ["-onlyin", scope.path] }
            hits = Self.spotlightLines(await Self.run("/usr/bin/mdfind", args + [query], timeout: 10, stderr: false).output)
            byContent = !hits.isEmpty
        }

        if hits.isEmpty { return "No files or folders found matching “\(query)”." }
        // Folders first, then shorter paths (closer to home = more likely what was meant).
        hits.sort { (isDir($0) ? 0 : 1, $0.count) < (isDir($1) ? 0 : 1, $1.count) }
        let shown = hits.prefix(20).map { (isDir($0) ? "[folder] " : "") + pretty($0) }
        return "Found \(hits.count) result\(hits.count == 1 ? "" : "s")\(byContent ? " (matching file contents)" : ""):\n"
            + shown.joined(separator: "\n")
    }

    /// Drops filler the model or user tends to include: "the cybersecurity lectures folder" → "cybersecurity lectures".
    static func cleanQuery(_ q: String) -> String {
        let filler: Set<String> = ["the", "my", "a", "folder", "folders", "file", "files", "directory", "dir"]
        let words = q.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”")))
            .split(separator: " ").map(String.init)
        let kept = words.filter { !filler.contains($0.lowercased()) }
        return (kept.isEmpty ? words : kept).joined(separator: " ")
    }

    private static var searchRoots: [URL] {
        ["Desktop", "Documents", "Downloads", "Library/Mobile Documents/com~apple~CloudDocs",
         "Pictures", "Music", "Movies", "AndroidStudioProjects", "Developer", "Projects"]
            .map { home.appendingPathComponent($0) } + [home]
    }

    /// Case/space-insensitive filename match; every word of the query must appear in the name.
    static func walkForName(_ query: String, roots: [URL], maxDepth: Int = 5, budget: Int = 40_000) -> [String] {
        let norm = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let tokens = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { norm(String($0)) }.filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        let fm = FileManager.default
        var seen = Set<String>(), results: [String] = [], visited = 0

        for root in roots {
            let isHome = root.standardizedFileURL.path == home.standardizedFileURL.path
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in e {
                visited += 1
                if visited > budget { break }
                if isHome {                                   // home itself: top level only (subfolders walked above)
                    e.skipDescendants()
                } else if e.level >= maxDepth || Self.skipDirs.contains(url.lastPathComponent) {
                    e.skipDescendants()
                }
                let name = norm(url.lastPathComponent)
                if tokens.allSatisfy({ name.contains($0) }), seen.insert(url.path).inserted {
                    results.append(url.path)
                }
            }
            if !results.isEmpty { break }   // roots are in likelihood order: Desktop first
        }
        return results
    }

    /// Big generated folders that never hold what the user means.
    private static let skipDirs: Set<String> = ["Library", "node_modules", "build", "Build", "DerivedData",
                                                "Pods", "gradle", "intermediates", "venv", "__pycache__", "target", "dist"]

    private static func spotlightLines(_ out: String) -> [String] {
        out.split(separator: "\n").map(String.init)
            .filter { $0.hasPrefix("/") && !$0.contains("/Library/") && !$0.contains("/.") }
    }

    private func readFile(_ raw: String) -> String {
        let url = Self.resolve(raw)
        guard exists(url) else { return "There's no file at \(Self.displayPath(raw))." }
        let limit = 12_000
        var text: String?
        switch url.pathExtension.lowercased() {
        case "pdf":
            text = PDFDocument(url: url)?.string
        case "docx", "doc", "rtf", "rtfd", "odt", "html":
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        default:
            if let data = try? Data(contentsOf: url) {
                if data.count > 5_000_000 { return "That file is too large to read (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)))." }
                text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            }
        }
        guard let text, !text.isEmpty else { return "I can't read text from \(Self.displayPath(raw)) — it may be an image or binary file." }
        let clipped = text.count > limit ? String(text.prefix(limit)) + "\n…(truncated)" : text
        return "Contents of \(Self.displayPath(raw)):\n\(clipped)"
    }

    private func openPath(_ raw: String, app: String, reveal: Bool) -> String {
        let url = Self.resolve(raw)
        guard exists(url) else { return "There's no file or folder at \(Self.displayPath(raw))." }
        if !app.isEmpty {
            guard let appURL = Self.findApp(app) else { return "I couldn't find \(app) on this Mac." }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config, completionHandler: nil)
            return "Opening \(Self.displayPath(raw)) in \(appURL.deletingPathExtension().lastPathComponent)."
        }
        if reveal {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return "Showing \(Self.displayPath(raw)) in Finder."
        }
        return NSWorkspace.shared.open(url) ? "Opened \(Self.displayPath(raw))." : "Couldn't open \(Self.displayPath(raw))."
    }

    // MARK: - Apps & projects

    private static let knownApps: [String: String] = [
        "android studio": "com.google.android.studio",
        "android":        "com.google.android.studio",
        "xcode":          "com.apple.dt.Xcode",
        "vs code":        "com.microsoft.VSCode",
        "vscode":         "com.microsoft.VSCode",
        "visual studio code": "com.microsoft.VSCode",
        "cursor":         "com.todesktop.230313mzl4w4u92",
        "intellij":       "com.jetbrains.intellij",
        "intellij idea":  "com.jetbrains.intellij",
        "sublime text":   "com.sublimetext.4",
        "finder":         "com.apple.finder",
        "terminal":       "com.apple.Terminal",
        "iterm":          "com.googlecode.iterm2",
        "iterm2":         "com.googlecode.iterm2",
        "warp":           "dev.warp.Warp-Stable"
    ]

    /// Finds an installed app by friendly name, bundle id, or Spotlight display name.
    static func findApp(_ name: String) -> URL? {
        let key = name.lowercased().replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces)
        if let id = knownApps[key], let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return url }
        let fm = FileManager.default
        for dir in ["/Applications", home.appendingPathComponent("Applications").path, "/System/Applications"] {
            if let items = try? fm.contentsOfDirectory(atPath: dir),
               let match = items.first(where: { $0.lowercased() == key + ".app" })
                        ?? items.first(where: { $0.lowercased().hasPrefix(key) && $0.hasSuffix(".app") }) {
                return URL(fileURLWithPath: dir).appendingPathComponent(match)
            }
        }
        return nil
    }

    private struct Project { let name: String; let url: URL; let kind: String; let recent: Bool }

    private func findProjects(ide: String, name: String) async -> String {
        let want = ide.lowercased()
        let wantAndroid = want.isEmpty || want == "any" || want.contains("android") || want.contains("gradle")
        let wantXcode   = want.isEmpty || want == "any" || want.contains("xcode") || want.contains("ios")
        var found: [Project] = []
        let fm = FileManager.default

        if wantAndroid {
            // 1. Android Studio's own recent-projects list (every installed version)
            let support = Self.home.appendingPathComponent("Library/Application Support/Google")
            let versions = ((try? fm.contentsOfDirectory(atPath: support.path)) ?? [])
                .filter { $0.hasPrefix("AndroidStudio") }.sorted(by: >)
            for v in versions {
                let xml = support.appendingPathComponent("\(v)/options/recentProjects.xml")
                guard let text = try? String(contentsOf: xml, encoding: .utf8) else { continue }
                let regex = try? NSRegularExpression(pattern: #"entry key="([^"]+)""#)
                let range = NSRange(text.startIndex..., in: text)
                for m in regex?.matches(in: text, range: range) ?? [] {
                    guard let r = Range(m.range(at: 1), in: text) else { continue }
                    let path = String(text[r]).replacingOccurrences(of: "$USER_HOME$", with: Self.home.path)
                    let url = URL(fileURLWithPath: path)
                    if fm.fileExists(atPath: url.path) {
                        found.append(Project(name: url.lastPathComponent, url: url, kind: "Android Studio", recent: true))
                    }
                }
            }
            // 2. Default projects folder + Spotlight for Gradle settings files
            let defaultDir = Self.home.appendingPathComponent("AndroidStudioProjects")
            for item in (try? fm.contentsOfDirectory(at: defaultDir, includingPropertiesForKeys: nil)) ?? [] where Self.isGradleProject(item) {
                found.append(Project(name: item.lastPathComponent, url: item, kind: "Android Studio", recent: false))
            }
            let gradle = await Self.run("/usr/bin/mdfind",
                ["-onlyin", Self.home.path, "kMDItemFSName == 'settings.gradle' || kMDItemFSName == 'settings.gradle.kts'"], timeout: 10).output
            for line in gradle.split(separator: "\n") {
                let dir = URL(fileURLWithPath: String(line)).deletingLastPathComponent()
                if dir.path.contains("/Library/") || dir.path.contains("/.") || dir.path.contains("/node_modules/") { continue }
                found.append(Project(name: dir.lastPathComponent, url: dir, kind: "Android Studio", recent: false))
            }
        }

        if wantXcode {
            let xc = await Self.run("/usr/bin/mdfind",
                ["-onlyin", Self.home.path, "kMDItemFSName == '*.xcodeproj' || kMDItemFSName == '*.xcworkspace'"], timeout: 10).output
            for line in xc.split(separator: "\n") {
                let url = URL(fileURLWithPath: String(line))
                if url.path.contains("/Library/") || url.path.contains("/.") || url.path.contains("/Pods/")
                    || url.path.contains(".xcodeproj/") || url.lastPathComponent == "project.xcworkspace" { continue }
                found.append(Project(name: url.deletingPathExtension().lastPathComponent, url: url, kind: "Xcode", recent: false))
            }
        }

        // De-duplicate (by path), filter by name, recent first
        var seen = Set<String>()
        var projects = found.filter { seen.insert($0.url.standardizedFileURL.path).inserted }
        if !name.isEmpty {
            let q = name.lowercased().replacingOccurrences(of: " ", with: "")
            projects = projects.filter { $0.name.lowercased().replacingOccurrences(of: " ", with: "").contains(q) }
        }
        projects.sort { ($0.recent ? 0 : 1, $0.name.lowercased()) < ($1.recent ? 0 : 1, $1.name.lowercased()) }

        if projects.isEmpty {
            return name.isEmpty ? "I didn't find any projects." : "I didn't find a project matching “\(name)”."
        }
        let homePath = Self.home.path
        let lines = projects.prefix(25).map { p -> String in
            let path = p.url.path.hasPrefix(homePath) ? "~" + p.url.path.dropFirst(homePath.count) : p.url.path
            return "\(p.name) — \(p.kind)\(p.recent ? " (recent)" : "") — \(path)"
        }
        return "Found \(projects.count) project\(projects.count == 1 ? "" : "s"):\n" + lines.joined(separator: "\n")
    }

    private static func isGradleProject(_ dir: URL) -> Bool {
        let fm = FileManager.default
        return ["settings.gradle", "settings.gradle.kts", "build.gradle", "build.gradle.kts"]
            .contains { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
    }

    private func createFolder(_ raw: String) -> String {
        let url = Self.resolve(raw)
        if exists(url) { return "\(Self.displayPath(raw)) already exists." }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return "Created \(Self.displayPath(raw))."
        } catch { return permissionAware(error, action: "create", path: raw) }
    }

    private func move(_ src: String, to dst: String, copy: Bool) -> String {
        let from = Self.resolve(src)
        guard exists(from) else { return "There's nothing at \(Self.displayPath(src))." }
        var to = Self.resolve(dst)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: to.path, isDirectory: &isDir), isDir.boolValue {
            to.appendPathComponent(from.lastPathComponent)          // destination is a folder
        }
        if exists(to) { return "Something already exists at \(Self.displayPath(to.path)) — I won't overwrite it." }
        do {
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if copy { try FileManager.default.copyItem(at: from, to: to) }
            else    { try FileManager.default.moveItem(at: from, to: to) }
            return "\(copy ? "Copied" : "Moved") \(Self.displayPath(src)) to \(Self.displayPath(to.path))."
        } catch { return permissionAware(error, action: copy ? "copy" : "move", path: src) }
    }

    private func trash(_ raw: String) -> String {
        let url = Self.resolve(raw)
        guard exists(url) else { return "There's nothing at \(Self.displayPath(raw))." }
        // Refuse obviously destructive targets.
        let blocked = [Self.home.path, "/", "/System", "/Applications", "/Users", "/Library"]
            + ["Desktop", "Documents", "Downloads", "Library"].map { Self.home.appendingPathComponent($0).path }
        if blocked.contains(url.path) { return "I won't trash \(Self.displayPath(raw)) — that's a system or home folder." }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return "Moved \(Self.displayPath(raw)) to the Trash. You can restore it from there."
        } catch { return permissionAware(error, action: "trash", path: raw) }
    }

    private func permissionAware(_ error: Error, action: String, path: String) -> String {
        let ns = error as NSError
        if ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError || ns.code == 257 || ns.code == 513 {
            return "macOS blocked me from \(action == "read" ? "reading" : "changing") \(Self.displayPath(path)). Click Allow if macOS asks, or give Jarvis access in System Settings → Privacy & Security → Files and Folders (or Full Disk Access)."
        }
        return "Couldn't \(action) \(Self.displayPath(path)): \(error.localizedDescription)"
    }

    // MARK: - Apps

    private func quitApp(_ name: String) -> String {
        let lower = name.lowercased()
        let matches = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && ($0.localizedName?.lowercased() == lower || $0.localizedName?.lowercased().contains(lower) == true)
        }
        guard !matches.isEmpty else { return "\(name) isn't running." }
        if matches.contains(where: { $0.bundleIdentifier == Bundle.main.bundleIdentifier }) { return "I can't quit myself that way — use the Quit button." }
        matches.forEach { $0.terminate() }
        return "Asked \(matches.compactMap(\.localizedName).joined(separator: ", ")) to quit. Unsaved work will prompt first."
    }

    private func runningApps() -> String {
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
            .sorted()
        return "Open apps (\(names.count)): " + names.joined(separator: ", ")
    }

    // MARK: - System controls

    private func setVolume(level: Int?, muted: Bool?) -> String {
        var parts: [String] = []
        if let level {
            let v = max(0, min(100, level))
            parts.append(Self.appleScript("set volume output volume \(v)") == nil ? "Volume set to \(v)%" : "Couldn't change the volume")
        }
        if let muted {
            parts.append(Self.appleScript("set volume output muted \(muted)") == nil ? (muted ? "Muted" : "Unmuted") : "Couldn't change mute")
        }
        return parts.isEmpty ? "Tell me a volume level or whether to mute." : parts.joined(separator: ". ") + "."
    }

    private func setDarkMode(_ on: Bool) -> String {
        let err = Self.appleScript("""
            tell application "System Events" to tell appearance preferences to set dark mode to \(on)
            """)
        if let err { return automationHint(err, app: "System Events") }
        return "Dark mode is \(on ? "on" : "off")."
    }

    private func lockOrSleep(_ action: String) async -> String {
        switch action.lowercased() {
        case "sleep":
            _ = await Self.run("/usr/bin/pmset", ["sleepnow"], timeout: 5)
            return "Putting your Mac to sleep."
        case "display_off":
            _ = await Self.run("/usr/bin/pmset", ["displaysleepnow"], timeout: 5)
            return "Display off."
        default:
            // ⌃⌘Q = Lock Screen. Needs Accessibility permission.
            if !AXIsProcessTrusted() {
                SystemAccess.accessibility.request()
                return "To lock the screen I need Accessibility access. I've opened the prompt — turn Jarvis on, then ask me again."
            }
            let err = Self.appleScript("""
                tell application "System Events" to keystroke "q" using {control down, command down}
                """)
            return err.map { automationHint($0, app: "System Events") } ?? "Locking your screen."
        }
    }

    private func screenshot() async -> String {
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            return "macOS needs you to allow Screen Recording for Jarvis first. I've asked — turn Jarvis on in System Settings → Privacy & Security → Screen Recording, then ask again."
        }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: ".")
        let url = Self.home.appendingPathComponent("Desktop/Jarvis Screenshot \(stamp).png")
        let result = await Self.run("/usr/sbin/screencapture", ["-x", url.path], timeout: 10)
        return result.status == 0 ? "Screenshot saved to your Desktop as “\(url.lastPathComponent)”." : "Screenshot failed."
    }

    private func systemInfo() async -> String {
        var lines: [String] = []
        let pi = ProcessInfo.processInfo
        lines.append("macOS \(pi.operatingSystemVersionString)")

        let batt = await Self.run("/usr/bin/pmset", ["-g", "batt"], timeout: 5).output
        if let line = batt.split(separator: "\n").first(where: { $0.contains("%") }) {
            let cleaned = line.components(separatedBy: "\t").last ?? String(line)
            lines.append("Battery: \(cleaned.trimmingCharacters(in: .whitespaces))")
        }
        if let v = try? Self.home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
           let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity {
            lines.append("Storage: \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))")
        }
        lines.append("Memory: \(ByteCountFormatter.string(fromByteCount: Int64(pi.physicalMemory), countStyle: .memory)) installed")
        let up = Int(pi.systemUptime)
        lines.append("Uptime: \(up / 86400)d \((up % 86400) / 3600)h \((up % 3600) / 60)m")
        lines.append("Processor cores: \(pi.activeProcessorCount)")
        return lines.joined(separator: "\n")
    }

    // MARK: - Shell

    private func runShell(_ command: String) async -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "No command given." }
        // Hard stops even if the user clicked Allow — these can't be undone.
        let forbidden = [#"\brm\s+-[a-z]*r[a-z]*f"#, #"\brm\s+-[a-z]*f[a-z]*r"#, #"\bsudo\b"#, #"\bmkfs\b"#, #"\bdiskutil\s+erase"#,
                         #"curl[^|]*\|\s*(ba|z)?sh"#, #":\(\)\s*\{"#, #"\bdd\s+if="#]
        if forbidden.contains(where: { trimmed.range(of: $0, options: .regularExpression) != nil }) {
            return "I won't run that command — it could permanently damage your Mac. Run it yourself in Terminal if you're sure."
        }
        let r = await Self.run("/bin/zsh", ["-l", "-c", trimmed], timeout: 30, cwd: Self.home)
        var out = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.count > 4000 { out = String(out.prefix(4000)) + "\n…(output truncated)" }
        if r.timedOut { return "The command took longer than 30 seconds, so I stopped it.\n\(out)" }
        return "Exit code \(r.status).\n\(out.isEmpty ? "(no output)" : out)"
    }

    // MARK: - Helpers

    struct ProcessResult { let status: Int32; let output: String; let timedOut: Bool }

    /// Runs a process off the main thread with a timeout. stdout + stderr combined unless `stderr` is false
    /// (tools like mdfind print log noise on stderr that must not be mistaken for results).
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval, cwd: URL? = nil,
                    stderr: Bool = true) async -> ProcessResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                if let cwd { p.currentDirectoryURL = cwd }
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = stderr ? pipe : FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice

                var data = Data()
                let lock = NSLock()
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let chunk = h.availableData
                    lock.lock(); if data.count < 200_000 { data.append(chunk) }; lock.unlock()
                }
                do { try p.run() } catch {
                    cont.resume(returning: ProcessResult(status: -1, output: error.localizedDescription, timedOut: false))
                    return
                }
                let deadline = Date().addingTimeInterval(timeout)
                while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
                let timedOut = p.isRunning
                if timedOut { p.terminate() }
                p.waitUntilExit()
                pipe.fileHandleForReading.readabilityHandler = nil
                let rest = pipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock(); data.append(rest); lock.unlock()
                cont.resume(returning: ProcessResult(status: p.terminationStatus,
                                                     output: String(decoding: data, as: UTF8.self),
                                                     timedOut: timedOut))
            }
        }
    }

    /// Returns nil on success, or the AppleScript error.
    @discardableResult
    static func appleScript(_ source: String) -> NSDictionary? {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { print("AppleScript error: \(error)") }
        return error
    }

    private func automationHint(_ err: NSDictionary, app: String) -> String {
        let code = err[NSAppleScript.errorNumber] as? Int ?? 0
        if code == -1743 || code == -1744 {
            SystemAccess.automation.openSettings()
            return "macOS blocked Jarvis from controlling \(app). I've opened System Settings → Privacy & Security → Automation — turn on \(app) under Jarvis, then ask again."
        }
        if code == -1719 || code == -25211 {
            SystemAccess.accessibility.request()
            return "Jarvis needs Accessibility access for that. I've opened the prompt — turn Jarvis on, then ask again."
        }
        return "That didn't work: \(err[NSAppleScript.errorMessage] as? String ?? "unknown error")"
    }
}
