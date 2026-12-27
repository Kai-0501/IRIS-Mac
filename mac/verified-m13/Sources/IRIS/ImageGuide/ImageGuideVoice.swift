@preconcurrency import AVFoundation
import Foundation
import ImageGuideCore
@preconcurrency import Speech

/// The only file that touches the microphone or speech recognition. IRIS never speaks.
/// Nothing records before an explicit Speak Question action or Fn session
/// with a completed reading and existing OS consent. The one-time setup below can
/// only ask macOS for consent and never records. Recognition must be on-device: without that support nothing is
/// recorded, and there is no server route and no download request. Audio goes from
/// the input tap straight into the recognizer and is never stored by IRIS.
@MainActor final class ImageGuideVoice {
    enum Access { case granted, undecided, refused }

    private static weak var current: ImageGuideVoice?
    private var recording: UUID?
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?

    /// macOS ends a process that asks for access without these two texts.
    static var isDisclosed: Bool {
        ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"].allSatisfy {
            (Bundle.main.object(forInfoDictionaryKey: $0) as? String)?.isEmpty == false
        }
    }

    /// Reads the current decisions. This never prompts.
    private static var permissions: (microphone: AVAuthorizationStatus, speech: SFSpeechRecognizerAuthorizationStatus) {
        (AVCaptureDevice.authorizationStatus(for: .audio), SFSpeechRecognizer.authorizationStatus())
    }

    static var grants: (microphone: Bool, speech: Bool)? {
        guard isDisclosed else { return nil }
        let (microphone, speech) = permissions
        return (microphone == .authorized, speech == .authorized)
    }

    static var access: Access {
        let (microphone, speech) = permissions
        if speech == .authorized && microphone == .authorized { return .granted }
        let open = (speech == .authorized || speech == .notDetermined)
            && (microphone == .authorized || microphone == .notDetermined)
        return open ? .undecided : .refused
    }

    /// May show up to two macOS prompts. The second is skipped if the first was
    /// refused or the session ended meanwhile. This never records.
    nonisolated static func requestAccess() async {
        let speech = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { reply.resume(returning: $0 == .authorized) }
        }
        guard speech, !Task.isCancelled else { return }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
    }

    func listen(until limit: ContinuousClock.Instant,
                report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
        cancel()
        // Apple honors the on-device requirement only where support is reported.
        guard Self.current == nil, Self.access == .granted, let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            report(.refused(.unavailable))
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = false

        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { report(.refused(.unavailable)); return }

        let id = UUID()
        recording = id
        Self.current = self
        self.recognizer = recognizer
        self.request = request
        self.engine = engine
        task = Self.recognize(request, with: recognizer) { [weak self] text in
            guard let self, self.recording == id else { return }
            self.cancel()
            if let text { report(.heard(text)) } else { report(.refused(.nothing)) }
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.feed(request, until: limit))
        engine.prepare()
        do { try engine.start() } catch {
            cancel()
            report(.refused(.unavailable))
            return
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(until: limit, clock: .continuous) } catch { return }
            guard let self, self.recording == id else { return }
            self.finish()
        }
        report(.recording)
    }

    /// Microphone off. The recognizer may still return text for what it has.
    func finish() {
        stopCapture()
        request?.endAudio()
        request = nil
    }

    /// Microphone off, recognition discarded.
    func cancel() {
        recording = nil
        if Self.current === self { Self.current = nil }
        stopCapture()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
    }

    private func stopCapture() {
        timeout?.cancel()
        timeout = nil
        guard let engine else { return }
        self.engine = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Runs on an audio thread. The time limit holds even if the main thread is busy.
    private nonisolated static func feed(_ request: SFSpeechAudioBufferRecognitionRequest,
                                         until limit: ContinuousClock.Instant) -> AVAudioNodeTapBlock {
        { buffer, _ in
            if ContinuousClock.now < limit { request.append(buffer) }
        }
    }

    /// The handler's thread is not assumed. Only the final text leaves it.
    private nonisolated static func recognize(_ request: SFSpeechAudioBufferRecognitionRequest,
                                              with recognizer: SFSpeechRecognizer,
                                              finish: @escaping @MainActor @Sendable (String?) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                let text = result.bestTranscription.formattedString
                Task { @MainActor in finish(text) }
            } else if error != nil {
                Task { @MainActor in finish(nil) }
            }
        }
    }
}

/// One-time voice setup at the top of the IRIS window, so an Fn session never
/// needs an image first. Only the user's click asks, at most once per launch,
/// and only if macOS has not decided yet. It uses the same request as Speak
/// Question: up to two macOS prompts and nothing else. It never records,
/// captures, reads the screen or opens Settings.
@MainActor final class ImageGuideVoiceSetup: ObservableObject {
    enum Status: Equatable {
        /// The bundle lacks a usage text. Asking would end IRIS, so it never asks.
        case undisclosed
        case needed, asking, granted, refused
        /// Asked, and macOS still reports no decision.
        case unanswered

        var message: String {
            switch self {
            case .undisclosed: return "Voice is off in this build. IRIS won't ask for Microphone or Speech Recognition."
            case .needed: return "Fn questions need Microphone and Speech Recognition. Click to let macOS ask once. Nothing is recorded."
            case .asking: return "Answer the macOS prompts. Nothing is recorded."
            case .granted: return "Microphone and Speech Recognition allowed. IRIS listens only during an Fn hold or Speak Question."
            case .refused: return "Voice is off. macOS doesn't allow IRIS Microphone or Speech Recognition. IRIS won't ask again. Change it in System Settings > Privacy & Security, then reopen IRIS."
            case .unanswered: return "macOS didn't record a choice. Quit and reopen IRIS to try once more."
            }
        }
    }

    @Published private(set) var status: Status
    private let disclosed: Bool
    private let read: @MainActor () -> ImageGuideVoice.Access
    private let request: @MainActor () async -> Void
    private var asked = false

    init(disclosed: Bool, read: @escaping @MainActor () -> ImageGuideVoice.Access,
         request: @escaping @MainActor () async -> Void) {
        self.disclosed = disclosed
        self.read = read
        self.request = request
        status = Self.decide(disclosed: disclosed, access: disclosed ? read() : .refused, asked: false)
    }

    convenience init() {
        self.init(disclosed: ImageGuideVoice.isDisclosed, read: { ImageGuideVoice.access },
                  request: { await ImageGuideVoice.requestAccess() })
    }

    /// Reads the current decisions. Never prompts.
    func refresh() {
        guard status != .asking else { return }
        status = Self.decide(disclosed: disclosed, access: disclosed ? read() : .refused, asked: asked)
    }

    /// The one route to a prompt. Anything but an undecided first click only refreshes.
    @discardableResult func allow() -> Task<Void, Never>? {
        refresh()
        guard disclosed, !asked, status == .needed else { return nil }
        asked = true
        status = .asking
        let request = self.request
        return Task { [weak self] in
            await request()
            guard let self else { return }
            self.status = .unanswered
            self.refresh()
        }
    }

    private static func decide(disclosed: Bool, access: ImageGuideVoice.Access, asked: Bool) -> Status {
        guard disclosed else { return .undisclosed }
        switch access {
        case .granted: return .granted
        case .refused: return .refused
        case .undecided: return asked ? .unanswered : .needed
        }
    }
}
