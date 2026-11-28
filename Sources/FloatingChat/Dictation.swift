import AVFoundation
import Speech
import Observation

/// Live speech-to-text into the input field (SFSpeechRecognizer + AVAudioEngine, on-device when possible).
@MainActor @Observable
final class Dictation {
    /// One app-wide instance so a running session can always be stopped, whatever view/panel is alive.
    static let shared = Dictation()
    static let silenceTimeout: TimeInterval = 2.0
    static let hardCap: TimeInterval = 60.0

    var isActive = false
    var notice: String?
    var noticeURL: URL?

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var silence: DispatchWorkItem?
    @ObservationIgnored private var hardCapItem: DispatchWorkItem?
    @ObservationIgnored private var lastText = ""
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var onText: ((String) -> Void)?

    /// Test/diagnostic: is an audio engine object alive and running?
    var debugEngine: String { engine.map { "engine(running=\($0.isRunning))" } ?? "nil" }

    func toggle(onText: @escaping (String) -> Void) {
        if isActive { stop() } else { start(onText: onText) }
    }

    func start(onText: @escaping (String) -> Void) {
        guard !isActive else { return }
        notice = nil; noticeURL = nil
        self.onText = onText
        isActive = true            // optimistic; reverted on failure
        lastText = ""
        generation += 1
        armHardCap()
        let gen = generation
        Task { @MainActor in
            let speechOK = await Self.speechAuthorized()
            guard gen == self.generation else { return }
            guard speechOK else {
                self.fail("Speech recognition is off for FloatingChat.", "Privacy_SpeechRecognition"); return
            }
            let micOK = await AVCaptureDevice.requestAccess(for: .audio)
            guard gen == self.generation else { return }
            guard micOK else {
                self.fail("Microphone access is off for FloatingChat.", "Privacy_Microphone"); return
            }
            self.begin(gen)
        }
    }

    private static func speechAuthorized() async -> Bool {
        await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    private func fail(_ text: String, _ pane: String) {
        teardown()
        notice = text
        noticeURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }

    private func begin(_ gen: Int) {
        guard let rec = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(), rec.isAvailable else {
            teardown(); notice = "Speech recognition isn't available right now."; return
        }
        recognizer = rec
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        let eng = AVAudioEngine()
        engine = eng
        do {
            try Self.startEngine(eng, req)
        } catch {
            teardown(); notice = "Couldn't start the microphone."; return
        }
        task = rec.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in
                guard let self, gen == self.generation, self.isActive else { return }
                // Re-arm the silence timer only when the transcript actually changes, so
                // background speech/noise that yields identical partials can't keep the mic open.
                if let text, !text.isEmpty, text != self.lastText {
                    self.lastText = text
                    self.onText?(text)
                    self.armSilence(Self.silenceTimeout)
                }
                if final { self.stop() }
            }
        }
        armSilence(5.0)   // grace period before the first words
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: eng, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }   // device change/lost: release everything
        }
    }

    private func armHardCap() {
        hardCapItem?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.stop() } }
        hardCapItem = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hardCap, execute: w)
    }

    private nonisolated static func startEngine(_ eng: AVAudioEngine, _ req: SFSpeechAudioBufferRecognitionRequest) throws {
        let input = eng.inputNode
        let fmt = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buf, _ in req.append(buf) }
        eng.prepare()
        try eng.start()
    }

    private func armSilence(_ s: TimeInterval) {
        silence?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.stop() } }
        silence = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    /// Always tears everything down (idempotent), even if state looks inactive.
    func stop() { teardown() }

    private func teardown() {
        generation += 1
        silence?.cancel(); silence = nil
        hardCapItem?.cancel(); hardCapItem = nil
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        if let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
            e.reset()
        }
        request?.endAudio()
        task?.cancel()
        engine = nil; request = nil; task = nil; recognizer = nil; onText = nil
        lastText = ""
        isActive = false
    }
}
