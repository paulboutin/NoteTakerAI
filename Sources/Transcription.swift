import AVFoundation
import Foundation

struct EnginePaths {
    var executable: URL
    var model: URL
    var isReady: Bool {
        FileManager.default.isExecutableFile(atPath: executable.path) && FileManager.default.fileExists(atPath: model.path)
    }
    static var bundled: EnginePaths {
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        return EnginePaths(executable: resources.appendingPathComponent("whisper-cli"), model: resources.appendingPathComponent("ggml-base.en-q5_1.bin"))
    }
}

/// One low-priority CPU process at a time; audio is split on disk rather than loaded whole.
final class TranscriptionWorker: @unchecked Sendable {
    private let paths: EnginePaths
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    let chunkSeconds: Double

    init(paths: EnginePaths, chunkSeconds: Double = 120) {
        self.paths = paths
        self.chunkSeconds = chunkSeconds
    }

    func cancel() {
        lock.lock()
        cancelled = true
        if let process, process.isRunning { process.terminate() }
        lock.unlock()
    }

    func checkCancellation() throws {
        lock.lock()
        let value = cancelled
        lock.unlock()
        if value { throw CancellationError() }
    }

    func run(session: Session, directory: URL, turns: [SpeakerTurn] = [],
             progress: @escaping @Sendable (Double, Double, [TranscriptSegment]) -> Void) async throws -> [TranscriptSegment] {
        try await withTaskCancellationHandler(operation: {
            try await Task.detached(priority: .utility) {
                try self.perform(session: session, directory: directory, turns: turns, progress: progress)
            }.value
        }, onCancel: { self.cancel() })
    }

    func identifySpeakers(paths: SpeakerEnginePaths, session: Session, directory: URL, count: Int,
                          progress: @escaping @Sendable (Double, Double) -> Void) async throws -> [SpeakerTurn] {
        try await detectVoices(paths: paths, session: session, directory: directory, count: count, progress: progress).turns
    }

    func detectVoices(paths: SpeakerEnginePaths, session: Session, directory: URL, count: Int,
                      knownVoices: [String: [Double]] = [:],
                      progress: @escaping @Sendable (Double, Double) -> Void) async throws -> SpeakerDetection {
        try await withTaskCancellationHandler(operation: {
            try await Task.detached(priority: .utility) {
                try self.performSpeakerDetection(paths: paths, session: session, directory: directory, count: count, knownVoices: knownVoices, progress: progress)
            }.value
        }, onCancel: { self.cancel() })
    }

    private func performSpeakerDetection(paths: SpeakerEnginePaths, session: Session, directory: URL, count: Int,
                                         knownVoices: [String: [Double]], progress: @Sendable (Double, Double) -> Void) throws -> SpeakerDetection {
        guard paths.isReady else { throw AppError.message("The local speaker models are missing. Run scripts/build.sh to restore them.") }
        let inputs = try audioInputs(session: session, directory: directory)
        let total = inputs.reduce(0.0) { $0 + Double($1.1.length) / 16000 }
        guard total > 0 else { throw AppError.message("This recording has no audio to identify speakers.") }
        let scratch = directory.appendingPathComponent(".speakers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var done = 0.0
        var result: [SpeakerTurn] = []
        var registry = SpeakerRegistry(knownVoices: knownVoices)
        for (track, input) in inputs {
            while input.framePosition < input.length {
                try checkCancellation()
                let start = Double(input.framePosition) / 16000
                let frames = min(AVAudioFramePosition(min(chunkSeconds, 120) * 16000), input.length - input.framePosition)
                progress(done, total)
                let wav = scratch.appendingPathComponent("section.wav")
                try? FileManager.default.removeItem(at: wav)
                if try writeChunk(from: input, frames: frames, to: wav) {
                    let output = scratch.appendingPathComponent("speakers.json")
                    // On multiple tracks a person may be the only voice on their own mic;
                    // forcing the total count onto every track would invent extra voices.
                    let localCount = inputs.count == 1 ? count : 0
                    try execute(arguments: [paths.executable.path, paths.segmentation.path, paths.embedding.path,
                                            wav.path, String(localCount), output.path], log: directory.appendingPathComponent("speakers.log"))
                    let detected = try JSONDecoder().decode(DetectedSpeakers.self, from: Data(contentsOf: output))
                    let ids = registry.map(detected, maximum: count)
                    for turn in detected.turns {
                        guard turn.start.isFinite, turn.end.isFinite, turn.end > turn.start,
                              let id = ids[turn.speaker] else { continue }
                        let length = Double(frames) / 16000
                        result.append(SpeakerTurn(start: start + track.offset + max(0, min(length, turn.start)),
                                                  end: start + track.offset + max(0, min(length, turn.end)),
                                                  source: track.label, speakerID: id))
                    }
                }
                done += Double(frames) / 16000
                progress(done, total)
            }
        }
        try checkCancellation()
        let used = Set(result.map(\.speakerID))
        return SpeakerDetection(turns: result.sorted { $0.start < $1.start }, embeddings: registry.embeddings.filter { used.contains($0.key) })
    }

    private func audioInputs(session: Session, directory: URL) throws -> [(AudioTrack, AVAudioFile)] {
        guard !session.tracks.isEmpty else { throw AppError.message("This session has no audio tracks.") }
        return try session.tracks.map { track in
            guard !track.filename.contains("/"), !track.filename.contains("..") else { throw AppError.message("Invalid audio filename.") }
            let file = try AVAudioFile(forReading: directory.appendingPathComponent(track.filename))
            guard file.processingFormat.channelCount == 1, file.processingFormat.sampleRate == 16000 else {
                throw AppError.message("Expected 16 kHz mono audio in \(track.filename). Original audio was kept.")
            }
            return (track, file)
        }
    }

    private func perform(session: Session, directory: URL, turns: [SpeakerTurn],
                         progress: @Sendable (Double, Double, [TranscriptSegment]) -> Void) throws -> [TranscriptSegment] {
        guard paths.isReady else { throw AppError.message("The local transcription engine or model is missing. Run scripts/build.sh to restore them.") }
        let scratch = directory.appendingPathComponent(".transcription-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let inputs = try audioInputs(session: session, directory: directory)
        let total = inputs.reduce(0.0) { $0 + Double($1.1.length) / 16000 }
        guard total > 0 else { throw AppError.message("The recording is empty. Check your microphone input and try again.") }
        var done = 0.0
        var segments: [TranscriptSegment] = []
        let wav = scratch.appendingPathComponent("chunk.wav")
        let prefix = scratch.appendingPathComponent("result")
        let json = prefix.appendingPathExtension("json")
        let log = directory.appendingPathComponent("transcription.log")
        for (track, file) in inputs {
            let plan = SpeechPlan(turns: turns, source: track.label)
            func recognize(frames: AVAudioFramePosition, retry: Bool) throws -> [TranscriptSegment] {
                try checkCancellation()
                let offset = track.offset + Double(file.framePosition) / 16000
                try? FileManager.default.removeItem(at: wav)
                guard try writeChunk(from: file, frames: frames, to: wav) else { return [] }
                try? FileManager.default.removeItem(at: json)
                try invoke(wav: wav, prefix: prefix, log: log, retry: retry)
                return try Self.readSegments(at: json, offset: offset, duration: Double(frames) / 16000,
                                             source: track.label, requireConfidence: retry)
            }
            while file.framePosition < file.length {
                try checkCancellation()
                let start = Double(file.framePosition) / 16000 + track.offset
                var frames = min(max(1, AVAudioFramePosition(chunkSeconds * 16000)), file.length - file.framePosition)
                if file.framePosition + frames < file.length {
                    let cut = plan.boundary(start: start, limit: start + Double(frames) / 16000)
                    frames = min(frames, max(1, AVAudioFramePosition(((cut - start) * 16000).rounded())))
                }
                progress(done, total, segments)
                var chunk = try recognize(frames: frames, retry: false)
                let resume = file.framePosition
                let end = track.offset + Double(resume) / 16000
                for window in plan.retries(start: start, end: end, transcript: chunk) {
                    let lower = AVAudioFramePosition(((window.lowerBound - track.offset) * 16000).rounded())
                    let upper = AVAudioFramePosition(((window.upperBound - track.offset) * 16000).rounded())
                    guard lower >= 0, upper <= resume, upper > lower else { continue }
                    file.framePosition = lower
                    defer { file.framePosition = resume }
                    do {
                        let extra = try recognize(frames: upper - lower, retry: true)
                        if SpeechPlan.plausible(extra, in: window, existing: chunk) { chunk.append(contentsOf: extra) }
                    } catch {
                        // A supplementary decode must not discard the full transcription.
                        try checkCancellation()
                    }
                }
                segments.append(contentsOf: chunk.sorted { $0.start < $1.start })
                done += Double(frames) / 16000
                progress(done, total, segments)
            }
        }
        try checkCancellation()
        return segments.sorted { $0.start < $1.start }
    }

    private func writeChunk(from input: AVAudioFile, frames: AVAudioFramePosition, to url: URL) throws -> Bool {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
                                     AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                     AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let output = try AVAudioFile(forWriting: url, settings: settings, commonFormat: input.processingFormat.commonFormat,
                                     interleaved: input.processingFormat.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192) else {
            throw AppError.message("Could not allocate the audio conversion buffer.")
        }
        var remaining = frames
        var signal = false
        while remaining > 0 {
            try checkCancellation()
            try input.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, 8192)))
            guard buffer.frameLength > 0 else { throw AppError.message("Audio ended unexpectedly. Original recording was kept.") }
            if !signal, let samples = buffer.floatChannelData?[0] {
                signal = (0..<Int(buffer.frameLength)).contains { abs(samples[$0]) > 0.00001 }
            }
            try output.write(from: buffer)
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
        return signal
    }

    private func invoke(wav: URL, prefix: URL, log: URL, retry: Bool) throws {
        try execute(arguments: [paths.executable.path, "-m", paths.model.path, "-f", wav.path,
                                "-l", "en", "-t", "1", "-p", "1", "-bs", retry ? "3" : "1", "-bo", "1", "-ng", "-sns", "-ojf", "-of", prefix.path], log: log)
    }

    private func execute(arguments: [String], log: URL) throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
        child.arguments = ["-n", "15"] + arguments
        // macOS background QoS also heavily throttles disk I/O. Utility + nice keeps
        // the UI/call responsive without stretching a short recording into minutes.
        child.qualityOfService = .utility
        var environment = ProcessInfo.processInfo.environment
        environment["VECLIB_MAXIMUM_THREADS"] = "1"
        environment["OMP_NUM_THREADS"] = "1"
        child.environment = environment
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        child.standardOutput = handle
        child.standardError = handle
        defer { try? handle.close() }
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        do { try child.run(); process = child; lock.unlock() }
        catch { lock.unlock(); throw error }
        child.waitUntilExit()
        lock.lock()
        process = nil
        lock.unlock()
        try checkCancellation()
        guard child.terminationStatus == 0 else {
            throw AppError.message("Local processing failed (exit \(child.terminationStatus)). Your recording is safe. Details: \(log.path)")
        }
    }

    static func readSegments(at url: URL, offset: Double, duration: Double, source: String, requireConfidence: Bool = false) throws -> [TranscriptSegment] {
        struct Response: Decodable {
            struct Item: Decodable {
                struct Offsets: Decodable { var from: Double; var to: Double }
                struct Token: Decodable { var text: String; var offsets: Offsets?; var id: Int; var p: Double? }
                var offsets: Offsets
                var text: String
                var tokens: [Token]?
            }
            var transcription: [Item]
        }
        let response = try JSONDecoder().decode(Response.self, from: Data(contentsOf: url))
        if requireConfidence {
            for item in response.transcription {
                let tokens = (item.tokens ?? []).filter { $0.id < 50256 && $0.text.contains { $0.isLetter || $0.isNumber } }
                guard !tokens.isEmpty, tokens.reduce(0.0, { $0 + ($1.p ?? 0) }) / Double(tokens.count) >= 0.65 else { return [] }
            }
        }
        return response.transcription.compactMap { item in
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let start = max(0, min(duration, item.offsets.from / 1000))
            let end = max(start, min(duration, item.offsets.to / 1000))
            var words: [TranscriptWord] = []
            for token in item.tokens ?? [] where token.id < 50256 && !token.text.isEmpty {
                guard let timing = token.offsets else { continue }
                let wordStart = offset + max(start, min(end, timing.from / 1000))
                let word = TranscriptWord(start: wordStart,
                                          end: max(wordStart, offset + max(start, min(end, timing.to / 1000))), text: token.text)
                if let last = words.indices.last, token.text.first?.isWhitespace != true {
                    words[last].text += word.text
                    words[last].end = max(words[last].end, word.end)
                } else { words.append(word) }
            }
            return TranscriptSegment(start: offset + start, end: offset + end, source: source, text: text,
                                     words: words.isEmpty ? nil : words)
        }
    }
}
