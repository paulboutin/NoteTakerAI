import AVFoundation
import Foundation

struct WhisperDictationEvent: Decodable, Sendable {
    var type: String
    var text: String?
    var message: String?
    var inference_ms: Double?
    var delivery_ms: Double?
}

/// A single model process per dictation. No network, server, or model reload per phrase.
final class WhisperDictationWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private var cancelled = false
    private var completion: Task<Void, Never>?
    private let executable: URL
    private let model: URL
    private let log: URL

    init(resources: URL = Bundle.main.resourceURL!, log: URL) {
        executable = resources.appendingPathComponent("dictation-engine")
        model = resources.appendingPathComponent("ggml-base.en-q5_1.bin")
        self.log = log
    }

    func start(events: @escaping @Sendable (WhisperDictationEvent) async -> Void) async throws {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let startupDeadline = Task.detached {
                do { try await Task.sleep(nanoseconds: 20_000_000_000) }
                catch { return }
                self.cancel()
            }
            completion = Task.detached(priority: .utility) {
                defer { startupDeadline.cancel() }
                var waiting = true
                do {
                    try self.perform { event in
                        if event.type == "ready", waiting { waiting = false; startupDeadline.cancel(); ready.resume() }
                        Self.deliver(event, to: events)
                    }
                    if waiting { waiting = false; ready.resume(throwing: AppError.message("Whisper stopped before it finished loading. Details: \(self.log.path)")) }
                } catch {
                    if waiting { waiting = false; ready.resume(throwing: error) }
                    else { Self.deliver(WhisperDictationEvent(type: "error", message: error.localizedDescription), to: events) }
                }
                Self.deliver(WhisperDictationEvent(type: "exited"), to: events)
            }
        }
    }

    // Acknowledgement preserves the last result when Stop is awaiting process exit.
    // Only the detached reader waits; the UI and audio callback never do.
    private static func deliver(_ event: WhisperDictationEvent, to callback: @escaping @Sendable (WhisperDictationEvent) async -> Void) {
        let delivered = DispatchSemaphore(value: 0)
        Task { await callback(event); delivered.signal() }
        delivered.wait()
    }

    private func perform(events: (WhisperDictationEvent) -> Void) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              FileManager.default.fileExists(atPath: model.path) else {
            throw AppError.message("The local Whisper dictation engine is missing. Rebuild NoteTakerAI to restore it.")
        }
        let child = Process(), incoming = Pipe(), outgoing = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
        child.arguments = ["-n", "15", executable.path, model.path]
        child.qualityOfService = .utility
        var environment = ProcessInfo.processInfo.environment
        environment["VECLIB_MAXIMUM_THREADS"] = "1"; environment["OMP_NUM_THREADS"] = "1"
        child.environment = environment
        child.standardInput = incoming; child.standardOutput = outgoing
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let diagnostics = try FileHandle(forWritingTo: log)
        child.standardError = diagnostics
        // A helper crash must become a recoverable error, never SIGPIPE in the app.
        _ = fcntl(incoming.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        defer {
            try? diagnostics.close()
            try? incoming.fileHandleForWriting.close()
            try? outgoing.fileHandleForReading.close()
            lock.lock(); process = nil; input = nil; lock.unlock()
        }
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        do { try child.run(); process = child; input = incoming.fileHandleForWriting; lock.unlock() }
        catch { lock.unlock(); throw error }
        // Close parent copies so EOF is observable when the child exits.
        try? incoming.fileHandleForReading.close(); try? outgoing.fileHandleForWriting.close()
        var pending = Data()
        do {
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                // A POSIX pipe read returns as soon as any response is available;
                // Foundation's sized read can wait to fill its requested length.
                let count = Darwin.read(outgoing.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw AppError.message("Could not read the Whisper dictation response (\(errno)).")
                }
                let data = Data(bytes.prefix(count))
                pending.append(data)
                guard pending.count <= 65536 else { throw AppError.message("Invalid response from the Whisper dictation engine.") }
                while let newline = pending.firstIndex(of: 10) {
                    let line = pending.prefix(upTo: newline)
                    let event = try JSONDecoder().decode(WhisperDictationEvent.self, from: line)
                    pending.removeSubrange(...newline)
                    events(event)
                }
            }
        } catch { cancel(); child.waitUntilExit(); throw error }
        child.waitUntilExit()
        lock.lock(); let wasCancelled = cancelled; lock.unlock()
        if !wasCancelled && child.terminationStatus != 0 {
            throw AppError.message("Whisper dictation exited with code \(child.terminationStatus). Details: \(log.path)")
        }
    }

    /// Called serially by the microphone converter, never by its audio render tap.
    func append(_ samples: UnsafeBufferPointer<Float>) throws {
        lock.lock(); let handle = cancelled ? nil : input; lock.unlock()
        guard let handle else { throw CancellationError() }
        var offset = 0
        while offset < samples.count {
            let count = min(4096, samples.count - offset)
            var header = UInt32(count).littleEndian
            var packet = withUnsafeBytes(of: &header) { Data($0) }
            packet.append(UnsafeRawPointer(samples.baseAddress! + offset).assumingMemoryBound(to: UInt8.self), count: count * MemoryLayout<Float>.size)
            try handle.write(contentsOf: packet)
            offset += count
        }
    }
    func finishInput() throws {
        lock.lock(); let handle = input; input = nil; lock.unlock()
        if let handle {
            try handle.write(contentsOf: Data(repeating: 0, count: 4))
            try handle.close()
        }
    }
    func cancel() {
        lock.lock(); cancelled = true
        if let process, process.isRunning { process.terminate() }
        lock.unlock()
    }
    func wait() async { await completion?.value }
}

/// Copies the ephemeral tap buffer, converts on a serial utility queue, and caps
/// queued microphone work at two seconds even if the helper stops reading.
final class DictationMicrophoneRelay: @unchecked Sendable {
    private let queue = DispatchQueue(label: "NoteTakerAI.dictation-audio", qos: .utility)
    private let lock = NSLock()
    private var accepting = true, cancelled = false
    private var queuedFrames = 0
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let worker: WhisperDictationWorker
    private let failure: @Sendable (String) -> Void

    init(format: AVAudioFormat, worker: WhisperDictationWorker, failure: @escaping @Sendable (String) -> Void) throws {
        outputFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        guard let converter = AVAudioConverter(from: format, to: outputFormat) else { throw AppError.message("Could not convert the microphone to 16 kHz audio.") }
        self.converter = converter; self.worker = worker; self.failure = failure
    }
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard accepting else { lock.unlock(); return }
        guard queuedFrames + Int(buffer.frameLength) <= Int(buffer.format.sampleRate * 2) else {
            accepting = false; lock.unlock(); failure("Microphone processing fell behind. Dictation stopped; received text was kept."); return
        }
        queuedFrames += Int(buffer.frameLength); lock.unlock()
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            report("Could not allocate a microphone buffer."); return
        }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, destination) {
            if let fromData = from.mData, let toData = to.mData { memcpy(toData, fromData, Int(from.mDataByteSize)) }
        }
        queue.async {
            defer { self.lock.lock(); self.queuedFrames -= Int(copy.frameLength); self.lock.unlock() }
            self.lock.lock(); let cancelled = self.cancelled; self.lock.unlock()
            guard !cancelled else { return }
            do { try self.convert(copy) }
            catch { self.report("Could not process microphone audio: \(error.localizedDescription)") }
        }
    }
    private func convert(_ buffer: AVAudioPCMBuffer?) throws {
        let frames = buffer.map { Int(ceil(Double($0.frameLength) * 16000 / $0.format.sampleRate)) + 128 } ?? 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames)) else { throw AppError.message("Could not allocate a conversion buffer.") }
        var supplied = false
        repeat {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if let buffer, !supplied { supplied = true; inputStatus.pointee = .haveData; return buffer }
                inputStatus.pointee = buffer == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let error { throw error }
            if let samples = output.floatChannelData?[0], output.frameLength > 0 {
                try worker.append(UnsafeBufferPointer(start: samples, count: Int(output.frameLength)))
            }
            if status != .haveData || output.frameLength == 0 { break }
        } while true
    }
    func finish() {
        lock.lock(); accepting = false; lock.unlock()
        queue.async {
            do { try self.convert(nil); try self.worker.finishInput() }
            catch { self.report("Could not finish microphone audio: \(error.localizedDescription)") }
        }
    }
    private func report(_ message: String) {
        lock.lock()
        guard !cancelled else { lock.unlock(); return }
        cancelled = true; accepting = false; lock.unlock()
        failure(message); worker.cancel()
    }
    func cancel() { lock.lock(); accepting = false; cancelled = true; lock.unlock() }
}
