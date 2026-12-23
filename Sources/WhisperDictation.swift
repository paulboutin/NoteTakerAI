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
