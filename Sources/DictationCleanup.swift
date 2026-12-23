import Foundation

enum DictationCleanupMode: String, CaseIterable {
    case off, speech, grammar

    static let key = "dictationCleanupMode"
    static func preference(in defaults: UserDefaults = .standard) -> Self {
        if let value = defaults.string(forKey: key), let mode = Self(rawValue: value) { return mode }
        return defaults.bool(forKey: "dictationCleanupEnabled") ? .grammar : .off
    }

    var title: String {
        switch self {
        case .off: return "Keep Original"
        case .speech: return "Polish Speech"
        case .grammar: return "Polish Speech + Grammar"
        }
    }

    func clean(_ incoming: String, after prefix: String, worker: DictationCleanupWorker) async throws -> String {
        guard self != .off else { return DictationContinuation.combine(prefix, with: incoming) }
        try DictationCleanupPolicy.checkSize(incoming)
        let polished = SpeechPolish.apply(incoming)
        guard !polished.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return DictationContinuation.combine(prefix, with: incoming)
        }
        let edited = self == .grammar ? try await worker.run(polished) : polished
        return DictationContinuation.combine(prefix, with: edited)
    }
}

enum DictationCleanupPolicy {
    static func checkSize(_ text: String) throws {
        guard text.utf8.count <= 12000 else {
            throw AppError.message("This dictation is too long for the lightweight cleanup pass. Original text kept.")
        }
    }

    static func chunks(_ text: String) throws -> [String] {
        try checkSize(text)
        var remaining = text.trimmingCharacters(in: .whitespacesAndNewlines), result: [String] = []
        while !remaining.isEmpty {
            if remaining.utf8.count <= 1200 { result.append(remaining); break }
            var end = remaining.startIndex, bytes = 0
            while end < remaining.endIndex, bytes + remaining[end].utf8.count <= 1200 {
                bytes += remaining[end].utf8.count; end = remaining.index(after: end)
            }
            let prefix = remaining[..<end]
            // Prefer a sentence boundary; never split a word into two AI requests.
            let sentence = prefix.indices.last { index in
                ".!?\n".contains(prefix[index]) && prefix.distance(from: prefix.startIndex, to: index) > 500 &&
                (remaining.index(after: index) == remaining.endIndex || remaining[remaining.index(after: index)].isWhitespace)
            }.map { remaining.index(after: $0) }
            guard let cut = sentence ?? prefix.lastIndex(where: \.isWhitespace) else {
                throw AppError.message("The dictated text contains a word too long to clean up safely. Original text kept.")
            }
            result.append(String(remaining[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines))
            remaining = String(remaining[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    /// Reject obvious summaries, answers, truncation, and changed numeric details.
    /// This is a guard against gross drift, not a guarantee of semantic accuracy.
    static func validate(_ output: String, original: String) throws -> String {
        let value = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("<|"), value.count <= max(100, original.count * 2),
              value.count >= original.count / 3 else { throw invalid() }
        func matches(_ text: String, _ pattern: String) -> [String] {
            let regex = try! NSRegularExpression(pattern: pattern)
            let source = text as NSString
            return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range).lowercased() }
        }
        guard matches(value, #"\d+(?:[.,:]\d+)*"#) == matches(original, #"\d+(?:[.,:]\d+)*"#) else { throw invalid() }
        let negatives = #"\b(?:no|not|never|neither|nor|without|cannot|can't|cant|don't|dont|doesn't|doesnt|didn't|didnt|won't|wont|wouldn't|wouldnt|shouldn't|shouldnt|isn't|isnt|aren't|arent|wasn't|wasnt|weren't|werent|haven't|havent|hasn't|hasnt|hadn't|hadnt|mustn't|mustnt)\b"#
        guard matches(value.replacingOccurrences(of: "’", with: "'"), negatives).count ==
                matches(original.replacingOccurrences(of: "’", with: "'"), negatives).count else { throw invalid() }
        let fillers: Set<String> = ["uh", "um", "erm", "hmm", "like"]
        let words = Set(matches(original, #"[\p{L}']{3,}"#)).subtracting(fillers)
        let edited = Set(matches(value, #"[\p{L}']{3,}"#))
        guard words.isEmpty || Double(words.intersection(edited).count) / Double(words.count) >= 0.55 else { throw invalid() }
        return value
    }
    private static func invalid() -> AppError {
        .message("Cleanup changed too much or returned incomplete text. Original text kept.")
    }
}

/// Loads only after Stop; one CPU thread, no GPU, network, or idle server.
/// A separate cancellable process keeps model memory out of the app after cleanup.
final class DictationCleanupWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private let executable: URL, model: URL
    init(resources: URL = Bundle.main.resourceURL!) {
        executable = resources.appendingPathComponent("dictation-cleanup")
        model = resources.appendingPathComponent("qwen2.5-0.5b-instruct-q4_k_m.gguf")
    }
    func run(_ text: String) async throws -> String {
        let chunks = try DictationCleanupPolicy.chunks(text)
        guard !chunks.isEmpty else { return text }
        return try await withTaskCancellationHandler(operation: {
            let deadline = Task.detached {
                do { try await Task.sleep(nanoseconds: 90_000_000_000) } catch { return }
                self.cancel()
            }
            defer { deadline.cancel() }
            return try await Task.detached(priority: .utility) { try self.perform(chunks) }.value
        }, onCancel: { self.cancel() })
    }
    private func perform(_ chunks: [String]) throws -> String {
        guard FileManager.default.isExecutableFile(atPath: executable.path), FileManager.default.fileExists(atPath: model.path) else {
            throw AppError.message("The local cleanup engine is missing. Original text kept.")
        }
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = executable; child.arguments = [model.path]
        // The user is waiting for this edit. Avoid macOS background disk-I/O
        // throttling on model loading; the helper still enforces nice 10 and one CPU thread.
        child.qualityOfService = .userInitiated
        child.standardInput = input; child.standardOutput = output; child.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        defer {
            try? input.fileHandleForWriting.close(); try? output.fileHandleForReading.close()
            lock.lock(); process = nil; lock.unlock()
        }
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        do { try child.run(); process = child; lock.unlock() } catch { lock.unlock(); throw error }
        try? input.fileHandleForReading.close(); try? output.fileHandleForWriting.close()
        do {
            try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(Request(texts: chunks)))
            try input.fileHandleForWriting.close()
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                if count == 0 { break }
                if count < 0 { if errno == EINTR { continue }; throw AppError.message("Could not read cleanup output. Original text kept.") }
                data.append(contentsOf: buffer.prefix(count))
                guard data.count <= 128 * 1024 else { throw AppError.message("Cleanup output was too long. Original text kept.") }
            }
            child.waitUntilExit()
            lock.lock(); let stopped = cancelled; lock.unlock()
            guard !stopped else { throw CancellationError() }
            guard child.terminationStatus == 0 else { throw AppError.message("Local cleanup could not finish. Original text kept.") }
            let response = try JSONDecoder().decode(Request.self, from: data)
            guard response.texts.count == chunks.count else { throw AppError.message("Cleanup returned incomplete text. Original text kept.") }
            return try zip(response.texts, chunks).map { try DictationCleanupPolicy.validate($0, original: $1) }.joined(separator: "\n\n")
        } catch {
            cancel(); child.waitUntilExit(); throw error
        }
    }
    private struct Request: Codable { let texts: [String] }
    func cancel() {
        lock.lock(); cancelled = true
        let child = process
        if let child, child.isRunning { child.terminate() }
        lock.unlock()
        // Also bound cancellation if a native backend ignores SIGTERM.
        if let child {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                self.lock.lock(); defer { self.lock.unlock() }
                if self.process === child, child.isRunning { kill(child.processIdentifier, SIGKILL) }
            }
        }
    }
}
