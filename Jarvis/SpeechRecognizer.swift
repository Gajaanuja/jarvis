//
//  SpeechRecognizer.swift
//  Jarvis
//
//  Voice pipeline as an explicit state machine:
//
//      idle ──▶ wakeWord ──("Jarvis")──▶ recording ──(silence)──▶ transcribing ──▶ busy
//        ▲                                    ▲                                    │
//        └──────────── finishInteraction() ───┴───── (agent done speaking) ◀───────┘
//
//  The wake word can ONLY (re)start from `idle`. While Jarvis is transcribing, thinking or
//  speaking the state is `busy`, so the mic cannot pick up a second "Jarvis" (or Jarvis's own
//  voice) and fire an overlapping request. Callbacks from cancelled recognition tasks are
//  ignored via a generation counter — previously a cancelled task's error callback restarted
//  wake-word detection 0.5 s later, in the middle of processing.
//

import Speech
import AVFoundation

enum VoiceState: Equatable {
    case idle          // nothing running (transient)
    case wakeWord      // passively waiting for "Jarvis"
    case recording     // capturing the user's command
    case transcribing  // sending audio for transcription
    case busy          // agent is thinking / speaking — mic is closed
}

@MainActor
final class SpeechRecognizer: ObservableObject {
    @Published private(set) var state: VoiceState = .idle
    @Published private(set) var permissionProblem: String?
    /// User toggle. Off = Jarvis only listens when the mic button / ⌘⇧J is used.
    @Published var wakeWordEnabled = UserDefaults.standard.object(forKey: "wakeWordEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(wakeWordEnabled, forKey: "wakeWordEnabled")
            if wakeWordEnabled { startWakeWordDetection() } else { stopWakeWordDetection() }
        }
    }

    var isListening:    Bool { state == .recording }
    var isTranscribing: Bool { state == .transcribing }

    // Wake word — on-device SFSpeechRecognizer
    private let recognizer  = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let audioEngine = AVAudioEngine()
    private var wakeRequest: SFSpeechAudioBufferRecognitionRequest?
    private var wakeTask:    SFSpeechRecognitionTask?
    private var wakeGeneration = 0
    private var speechAuthorized = false

    // Command recording — AVAudioRecorder → Gemini transcription
    private var audioRecorder: AVAudioRecorder?
    private var recordingURL:  URL?
    private var levelTask:     Task<Void, Never>?
    private var recordingSession = 0

    private let transcriber = WhisperService()

    var onResult:             ((String) -> Void)?
    var onWakeWord:           (() -> Void)?
    var onWillStartListening: (() -> Void)?   // pause music / interrupt Jarvis
    var onDidStopListening:   (() -> Void)?   // resume music if nothing follows
    var onNothingHeard:       (() -> Void)?

    init() { requestPermissions() }

    // MARK: - Permissions

    private func requestPermissions() {
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.speechAuthorized = (status == .authorized)
                if self.speechAuthorized {
                    self.startWakeWordDetection()
                } else {
                    self.permissionProblem = "Speech recognition is off. Enable it in System Settings → Privacy & Security → Speech Recognition, or type your request."
                }
            }
        }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            Task { @MainActor [weak self] in
                if !granted {
                    self?.permissionProblem = "Microphone access is off. Enable it in System Settings → Privacy & Security → Microphone, or type your request."
                }
            }
        }
    }

    // MARK: - Wake Word

    func startWakeWordDetection() {
        guard state == .idle, wakeWordEnabled, speechAuthorized else { return }
        guard let recognizer, recognizer.isAvailable else {
            scheduleWakeWordRestart(after: 3)
            return
        }

        teardownAudio()
        wakeGeneration += 1
        let generation = wakeGeneration

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            // Private (audio never leaves the Mac) and no 1-minute server limit.
            request.requiresOnDeviceRecognition = true
        }
        wakeRequest = request

        let node = audioEngine.inputNode
        node.installTap(onBus: 0, bufferSize: 1024, format: node.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            print("❌ Wake engine failed: \(error)")
            teardownAudio()
            scheduleWakeWordRestart(after: 2)
            return
        }

        state = .wakeWord
        print("👂 Waiting for 'Jarvis'...")

        wakeTask = recognizer.recognitionTask(with: request) { result, error in
            let heard  = result?.bestTranscription.formattedString.lowercased() ?? ""
            let ended  = result?.isFinal == true || error != nil
            Task { @MainActor [weak self] in
                // Ignore callbacks from a task we already cancelled or replaced.
                guard let self, generation == self.wakeGeneration, self.state == .wakeWord else { return }

                if heard.contains("jarvis") {
                    print("🟢 Wake word detected")
                    self.stopWakeWordDetection()
                    self.state = .busy              // hold the mic closed during the short delay
                    self.onWakeWord?()
                    try? await Task.sleep(for: .milliseconds(400))
                    if self.state == .busy { self.startListening() }
                } else if ended {
                    // Recognizer timed out naturally — restart quietly.
                    self.stopWakeWordDetection()
                    self.scheduleWakeWordRestart(after: 0.3)
                }
            }
        }
    }

    private func scheduleWakeWordRestart(after seconds: Double) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.startWakeWordDetection()   // no-op unless still idle
        }
    }

    func stopWakeWordDetection() {
        wakeGeneration += 1                 // invalidate in-flight callbacks
        wakeTask?.cancel()
        wakeTask = nil
        wakeRequest?.endAudio()
        wakeRequest = nil
        teardownAudio()
        if state == .wakeWord { state = .idle }
    }

    // MARK: - Agent coordination

    /// Close the mic while Jarvis handles a request (e.g. typed input).
    func beginBusy() {
        guard state != .recording, state != .transcribing else { return }
        stopWakeWordDetection()
        state = .busy
    }

    /// Jarvis has finished answering — go back to waiting for the wake word.
    func finishInteraction() {
        guard state == .busy || state == .idle else { return }   // user already started a new command
        state = .idle
        scheduleWakeWordRestart(after: 0.6)  // let the speaker's tail die out so we don't hear ourselves
    }

    // MARK: - Command Recording

    /// Mic button / hotkey: start if idle, finish early if already recording.
    func toggleListening() {
        switch state {
        case .recording:    finishListening()
        case .transcribing: break
        default:            startListening()
        }
    }

    func startListening() {
        guard state != .recording, state != .transcribing else { return }
        stopWakeWordDetection()
        onWillStartListening?()

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jarvis_cmd_\(UUID().uuidString).m4a")
        recordingURL = url

        let settings: [String: Any] = [
            AVFormatIDKey:            Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey:          16000,
            AVNumberOfChannelsKey:    1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else { throw NSError(domain: "Jarvis", code: 1) }
            audioRecorder = recorder
        } catch {
            print("❌ Recorder failed: \(error)")
            state = .idle
            onDidStopListening?()
            startWakeWordDetection()
            return
        }

        state = .recording
        recordingSession += 1
        let session = recordingSession
        print("🎙 Recording command...")
        monitorSilence(session: session)
    }

    /// Ends recording at silence (after speech), or after 4 s of no speech, or 12 s max.
    private func monitorSilence(session: Int) {
        levelTask?.cancel()
        levelTask = Task { @MainActor [weak self] in
            var speechStarted = false
            var silentTicks = 0
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.state == .recording, session == self.recordingSession,
                      let recorder = self.audioRecorder else { return }
                ticks += 1
                recorder.updateMeters()
                let level = recorder.averagePower(forChannel: 0)

                if level > -35 {
                    speechStarted = true
                    silentTicks = 0
                } else {
                    silentTicks += 1
                }

                let endAfterSpeech = speechStarted && silentTicks >= 15   // 1.5 s pause
                let nobodySpoke    = !speechStarted && ticks >= 40        // 4 s of nothing
                let maxLength      = ticks >= 120                         // 12 s cap
                if endAfterSpeech || nobodySpoke || maxLength {
                    self.finishListening()
                    return
                }
            }
        }
    }

    /// Stop recording and transcribe what we have.
    func finishListening() {
        guard state == .recording else { return }
        levelTask?.cancel()
        levelTask = nil
        audioRecorder?.stop()
        audioRecorder = nil
        state = .transcribing

        guard let url = recordingURL else { return failTranscription() }
        print("⏹ Recording stopped, transcribing...")

        Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await self.transcriber.transcribe(audioURL: url)
            try? FileManager.default.removeItem(at: url)
            guard self.state == .transcribing else { return }   // cancelled meanwhile

            let cleaned = (text ?? "")
                .replacingOccurrences(of: #"(?i)^\s*(hey\s+)?jarvis[,.!]?\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if cleaned.isEmpty {
                self.failTranscription()
            } else {
                self.state = .busy
                self.onResult?(cleaned)
            }
        }
    }

    private func failTranscription() {
        print("❌ Nothing transcribed")
        state = .idle
        onDidStopListening?()
        onNothingHeard?()
        startWakeWordDetection()
    }

    /// Abort recording without transcribing (Escape key).
    func cancelListening() {
        guard state == .recording || state == .transcribing else { return }
        levelTask?.cancel()
        levelTask = nil
        audioRecorder?.stop()
        audioRecorder = nil
        if let url = recordingURL { try? FileManager.default.removeItem(at: url) }
        state = .idle
        onDidStopListening?()
        startWakeWordDetection()
    }

    // MARK: - Teardown

    private func teardownAudio() {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.reset()
    }
}
