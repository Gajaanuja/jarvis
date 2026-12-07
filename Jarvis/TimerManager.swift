//
//  TimerManager.swift
//  Jarvis
//
//  Countdown timers and same-day alarms ("set a 10 minute timer for pasta", "wake me at 7").
//  Timers survive an app relaunch. When one finishes Jarvis plays a sound, shows a
//  notification, speaks, and announces it to VoiceOver. Active timers show under the orb.
//

import Foundation
import AppKit
import UserNotifications

struct JarvisTimer: Identifiable, Codable, Equatable {
    let id: UUID
    let label: String
    let endDate: Date
    let duration: TimeInterval
    let isAlarm: Bool

    var remaining: TimeInterval { max(0, endDate.timeIntervalSinceNow) }

    /// "pasta timer" / "10 minute timer" / "7:00 AM alarm"
    var spokenName: String {
        if isAlarm { return label.isEmpty ? "\(endDate.formatted(date: .omitted, time: .shortened)) alarm" : "\(label) alarm" }
        return label.isEmpty ? "\(TimerManager.spoken(duration)) timer" : "\(label) timer"
    }
}

@MainActor
final class TimerManager: ObservableObject {
    static let shared = TimerManager()

    @Published private(set) var timers: [JarvisTimer] = []
    /// The agent hooks this to speak / show the window.
    var onFire: ((JarvisTimer) -> Void)?

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var alertSound: NSSound?
    private let key = "jarvis.timers"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([JarvisTimer].self, from: data) {
            // Timers that ran out while Jarvis was closed fire right away (once).
            saved.forEach(schedule)
        }
    }

    // MARK: Create / cancel

    @discardableResult
    func add(seconds: TimeInterval, label: String) -> JarvisTimer {
        let t = JarvisTimer(id: UUID(), label: label, endDate: Date().addingTimeInterval(seconds),
                            duration: seconds, isAlarm: false)
        schedule(t)
        return t
    }

    @discardableResult
    func addAlarm(at date: Date, label: String) -> JarvisTimer {
        let t = JarvisTimer(id: UUID(), label: label, endDate: date,
                            duration: date.timeIntervalSinceNow, isAlarm: true)
        schedule(t)
        return t
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        timers.removeAll { $0.id == id }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id.uuidString])
        save()
    }

    /// Cancels by label ("pasta"), "all", or — with no label — the only/soonest timer.
    func cancel(matching label: String) -> [JarvisTimer] {
        let q = label.lowercased().trimmingCharacters(in: .whitespaces)
        let targets: [JarvisTimer]
        if q == "all" || q == "every" || q == "everything" {
            targets = timers
        } else if q.isEmpty {
            targets = timers.min(by: { $0.endDate < $1.endDate }).map { [$0] } ?? []
        } else {
            targets = timers.filter { $0.label.lowercased().contains(q) || $0.spokenName.lowercased().contains(q) }
        }
        targets.forEach { cancel($0.id) }
        return targets
    }

    func stopAlertSound() { alertSound?.stop(); alertSound = nil }

    // MARK: Scheduling

    private func schedule(_ t: JarvisTimer) {
        timers.append(t)
        timers.sort { $0.endDate < $1.endDate }
        save()
        postNotification(for: t)
        tasks[t.id] = Task { @MainActor [weak self] in
            let wait = t.endDate.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self, self.timers.contains(where: { $0.id == t.id }) else { return }
            self.fire(t)
        }
    }

    private func fire(_ t: JarvisTimer) {
        tasks[t.id] = nil
        timers.removeAll { $0.id == t.id }
        save()
        playAlert()
        onFire?(t)
    }

    /// Chime 3 times so it's noticeable even across the room.
    private func playAlert() {
        stopAlertSound()
        guard let sound = NSSound(named: "Glass") ?? NSSound(named: "Ping") else { NSSound.beep(); return }
        alertSound = sound
        Task { @MainActor [weak self] in
            for _ in 0..<3 {
                guard let self, self.alertSound === sound else { return }
                sound.stop(); sound.play()
                try? await Task.sleep(for: .seconds(1.2))
            }
        }
    }

    /// A system notification as well, so it's seen if the popover is closed or the sound is off.
    private func postNotification(for t: JarvisTimer) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Jarvis"
            content.body = "Your \(t.spokenName) is done."
            content.sound = nil   // Jarvis plays its own chime
            let interval = max(1, t.endDate.timeIntervalSinceNow)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            center.add(UNNotificationRequest(identifier: t.id.uuidString, content: content, trigger: trigger))
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(timers) { UserDefaults.standard.set(data, forKey: key) }
    }

    // MARK: Formatting

    /// 90 → "1 minute 30 seconds", 3600 → "1 hour"
    nonisolated static func spoken(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h) hour\(h == 1 ? "" : "s")") }
        if m > 0 { parts.append("\(m) minute\(m == 1 ? "" : "s")") }
        if sec > 0 && h == 0 { parts.append("\(sec) second\(sec == 1 ? "" : "s")") }
        return parts.isEmpty ? "0 seconds" : parts.joined(separator: " ")
    }

    /// 125 → "2:05", 3725 → "1:02:05"
    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}
