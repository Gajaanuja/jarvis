//
//  JarvisApp.swift
//  Jarvis
//

import SwiftUI
import AppKit
import Combine

@main
struct JarvisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var popover: NSPopover!

    let agent  = JarvisAgent()
    let speech = SpeechRecognizer()
    let hotkey = HotkeyManager()  // register() called automatically in its init
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        agent.speechRecognizer = speech

        // User starts a new command → pause music AND cut off whatever Jarvis was doing (barge-in).
        // (Except when Jarvis itself opened the mic to hear the answer to a permission question.)
        speech.onWillStartListening = { [weak self] in
            if PermissionManager.shared.pending == nil { self?.agent.interrupt() }
            self?.agent.pauseMusicIfPlaying()
        }

        // Recording ended with nothing usable → resume music.
        speech.onDidStopListening = { [weak self] in
            self?.agent.resumeMusicIfWasPaused()
        }

        // Transcribed command → agent (single entry point; the mic stays closed until Jarvis is done).
        speech.onResult = { [weak self] text in
            self?.agent.submit(text, viaVoice: true)
        }

        // Menu bar icon
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            // Template image: macOS tints it black/white to match the menu bar.
            let icon = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "brain.head.profile", accessibilityDescription: nil)
            icon?.size = NSSize(width: 18, height: 18)
            icon?.isTemplate = true
            icon?.accessibilityDescription = "Jarvis assistant"
            button.image = icon
            button.toolTip = "Jarvis — click or press ⌘⇧J"
            button.action = #selector(togglePopover)
            button.target = self
        }

        // Popover
        popover = NSPopover()
        popover.contentSize = NSSize(width: 360, height: 560)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: ContentView()
                .environmentObject(agent)
                .environmentObject(speech)
                .environmentObject(PermissionManager.shared)
        )

        // Wake word → open popover automatically
        speech.onWakeWord = { [weak self] in
            DispatchQueue.main.async { self?.showPopover() }
        }

        // CMD+SHIFT+J → toggle popover via NotificationCenter
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hotkeyPressed),
            name: .jarvisHotkey,
            object: nil
        )
        
        // Morning briefing (and anything else) can ask for the window to open.
        agent.$showWindow
            .filter { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.showPopover()
                self?.agent.showWindow = false
            }
            .store(in: &cancellables)

        scheduleMorningBriefing()
    }

    @objc func hotkeyPressed() {
        // Hotkey = push-to-talk: open Jarvis and start listening immediately.
        showPopover()
        speech.toggleListening()
    }

    @objc func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }

    func scheduleMorningBriefing() {
        let calendar = Calendar.current
        var components = DateComponents()
        components.hour   = 8
        components.minute = 0

        guard let next8am = calendar.nextDate(
            after: Date(),
            matching: components,
            matchingPolicy: .nextTime
        ) else { return }

        let timer = Timer(fire: next8am, interval: 86400, repeats: true) { [weak self] _ in
            Task { await self?.agent.morningBriefing() }
        }
        RunLoop.main.add(timer, forMode: .common)
        print("⏰ Morning briefing scheduled for \(next8am)")
    }
}
