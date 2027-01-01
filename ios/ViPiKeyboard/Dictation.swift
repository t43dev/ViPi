import AVFAudio
import UIKit
import os

@MainActor
final class Dictation {
    enum State { case idle, starting, listening, finishing }

    enum Problem {
        case fullAccess, microphone, memory, capture, model

        var message: String {
            switch self {
            case .fullAccess: return "Voice typing needs Full Access (Settings)"
            case .microphone: return "Open ViPi and allow the microphone"
            case .memory: return "Not enough free memory for voice typing"
            case .capture: return "The microphone is not available"
            case .model: return "Voice typing could not start"
            }
        }
    }

    var onState: ((State) -> Void)?
    var onText: ((SpeechText) -> Void)?
    var onProblem: ((Problem) -> Void)?

    private(set) var state = State.idle { didSet { if state != oldValue { onState?(state) } } }
    private static let log = Logger(subsystem: "dev.t43.vipi.keyboard", category: "voice")
    private static let needed = 130 << 20
    private static let reserve = 24 << 20
    private static let quietLimit: TimeInterval = 30
    private static let tail: TimeInterval = 0.3

    private var capture: MicCapture?
    private var listener: Listener?
    private var last = SpeechText(fixed: "", open: "")
    private var quiet: Timer?
    private var lowest = Int.max

    func start(language: String, in view: UIView, fullAccess: Bool) {
        guard state == .idle else { return }
        guard fullAccess else { return report(.fullAccess) }
        guard AVAudioApplication.shared.recordPermission == .granted else { return report(.microphone) }
        guard Self.available > Self.needed else {
            Self.log.error("only \(Self.available >> 20) MB available")
            return report(.memory)
        }
        state = .starting
        lowest = Self.available
        Self.log.notice("start \(language, privacy: .public): \(self.lowest >> 20) MB available")
        last = SpeechText(fixed: "", open: "")
        let listener = Listener(language: language) { [weak self] listener, text in
            guard let self, self.listener === listener else { return }
            guard let text else { return self.fail(.model) }
            self.show(text)
        }
        self.listener = listener
        let capture = MicCapture(in: view)
        capture.onStart = { [weak self] in
            self?.state = .listening
            self?.waitForSpeech()
        }
        capture.onSamples = { [weak self] samples in
            listener.add(samples)
            guard let self else { return }
            self.lowest = min(self.lowest, Self.available)
            if self.lowest < Self.reserve, self.state != .finishing { self.stop() }
        }
        capture.onFail = { [weak self] reason in
            Self.log.error("capture: \(reason, privacy: .public)")
            guard let self else { return }
            switch self.state {
            case .listening: self.stop()
            case .starting: self.fail(.capture)
            case .idle, .finishing: break
            }
        }
        self.capture = capture
    }

    func stop() {
        guard state == .listening, let listener else { return cancel() }
        state = .finishing
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tail) { [weak self] in
            guard let self, self.listener === listener else { return }
            self.endCapture()
            self.finish(listener)
        }
    }

    private func finish(_ listener: Listener) {
        let stopped = CACurrentMediaTime()
        listener.finish { [weak self] text in
            guard let self, self.listener === listener else { return }
            Self.log.notice("end: \(Int((CACurrentMediaTime() - stopped) * 1000)) ms, lowest \(self.lowest >> 20) MB available")
            self.onText?(SpeechText(fixed: text, open: ""))
            self.listener = nil
            self.state = .idle
        }
    }

    func cancel() {
        guard state != .idle else { return }
        endCapture()
        listener?.cancel()
        listener = nil
        state = .idle
    }

    private func show(_ text: SpeechText) {
        guard text != last else { return }
        last = text
        waitForSpeech()
        onText?(text)
    }

    private func waitForSpeech() {
        quiet?.invalidate()
        quiet = Timer.scheduledTimer(withTimeInterval: Self.quietLimit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    private func endCapture() {
        quiet?.invalidate()
        quiet = nil
        capture?.close()
        capture = nil
    }

    private func fail(_ problem: Problem) {
        cancel()
        report(problem)
    }

    private func report(_ problem: Problem) { onProblem?(problem) }

    private static var available: Int {
        #if targetEnvironment(simulator)
        return .max
        #else
        return os_proc_available_memory()
        #endif
    }
}

private final class Listener: @unchecked Sendable {
    typealias Heard = @MainActor (Listener, SpeechText?) -> Void

    private let queue = DispatchQueue(label: "vipi.voice", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting: [Float] = []
    private var scheduled = false
    private var cancelled = false
    private var speech: ViPiSpeech?
    private let heard: Heard

    init(language: String, heard: @escaping Heard) {
        self.heard = heard
        queue.async { [self] in
            guard !isCancelled else { return }
            let dir = Bundle.main.resourcePath ?? ""
            let model = language == "vi" ? "vi.tzf" : "zh.tzf"
            speech = try? ViPiSpeech(model: "\(dir)/\(model)", vad: "\(dir)/silero_vad.onnx", language: language)
            if speech == nil { tell(nil) }
        }
    }

    func add(_ samples: [Float]) {
        let schedule = lock.withLock {
            waiting += samples
            defer { scheduled = true }
            return !scheduled
        }
        if schedule { queue.async { [self] in drain() } }
    }

    func finish(_ done: @escaping @MainActor (String) -> Void) {
        queue.async { [self] in
            drain()
            let text = speech?.finish() ?? ""
            speech = nil
            DispatchQueue.main.async { done(text) }
        }
    }

    func cancel() {
        lock.withLock { cancelled = true }
        queue.async { [self] in speech = nil }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    private func drain() {
        let samples = lock.withLock {
            defer { waiting = []; scheduled = false }
            return cancelled ? [] : waiting
        }
        guard !samples.isEmpty, let speech else { return }
        tell(speech.push(samples: samples))
    }

    private func tell(_ text: SpeechText?) {
        DispatchQueue.main.async { [self] in heard(self, text) }
    }
}
