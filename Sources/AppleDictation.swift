import AVFoundation
import Speech

protocol AppleAudioRequest: AnyObject {
    func append(_ buffer: AVAudioPCMBuffer)
    func endAudio()
}
extension SFSpeechAudioBufferRecognitionRequest: AppleAudioRequest {}

/// Copies audio only during a short retry delay. The normal path forwards directly.
/// A bounded buffer preserves speech that resumes while a replacement task starts.
final class AppleDictationAudioRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var request: AppleAudioRequest?
    private var buffering = false
    private var buffered: [AVAudioPCMBuffer] = []
    private var seconds = 0.0, bytes = 0
    var onFailure: (@Sendable (String) -> Void)?

    func beginBuffering() {
        lock.lock(); defer { lock.unlock() }
        request?.endAudio(); request = nil; buffering = true
    }
    func replace(_ next: AppleAudioRequest?) {
        lock.lock(); defer { lock.unlock() }
        request?.endAudio(); request = next; buffering = false
        if let next { for buffer in buffered { next.append(buffer) } }
        buffered.removeAll(); seconds = 0; bytes = 0
    }
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if let request { request.append(buffer); lock.unlock(); return }
        guard buffering else { lock.unlock(); return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let size = source.reduce(0) { $0 + Int($1.mDataByteSize) }
        guard seconds + duration <= 5, bytes + size <= 4 * 1024 * 1024,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            buffering = false; buffered.removeAll(); seconds = 0; bytes = 0
            let failure = onFailure; lock.unlock()
            failure?("Apple recognition could not restart in time. Dictation stopped; received text was kept.")
            return
        }
        copy.frameLength = buffer.frameLength
        for (from, to) in zip(source, UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)) {
            if let fromData = from.mData, let toData = to.mData { memcpy(toData, fromData, Int(from.mDataByteSize)) }
        }
        buffered.append(copy); seconds += duration; bytes += size
        lock.unlock()
    }
}

struct AppleRecognitionEvent {
    var text: String?
    var final = false
    var speechDuration: Double?
    var error: Error?
}

@MainActor
protocol AppleRecognitionTask: AnyObject { func cancel() }
extension SFSpeechRecognitionTask: AppleRecognitionTask {}

/// The small SDK boundary allows the real session lifecycle to be tested with
/// native timeout/final callbacks, without recording live audio or requesting access.
@MainActor
protocol AppleRecognitionDriver: AnyObject {
    var supportsLocal: Bool { get }
    func authorize() async -> SFSpeechRecognizerAuthorizationStatus
    func start(_ request: SFSpeechAudioBufferRecognitionRequest,
               receive: @escaping @MainActor (AppleRecognitionEvent) -> Void) -> AppleRecognitionTask
}

@MainActor
final class NativeAppleRecognitionDriver: AppleRecognitionDriver {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    var supportsLocal: Bool { recognizer?.supportsOnDeviceRecognition == true }
    func authorize() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }
    func start(_ request: SFSpeechAudioBufferRecognitionRequest,
               receive: @escaping @MainActor (AppleRecognitionEvent) -> Void) -> AppleRecognitionTask {
        recognizer!.recognitionTask(with: request) { result, error in
            let event = AppleRecognitionEvent(text: result?.bestTranscription.formattedString,
                                              final: result?.isFinal ?? false,
                                              speechDuration: result?.speechRecognitionMetadata?.speechDuration,
                                              error: error)
            Task { @MainActor in receive(event) }
        }
    }
}

/// Silence replaces the native recognition task; it does not stop the public
/// dictation session, microphone, pinned destination, or transcript.
@MainActor
final class AppleDictationSession {
    let router = AppleDictationAudioRouter()
    private let driver: AppleRecognitionDriver
    private let now: () -> TimeInterval
    private var task: AppleRecognitionTask?
    private var generation = UUID()
    private var stopping = false, running = false
    private var finalResult: CheckedContinuation<Void, Never>?
    private var stopDeadline: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var pendingRequest: (UUID, SFSpeechAudioBufferRecognitionRequest)?
    private var taskStarted = 0.0
    private var retry = AppleSilenceRetry()
    private var transcript = AppleDictationTranscript()
    private let result: (String) -> Void
    private let failure: (String) -> Void

    init(result: @escaping (String) -> Void, failure: @escaping (String) -> Void,
         driver: AppleRecognitionDriver? = nil, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.result = result; self.failure = failure
        self.driver = driver ?? NativeAppleRecognitionDriver(); self.now = now
        router.onFailure = { [weak self] message in
            Task { @MainActor in
                guard let self, self.running, !self.stopping else { return }
                self.cancel(); self.failure(message)
            }
        }
    }

    func start() async throws {
        let startup = UUID(); generation = startup; stopping = false
        transcript = AppleDictationTranscript(); retry = AppleSilenceRetry()
        guard driver.supportsLocal else {
            throw AppError.message("Apple’s on-device English recognition is unavailable on this Mac. Choose Whisper Base; this app will not use cloud recognition.")
        }
        let authorized = await driver.authorize()
        guard generation == startup, !stopping else { throw CancellationError() }
        guard authorized == .authorized else {
            throw AppError.message("Enable NoteTakerAI in System Settings → Privacy & Security → Speech Recognition to compare Apple Dictation. Whisper Base does not need this permission.")
        }
        running = true
        beginRecognition()
    }

    private func beginRecognition(after delay: TimeInterval = 0) {
        guard running, !stopping else { return }
        guard driver.supportsLocal else {
            cancel(); failure("Apple’s on-device recognition became unavailable. Received text was kept."); return
        }
        restartTask?.cancel(); restartTask = nil
        let token = transcript.beginTask(); generation = token
        router.beginBuffering()
        task?.cancel(); task = nil
        pendingRequest = (token, Self.localRequest())
        if delay == 0 { launchPending() }
        else {
            restartTask = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { return }
                guard self.generation == token, self.running, !self.stopping else { return }
                self.launchPending()
            }
        }
    }

    private func launchPending() {
        guard let (token, request) = pendingRequest, generation == token, running else { return }
        pendingRequest = nil; restartTask = nil; taskStarted = now()
        task = driver.start(request) { [weak self] event in self?.receive(event, token: token) }
        router.replace(request)
    }

    private func receive(_ event: AppleRecognitionEvent, token: UUID) {
        guard generation == token, running else { return }
        if let text = event.text,
           let update = transcript.accept(text, task: token, final: event.final, speechDuration: event.speechDuration) {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { retry.madeProgress() }
            result(update.text)
            guard generation == token else { return } // target delivery may cancel the session
            if update.utteranceEnded, event.error == nil {
                if stopping { completeFinalResult() } else { beginRecognition() }
                return
            }
        }
        if let error = event.error {
            if stopping { completeFinalResult() }
            else if AppleDictationFailure.isSilenceTimeout(error) {
                // Normal long pauses are not fatal. beginTask commits any useful
                // partial first; the same microphone keeps feeding the router.
                let delay = retry.delay(taskAge: max(0, now() - taskStarted))
                beginRecognition(after: delay)
            } else {
                let message = AppleDictationFailure.message(for: error)
                cancel(); failure(message)
            }
        }
    }

    static func localRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation; request.addsPunctuation = true
        return request
    }

    func finish() async {
        guard running else { cancel(); return }
        stopping = true
        restartTask?.cancel(); restartTask = nil
        // If Stop happens during a retry delay, drain buffered speech now rather
        // than discarding it or letting the delayed restart run after Stop.
        launchPending()
        await withCheckedContinuation { continuation in
            finalResult = continuation
            router.replace(nil)
            stopDeadline = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 3_000_000_000) }
                catch { return }
                self.completeFinalResult()
            }
        }
        cancel()
    }
    private func completeFinalResult() {
        stopDeadline?.cancel(); stopDeadline = nil
        let waiting = finalResult; finalResult = nil
        waiting?.resume()
    }
    func cancel() {
        generation = transcript.invalidate(); stopping = true; running = false
        restartTask?.cancel(); restartTask = nil; pendingRequest = nil
        router.replace(nil); task?.cancel(); task = nil
        completeFinalResult()
    }
}
