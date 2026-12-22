import Foundation
import Speech
import AVFoundation

@MainActor
func checkAppleDictationConfiguration() throws {
    let request = AppleDictationSession.localRequest()
    try require(request.requiresOnDeviceRecognition, "Apple comparison never permits server recognition")
    try require(request.shouldReportPartialResults && request.addsPunctuation, "Apple delivers live revisions with punctuation")
    let disabled = AppleDictationFailure.message(for: NSError(domain: "kLSRErrorDomain", code: 201))
    try require(disabled.contains("Keyboard → Dictation") && disabled.contains("Whisper Base"), "Disabled system Dictation has actionable guidance and the working alternative")
    let other = AppleDictationFailure.message(for: NSError(domain: "test.service", code: 42, userInfo: [NSLocalizedDescriptionKey: "Test failure"]))
    try require(other.contains("test.service, 42") && other.contains("Test failure"), "Unexpected native errors retain diagnostics")
    try require(AppleDictationFailure.isSilenceTimeout(noSpeech), "Native no-speech timeout is recoverable")
    try require(!AppleDictationFailure.isSilenceTimeout(NSError(domain: "other", code: 1110)), "Unrelated errors are not retried")
    var retry = AppleSilenceRetry()
    for expected in [0.1, 0.2, 0.4, 0.8, 1.6, 2, 2] {
        try require(abs(retry.delay(taskAge: 0) - expected) < 0.001, "Rapid timeout retries back off with a two-second ceiling")
    }
    try require(retry.delay(taskAge: 30) == 0, "Normal silence timeout rearms immediately")
    _ = retry.delay(taskAge: 0); retry.madeProgress()
    try require(retry.delay(taskAge: 0) == 0.1, "Received speech resets rapid-failure backoff")
    print("PASS: Apple local-only request, partial revisions, disabled-service guidance, native diagnostics")
}

private let noSpeech = NSError(domain: "kAFAssistantErrorDomain", code: 1110)

@MainActor
private final class FakeAppleTask: AppleRecognitionTask {
    var cancelled = false
    func cancel() { cancelled = true }
}

@MainActor
private final class FakeAppleDriver: AppleRecognitionDriver {
    var supportsLocal = true
    var requests: [SFSpeechAudioBufferRecognitionRequest] = []
    var callbacks: [@MainActor (AppleRecognitionEvent) -> Void] = []
    var tasks: [FakeAppleTask] = []
    func authorize() async -> SFSpeechRecognizerAuthorizationStatus { .authorized }
    func start(_ request: SFSpeechAudioBufferRecognitionRequest,
               receive: @escaping @MainActor (AppleRecognitionEvent) -> Void) -> AppleRecognitionTask {
        requests.append(request); callbacks.append(receive)
        let task = FakeAppleTask(); tasks.append(task); return task
    }
    func emit(_ event: AppleRecognitionEvent, at index: Int? = nil) {
        callbacks[index ?? (callbacks.count - 1)](event)
    }
}

@MainActor
func checkAppleDictationContinuity() async throws {
    let driver = FakeAppleDriver()
    var clock = 0.0, delivered: [String] = [], failures: [String] = []
    let session = AppleDictationSession(result: { delivered.append($0) }, failure: { failures.append($0) },
                                        driver: driver, now: { clock })
    try await session.start()
    driver.emit(AppleRecognitionEvent(text: "First sentence.", speechDuration: 1.5))
    try require(driver.requests.count == 2, "Completed utterance rearms recognition")
    for _ in 0..<4 {
        clock += 60
        driver.emit(AppleRecognitionEvent(error: noSpeech))
    }
    try require(driver.requests.count == 6 && failures.isEmpty, "Repeated long silence keeps the same session listening")
    driver.emit(AppleRecognitionEvent(text: "Resumed speech"))
    try require(delivered.last == "First sentence. Resumed speech", "Speech after long silence appends to prior text")
    driver.emit(AppleRecognitionEvent(text: "stale", error: noSpeech), at: 0)
    try require(driver.requests.count == 6 && delivered.last == "First sentence. Resumed speech", "Old callbacks cannot restart or overwrite the active session")
    clock += 60
    driver.emit(AppleRecognitionEvent(error: noSpeech))
    driver.emit(AppleRecognitionEvent(text: "Next phrase"))
    try require(delivered.last == "First sentence. Resumed speech Next phrase", "Useful partial survives a timeout without a final result")
    let finished = Task { await session.finish() }
    await Task.yield()
    let beforeStop = driver.requests.count
    driver.emit(AppleRecognitionEvent(error: noSpeech))
    await finished.value
    driver.emit(AppleRecognitionEvent(error: noSpeech))
    try require(driver.requests.count == beforeStop && failures.isEmpty, "Stop and late silence callbacks never rearm recognition")
    try require(driver.tasks.allSatisfy(\.cancelled), "All native tasks are released after Stop")
    try require(driver.requests.allSatisfy { $0.requiresOnDeviceRecognition }, "Every replacement request remains local-only")

    let retryDriver = FakeAppleDriver()
    let retrySession = AppleDictationSession(result: { _ in }, failure: { failures.append($0) }, driver: retryDriver, now: { 0 })
    try await retrySession.start()
    retryDriver.emit(AppleRecognitionEvent(error: noSpeech))
    try require(retryDriver.requests.count == 1, "Immediate repeated failure waits instead of spinning")
    let draining = Task { await retrySession.finish() }
    await Task.yield()
    try require(retryDriver.requests.count == 2, "Stop drains a pending retry immediately")
    retryDriver.emit(AppleRecognitionEvent(text: "Final buffered words", final: true))
    await draining.value
    try await Task.sleep(nanoseconds: 150_000_000)
    try require(retryDriver.requests.count == 2, "Cancelled backoff cannot restart after Stop")

    let cancelledDriver = FakeAppleDriver()
    let cancelled = AppleDictationSession(result: { _ in }, failure: { failures.append($0) }, driver: cancelledDriver, now: { 0 })
    try await cancelled.start()
    cancelledDriver.emit(AppleRecognitionEvent(error: noSpeech)); cancelled.cancel()
    try await Task.sleep(nanoseconds: 150_000_000)
    try require(cancelledDriver.requests.count == 1 && failures.isEmpty, "Cancel discards a scheduled retry")

    let fatalDriver = FakeAppleDriver()
    let fatal = AppleDictationSession(result: { _ in }, failure: { failures.append($0) }, driver: fatalDriver)
    try await fatal.start()
    fatalDriver.emit(AppleRecognitionEvent(error: NSError(domain: "kLSRErrorDomain", code: 201)))
    fatalDriver.emit(AppleRecognitionEvent(error: noSpeech))
    try require(failures.count == 1 && fatalDriver.requests.count == 1, "Real service errors remain visible and do not retry")
    print("PASS: Apple long-silence recovery, accumulated text, stale callbacks, local-only retries, Stop/cancel during backoff, fatal errors")
}

private final class AudioRequestSpy: AppleAudioRequest {
    var samples: [Float] = []
    var ends = 0
    func append(_ buffer: AVAudioPCMBuffer) {
        samples += Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
    func endAudio() { ends += 1 }
}

func checkAppleRetryAudio() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    func buffer(_ sample: Float, frames: UInt32 = 1) -> AVAudioPCMBuffer {
        let value = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        value.frameLength = frames
        for index in 0..<Int(frames) { value.floatChannelData![0][index] = sample }
        return value
    }
    let router = AppleDictationAudioRouter(), first = AudioRequestSpy(), second = AudioRequestSpy()
    router.replace(first); router.append(buffer(1)); router.beginBuffering()
    let ephemeral = buffer(2); router.append(ephemeral); ephemeral.floatChannelData![0][0] = 99
    router.append(buffer(3)); router.replace(second); router.append(buffer(4))
    try require(first.samples == [1] && first.ends == 1, "Old request ends once when retry begins")
    try require(second.samples == [2, 3, 4], "Retry owns copied audio and flushes resumed speech in order")
    router.beginBuffering(); router.append(buffer(5)); router.replace(nil)
    let third = AudioRequestSpy(); router.replace(third)
    try require(third.samples.isEmpty, "Cancel drops pending retry audio")
    // Repeated overflow callbacks must not produce unbounded buffering or retries.
    final class Counter: @unchecked Sendable { var value = 0 }
    let counter = Counter(); router.onFailure = { _ in counter.value += 1 }
    router.beginBuffering()
    for _ in 0..<7 { router.append(buffer(0, frames: 16000)) }
    router.replace(third)
    try require(counter.value == 1 && third.samples.isEmpty, "Retry audio is bounded to five seconds and fails once if stalled")
    print("PASS: Apple retry audio copying, ordering, cancellation, bounded memory")
}
