//
//  ContentView.swift
//  Jarvis
//

import SwiftUI
import AppKit

private enum Theme {
    static let background = Color(red: 0.02, green: 0.05, blue: 0.08)
    static let accent     = Color(red: 0, green: 0.78, blue: 1)        // ~10:1 contrast on background
    static let claude     = Color(red: 1, green: 0.62, blue: 0.25)
    static let danger     = Color(red: 1, green: 0.42, blue: 0.5)
    static let text       = Color.white.opacity(0.92)
    static let secondary  = Color.white.opacity(0.72)                  // still ≥ 4.5:1
}

struct ContentView: View {
    @EnvironmentObject var agent: JarvisAgent
    @EnvironmentObject var speech: SpeechRecognizer
    @EnvironmentObject var permissions: PermissionManager
    @ObservedObject private var timerManager = TimerManager.shared
    @State private var showSettings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var typed = ""
    @FocusState private var inputFocused: Bool

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            VStack(spacing: 0) {
                headerView
                if let problem = speech.permissionProblem { banner(problem) }
                if showSettings {
                    PermissionsSettingsView(close: { showSettings = false })
                } else {
                    orbView
                    if !timerManager.timers.isEmpty { timersStrip }
                    chatView
                    if let request = permissions.pending {
                        permissionCard(request)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    inputBar
                }
                footerView
            }
        }
        .frame(width: 360, height: 560)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: permissions.pending?.id)
        .onChange(of: permissions.pending?.id) { _, id in
            if id != nil { showSettings = false }   // a question always comes to the front
        }
        .onChange(of: speech.state) { _, newState in
            // Tell VoiceOver users when the mic opens/closes (they can't see the animation).
            switch newState {
            case .recording:    announce("Listening")
            case .transcribing: announce("Processing")
            default: break
            }
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 8) {
            Text("J.A.R.V.I.S")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundColor(Theme.accent)
                .tracking(3)
                .accessibilityLabel("Jarvis")
                .accessibilityAddTraits(.isHeader)

            Spacer()

            // Which model answered last
            HStack(spacing: 5) {
                Circle().fill(agentColor).frame(width: 6, height: 6)
                Text(agent.activeModelTitle.uppercased())
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(agentColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(agentColor.opacity(0.1), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Model: \(agent.activeModelTitle)")

            iconToggle(
                isOn: agent.speechEnabled,
                on: "speaker.wave.2.fill", off: "speaker.slash.fill",
                label: agent.speechEnabled ? "Spoken replies on" : "Spoken replies off",
                hint: "Turns Jarvis's voice on or off"
            ) { agent.speechEnabled.toggle() }

            iconToggle(
                isOn: speech.wakeWordEnabled,
                on: "ear.fill", off: "ear.trianglebadge.exclamationmark",
                label: speech.wakeWordEnabled ? "Wake word on" : "Wake word off",
                hint: "When on, saying Jarvis starts listening"
            ) { speech.wakeWordEnabled.toggle() }

            iconToggle(
                isOn: showSettings,
                on: "lock.shield.fill", off: "lock.shield",
                label: showSettings ? "Close permissions" : "Permissions",
                hint: "Review what Jarvis may do on your Mac"
            ) { showSettings.toggle() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(Divider().background(Theme.accent.opacity(0.2)), alignment: .bottom)
    }

    private func iconToggle(isOn: Bool, on: String, off: String, label: String, hint: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: isOn ? on : off)
                .font(.system(size: 13))
                .foregroundColor(isOn ? Theme.accent : Theme.secondary)
                .frame(width: 28, height: 28)             // comfortable hit target
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }

    private func banner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Theme.claude)
            Text(text).font(.system(size: 11)).foregroundColor(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.claude.opacity(0.12))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Orb + status

    private var statusLabel: String {
        if permissions.pending != nil && !speech.isListening { return "Waiting for permission" }
        switch speech.state {
        case .recording:    return "Listening…"
        case .transcribing: return "Processing…"
        default:
            if agent.isThinking { return "Thinking…" }
            if agent.isSpeaking { return "Speaking…" }
            if speech.state == .wakeWord { return "Say “Jarvis”" }
            return "Ready"
        }
    }

    private var orbView: some View {
        VStack(spacing: 4) {
            ParticleSphereView(isListening: speech.isListening, animate: !reduceMotion)
                .frame(width: 120, height: 120)
                .accessibilityHidden(true)               // decorative

            Text(statusLabel.uppercased())
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(speech.isListening ? Theme.danger : Theme.accent)
                .tracking(2)
                .accessibilityLabel("Status: \(statusLabel)")

            WaveformView(isActive: speech.isListening && !reduceMotion)
                .frame(height: 24)
                .padding(.horizontal, 24)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
    }

    // MARK: - Timers

    private var timersStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(timerManager.timers) { t in
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        HStack(spacing: 5) {
                            Image(systemName: t.isAlarm ? "alarm" : "timer")
                            Text(t.isAlarm ? t.endDate.formatted(date: .omitted, time: .shortened)
                                           : TimerManager.clock(t.remaining))
                                .monospacedDigit()
                            if !t.label.isEmpty { Text(t.label).lineLimit(1) }
                            Button { timerManager.cancel(t.id) } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Cancel \(t.spokenName)")
                        }
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(Theme.accent)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().stroke(Theme.accent.opacity(0.5)))
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(t.isAlarm
                            ? "\(t.spokenName), at \(t.endDate.formatted(date: .omitted, time: .shortened))"
                            : "\(t.spokenName), \(TimerManager.spoken(t.remaining)) left")
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 28)
    }

    // MARK: - Chat

    private var chatView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if agent.messages.isEmpty {
                        Text("Say “Jarvis”, press ⌘⇧J, or type below.")
                            .font(.system(size: 12))
                            .foregroundColor(Theme.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 20)
                    }
                    ForEach(agent.messages) { msg in
                        chatBubble(msg).id(msg.id)
                    }
                    if agent.isThinking {
                        thinkingBubble.id("thinking")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .frame(maxHeight: .infinity)
            .onChange(of: agent.messages) { _, msgs in
                guard let last = msgs.last else { return }
                withAnimation(reduceMotion ? nil : .easeOut) { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onChange(of: agent.isThinking) { _, thinking in
                if thinking { proxy.scrollTo("thinking", anchor: .bottom) }
            }
        }
        .overlay(Divider().background(Theme.accent.opacity(0.15)), alignment: .top)
    }

    private var thinkingBubble: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle()
                    .fill(Theme.accent.opacity(0.7))
                    .frame(width: 5, height: 5)
                    .scaleEffect(agent.isThinking && !reduceMotion ? 1.0 : 0.6)
                    .animation(reduceMotion ? nil :
                        .easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15),
                        value: agent.isThinking)
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement()
        .accessibilityLabel("Jarvis is thinking")
    }

    @ViewBuilder
    private func chatBubble(_ msg: ChatMessage) -> some View {
        let isUser = msg.role == .user
        let tint: Color = msg.role == .error ? Theme.danger : (isUser ? Theme.accent : Color.white)
        HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 3) {
                if msg.role == .jarvis {
                    MarkdownView(text: msg.text, fontSize: 13, color: Theme.text)
                        .textSelection(.enabled)          // copy answers
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(msg.text)
                        .font(.system(size: 13))
                        .foregroundColor(isUser ? Color(red: 0.75, green: 0.94, blue: 1) : Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let model = msg.model, !isUser {
                    Text(model)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(Theme.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(tint.opacity(isUser ? 0.15 : 0.06), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.3), lineWidth: 0.5))
            .contextMenu {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(msg.text, forType: .string)
                }
                if !isUser { Button("Read aloud") { agent.speak(msg.text) } }
            }
            if !isUser { Spacer(minLength: 40) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityPrefix(msg) + msg.text)
    }

    private func accessibilityPrefix(_ msg: ChatMessage) -> String {
        switch msg.role {
        case .user:   return "You said: "
        case .jarvis: return "Jarvis: "
        case .error:  return "Error: "
        }
    }

    // MARK: - Permission prompt

    private func permissionCard(_ req: PermissionRequest) -> some View {
        let tint = req.capability.isSensitive ? Theme.claude : Theme.accent
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: req.capability.icon)
                    .font(.system(size: 16))
                    .foregroundColor(tint)
                    .accessibilityHidden(true)
                Text("Allow Jarvis to \(req.capability.title.lowercased())?")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.text)
                    .accessibilityAddTraits(.isHeader)
            }
            Text("Jarvis wants to \(req.detail).")
                .font(.system(size: 12, design: req.capability == .shell ? .monospaced : .default))
                .foregroundColor(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(6)
            if req.capability == .shell {
                Text("“Always” applies to this exact command only.")
                    .font(.system(size: 10)).foregroundColor(Theme.secondary)
            }

            HStack(spacing: 8) {
                permissionButton("Don't Allow", role: .deny, prominent: false)
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                permissionButton("Allow Once", role: .allowOnce, prominent: false)
                permissionButton("Always Allow", role: .allowAlways, prominent: true)
            }
            Text("You can also say or type your answer. Change this later under Permissions.")
                .font(.system(size: 10)).foregroundColor(Theme.secondary)
        }
        .padding(12)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.6), lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Permission request")
    }

    private func permissionButton(_ title: String, role: PermissionDecision, prominent: Bool) -> some View {
        Button { agent.answerPermission(role) } label: {
            Text(title)
                .font(.system(size: 12, weight: prominent ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(minHeight: 30)
                .foregroundColor(prominent ? Theme.background : Theme.text)
                .background(prominent ? Theme.accent : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - Input (typing is a first-class alternative to voice)

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField(permissions.pending != nil ? "Type allow once, always, or no…" : "Type a message…", text: $typed)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(Theme.text)
                .focused($inputFocused)
                .onSubmit(sendTyped)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(inputFocused ? Theme.accent : Color.white.opacity(0.15), lineWidth: 1))
                .accessibilityLabel("Message to Jarvis")
                .accessibilityHint("Press Return to send")

            Button(action: sendTyped) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 22))
                    .foregroundColor(typed.trimmingCharacters(in: .whitespaces).isEmpty ? Theme.secondary : Theme.accent)
            }
            .buttonStyle(.plain)
            .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel("Send message")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func sendTyped() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        typed = ""
        agent.submit(text, viaVoice: false)
    }

    // MARK: - Footer

    private var isBusy: Bool { agent.isThinking || agent.isSpeaking }

    private var footerView: some View {
        HStack {
            Button("Clear") { agent.clearConversation() }
                .buttonStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Theme.secondary)
                .disabled(agent.messages.isEmpty)
                .accessibilityHint("Deletes this conversation")

            Spacer()

            if isBusy {
                // Stop Jarvis talking/thinking. Escape works too.
                roundButton(icon: "stop.fill", color: Theme.danger,
                            label: agent.isSpeaking ? "Stop speaking" : "Cancel request") {
                    agent.stopAndReset()
                }
                .keyboardShortcut(.cancelAction)
            } else {
                roundButton(icon: speech.isListening ? "stop.fill" : "mic.fill",
                            color: speech.isListening ? Theme.danger : Theme.accent,
                            label: speech.isListening ? "Stop listening" : "Start listening") {
                    speech.toggleListening()
                }
                .disabled(speech.isTranscribing)
                .accessibilityHint(speech.isListening ? "Sends what you said" : "Or press Command Shift J")
            }

            Spacer()

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Theme.secondary)
                .accessibilityLabel("Quit Jarvis")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay(Divider().background(Theme.accent.opacity(0.15)), alignment: .top)
    }

    private func roundButton(icon: String, color: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(color.opacity(0.12))
                Circle().stroke(color, lineWidth: 1.5)
                Image(systemName: icon).font(.system(size: 16)).foregroundColor(color)
            }
            .frame(width: 44, height: 44)                 // 44pt minimum target
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    // MARK: - Helpers

    private var agentColor: Color {
        agent.activeAgent == .claude ? Theme.claude : Theme.accent
    }

    private func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

// MARK: - Particle Sphere (Metal-free, pure SwiftUI Canvas)

struct ParticleSphereView: View {
    var isListening: Bool
    var animate: Bool = true
    @State private var t: Double = 0
    private let particles: [(theta: Double, phi: Double, speed: Double, offset: Double, size: Double)] = {
        (0..<180).map { _ in (
            theta: Double.random(in: 0...(.pi*2)),
            phi:   acos(Double.random(in: -1...1)),
            speed: Double.random(in: 0.003...0.009),
            offset: Double.random(in: 0...(.pi*2)),
            size:  Double.random(in: 0.8...2.2)
        )}
    }()

    var body: some View {
        TimelineView(.animation(paused: !animate)) { tl in
            Canvas { ctx, size in
                let cx = size.width/2, cy = size.height/2
                let R  = size.width * 0.36
                let tt = tl.date.timeIntervalSinceReferenceDate

                // orbit rings
                for s in [0.4, 0.7, 1.0] {
                    var path = Path()
                    for i in 0...60 {
                        let a = Double(i)/60 * .pi * 2
                        let x = cx + R*s * cos(a + tt*0.3)
                        let y = cy + R*s*0.3 * sin(a + tt*0.3)
                        i == 0 ? path.move(to: CGPoint(x:x,y:y)) : path.addLine(to: CGPoint(x:x,y:y))
                    }
                    ctx.stroke(path, with: .color(.white.opacity(0.04)), lineWidth: 0.5)
                }

                // particles sorted by z
                let pts = particles.map { p -> (x:Double,y:Double,z:Double,alpha:Double,size:Double) in
                    let theta = p.theta + tt * p.speed * 30
                    let phi   = p.phi + sin(tt * p.speed * 20 + p.offset) * 0.3
                    let wave  = isListening ? sin(tt * 8 + p.offset) * 0.12 : 0
                    let r     = R * (1 + wave)
                    let x = cx + r * sin(phi) * cos(theta)
                    let y = cy + r * sin(phi) * sin(theta) * 0.55
                    let z = cos(phi)
                    let alpha = isListening
                        ? 0.3 + 0.7*((z+1)/2) + sin(tt*6+p.offset)*0.3
                        : 0.15 + 0.6*((z+1)/2)
                    let sz = p.size * (0.5 + 0.5*((z+1)/2))
                    return (x,y,z,min(1,alpha),sz)
                }.sorted { $0.z < $1.z }

                for p in pts {
                    let rect = CGRect(x: p.x-p.size/2, y: p.y-p.size/2, width: p.size, height: p.size)
                    ctx.fill(Path(ellipseIn: rect),
                             with: .color(Color(red:0, green: isListening ? 0.9 : 0.75, blue:1).opacity(p.alpha)))
                }

                // core glow
                let coreR = isListening ? R*0.14 : R*0.08
                let core  = Path(ellipseIn: CGRect(x:cx-coreR, y:cy-coreR, width:coreR*2, height:coreR*2))
                ctx.fill(core, with: .color(Color(red:0,green:0.85,blue:1).opacity(isListening ? 0.6 : 0.3)))
            }
        }
    }
}

// MARK: - Waveform

struct WaveformView: View {
    var isActive: Bool
    @State private var t: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: isActive ? 0.06 : 0.3)) { tl in
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<40, id: \.self) { i in
                    let tt = tl.date.timeIntervalSinceReferenceDate
                    let h  = isActive
                        ? 6 + abs(sin(tt*4 + Double(i)*0.4)) * 24
                        : 3 + Double(i % 3) * 1.5
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(red:0,green:0.78,blue:1).opacity(isActive ? 0.8 : 0.15))
                        .frame(width: 3, height: h)
                        .animation(.easeInOut(duration: 0.1), value: h)
                }
            }
        }
    }
}


// MARK: - Permissions settings

struct PermissionsSettingsView: View {
    @EnvironmentObject var permissions: PermissionManager
    var close: () -> Void
    @State private var refresh = 0     // re-read macOS permission state after returning from Settings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Permissions")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done", action: close)
                        .buttonStyle(.plain)
                        .foregroundColor(Theme.accent)
                        .keyboardShortcut(.cancelAction)
                }

                section("What Jarvis may do",
                        "Off = Jarvis asks every time (Allow Once / Always Allow / Don't Allow). On = allowed without asking.")

                ForEach(MacCapability.allCases) { cap in
                    Toggle(isOn: Binding(
                        get: { permissions.alwaysAllowed.contains(cap) },
                        set: { permissions.setAlways(cap, $0) }
                    )) {
                        HStack(spacing: 10) {
                            Image(systemName: cap.icon)
                                .frame(width: 18)
                                .foregroundColor(cap.isSensitive ? Theme.claude : Theme.accent)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(cap.title).font(.system(size: 12, weight: .medium)).foregroundColor(Theme.text)
                                Text(cap.explanation).font(.system(size: 10)).foregroundColor(Theme.secondary)
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(cap == .shell)            // shell is always per-command
                    .accessibilityLabel("Always allow: \(cap.title)")
                    .accessibilityHint(cap.explanation)
                }

                if !permissions.alwaysAllowedCommands.isEmpty {
                    section("Always-allowed commands", nil)
                    ForEach(Array(permissions.alwaysAllowedCommands).sorted(), id: \.self) { cmd in
                        HStack {
                            Text(cmd).font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.text).lineLimit(2)
                            Spacer()
                            Button("Remove") { permissions.revokeCommand(cmd) }
                                .buttonStyle(.plain).font(.system(size: 11)).foregroundColor(Theme.danger)
                                .accessibilityLabel("Remove always-allowed command \(cmd)")
                        }
                    }
                }

                Button("Reset all to “Ask every time”") { permissions.revokeAll() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.danger)

                Divider().background(Theme.accent.opacity(0.2))

                section("macOS permissions",
                        "Set by macOS, not Jarvis. Click to show Apple's prompt or open the right System Settings page.")

                ForEach(SystemAccess.allCases) { access in
                    let granted = refresh >= 0 ? access.isGranted : nil
                    HStack(spacing: 10) {
                        Image(systemName: granted == true ? "checkmark.circle.fill" : granted == false ? "xmark.circle" : "questionmark.circle")
                            .foregroundColor(granted == true ? .green : granted == false ? Theme.danger : Theme.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(access.title).font(.system(size: 12, weight: .medium)).foregroundColor(Theme.text)
                            Text(access.why).font(.system(size: 10)).foregroundColor(Theme.secondary)
                        }
                        Spacer()
                        Button(granted == true ? "Open" : "Grant") { access.request() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Theme.accent)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(access.title): \(granted == true ? "granted" : granted == false ? "not granted" : "status unknown"). \(access.why)")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { access.request() }
                }
            }
            .padding(16)
        }
        .frame(maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh += 1
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(Theme.accent)
                .tracking(1)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(.system(size: 10)).foregroundColor(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct MarkdownView: View {
    let text: String
    var fontSize: CGFloat = 13
    var color: Color = .primary

    private enum Block {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullet(indent: Int, text: String)
        case numbered(indent: Int, number: String, text: String)
        case quote(String)
        case code(language: String, code: String)
        case table([String])
        case divider
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let t):
            inline(t)
                .font(.system(size: fontSize + (level == 1 ? 5 : level == 2 ? 3 : 1), weight: .bold))
                .padding(.top, 4)
        case .paragraph(let t):
            inline(t).font(.system(size: fontSize))
        case .bullet(let indent, let t):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(indent == 0 ? "•" : "◦").font(.system(size: fontSize))
                inline(t).font(.system(size: fontSize))
            }
            .padding(.leading, CGFloat(indent) * 14)
        case .numbered(let indent, let n, let t):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(n + ".").font(.system(size: fontSize).monospacedDigit())
                inline(t).font(.system(size: fontSize))
            }
            .padding(.leading, CGFloat(indent) * 14)
        case .quote(let t):
            HStack(spacing: 8) {
                Rectangle().fill(color.opacity(0.35)).frame(width: 3)
                inline(t).font(.system(size: fontSize)).opacity(0.85)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let lang, let code):
            CodeBlock(language: lang, code: code, fontSize: fontSize - 1)
        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(rows.joined(separator: "\n"))
                    .font(.system(size: fontSize - 1, design: .monospaced))
                    .textSelection(.enabled)
            }
        case .divider:
            Divider().padding(.vertical, 2)
        }
    }

    /// Inline markdown: **bold**, *italic*, `code`, [links](…).
    private func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attr = try? AttributedString(markdown: s, options: opts) {
            return Text(attr).foregroundColor(color)
        }
        return Text(s).foregroundColor(color)
    }

    // MARK: - Parsing

    private static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        while let raw = lines.popFirst() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let indent = (raw.prefix(while: { $0 == " " || $0 == "\t" }).count) / 2

            // Fenced code block
            if line.hasPrefix("```") {
                flush()
                let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                while let l = lines.popFirst() {
                    if l.trimmingCharacters(in: .whitespaces).hasPrefix("```") { break }
                    code.append(l)
                }
                blocks.append(.code(language: lang, code: code.joined(separator: "\n")))
                continue
            }
            if line.isEmpty { flush(); continue }

            // Table: consecutive lines starting with "|" (separator row dropped)
            if line.hasPrefix("|") {
                flush()
                var rows = [line]
                while let next = lines.first, next.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(next.trimmingCharacters(in: .whitespaces)); lines.removeFirst()
                }
                let body = rows.filter { !$0.allSatisfy { "|-: ".contains($0) } }
                blocks.append(.table(Self.alignTable(body)))
                continue
            }
            if line == "---" || line == "***" || line == "___" { flush(); blocks.append(.divider); continue }

            if let m = line.firstMatch(of: /^(#{1,6})\s+(.*)$/) {
                flush(); blocks.append(.heading(level: m.1.count, text: String(m.2))); continue
            }
            if let m = line.firstMatch(of: /^[-*•+]\s+(.*)$/) {
                flush(); blocks.append(.bullet(indent: indent, text: String(m.1))); continue
            }
            if let m = line.firstMatch(of: /^(\d+)[.)]\s+(.*)$/) {
                flush(); blocks.append(.numbered(indent: indent, number: String(m.1), text: String(m.2))); continue
            }
            if let m = line.firstMatch(of: /^>\s?(.*)$/) {
                flush(); blocks.append(.quote(String(m.1))); continue
            }
            paragraph.append(line)
        }
        flush()
        return blocks
    }

    /// Pads table cells so columns line up in a monospaced font.
    private static func alignTable(_ rows: [String]) -> [String] {
        let cells = rows.map { row -> [String] in
            var r = row.trimmingCharacters(in: .whitespaces)
            if r.hasPrefix("|") { r.removeFirst() }
            if r.hasSuffix("|") { r.removeLast() }
            return r.components(separatedBy: "|").map {
                $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
            }
        }
        let cols = cells.map(\.count).max() ?? 0
        let widths = (0..<cols).map { c in cells.map { c < $0.count ? $0[c].count : 0 }.max() ?? 0 }
        return cells.map { row in
            (0..<cols).map { c in
                let cell = c < row.count ? row[c] : ""
                return cell.padding(toLength: widths[c], withPad: " ", startingAt: 0)
            }.joined(separator: "  │  ")
        }
    }
}

/// A code block with its language label and a Copy button, like web chat apps.
private struct CodeBlock: View {
    let language: String
    let code: String
    let fontSize: CGFloat
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .accessibilityLabel("Copy code")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.06))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: fontSize, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(8)
            }
        }
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.1), lineWidth: 0.5))
    }
}
