import AVFoundation
import Foundation

private actor DictationEvents {
    var events: [WhisperDictationEvent] = []
    func append(_ event: WhisperDictationEvent) { events.append(event) }
    func snapshot() -> [WhisperDictationEvent] { events }
}

func checkWhisperDictation(project: URL, temporary: URL) async throws {
    let resources = temporary.appendingPathComponent("dictation-resources", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    for (name, source) in [("dictation-engine", ".build/dictation-engine"), ("ggml-base.en-q5_1.bin", "models/ggml-base.en-q5_1.bin")] {
        try FileManager.default.createSymbolicLink(at: resources.appendingPathComponent(name), withDestinationURL: project.appendingPathComponent(source))
    }
    let worker = WhisperDictationWorker(resources: resources, log: temporary.appendingPathComponent("dictation.log"))
    defer { worker.cancel() }
    let events = DictationEvents()
    try await worker.start { await events.append($0) }
    let input = try AVAudioFile(forReading: project.appendingPathComponent("vendor/whisper.cpp/samples/jfk.wav"))
    let original = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length))!
    try input.read(into: original)
    // Exercise the actual microphone converter with 48 kHz stereo input.
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let relay = try DictationMicrophoneRelay(format: format, worker: worker) { message in
        Task { await events.append(WhisperDictationEvent(type: "error", message: message)) }
    }
    let start = Date()
    let total = Int(original.frameLength) * 3
    var offset = 0
    while offset < total {
        let frames = min(1024, total - offset)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let sample = original.floatChannelData![0][(offset + i) / 3]
            buffer.floatChannelData![0][i] = sample; buffer.floatChannelData![1][i] = sample
        }
        relay.append(buffer); offset += frames
        try await Task.sleep(nanoseconds: 2_000_000)
    }
    relay.finish()
    let watchdog = Task { try? await Task.sleep(nanoseconds: 45_000_000_000); if !Task.isCancelled { worker.cancel() } }
    await worker.wait(); watchdog.cancel()
    let received = await events.snapshot()
    try require(!received.contains { $0.type == "error" }, "Live Whisper transport and audio conversion report no errors: \(received.compactMap(\.message))")
    let results = received.filter { $0.type == "result" }
    let text = results.compactMap(\.text).joined(separator: " ").lowercased()
    try require(results.count >= 2 && text.contains("fellow americans") && text.contains("country"), "Real Whisper recognizes converted microphone audio in multiple phrases")
    try require(results.last?.text?.lowercased().contains("country") == true, "Stop delivers the final unpaused phrase before completion")
    try require(received.last?.type == "exited" && received.contains { $0.type == "done" }, "Helper drains and exits cleanly")
    let delays = results.compactMap(\.inference_ms).map { String(format: "%.2f", $0 / 1000) }.joined(separator: ", ")
    print("PASS: real Whisper dictation, 48 kHz stereo conversion, final Stop flush, acknowledged results (\(String(format: "%.1f", Date().timeIntervalSince(start)))s total; phrase inference \(delays)s)")
    print(text)

    let cancelled = WhisperDictationWorker(resources: resources, log: temporary.appendingPathComponent("cancel-dictation.log"))
    try await cancelled.start { _ in }
    let cancellationStart = Date(); cancelled.cancel(); await cancelled.wait()
    try require(Date().timeIntervalSince(cancellationStart) < 3, "Cancelling dictation promptly releases the helper/model")
    print("PASS: dictation helper cancellation and model release")
}
