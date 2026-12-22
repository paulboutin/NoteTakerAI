import Foundation

enum DictationContinuation {
    static func combine(_ existing: String, with incoming: String) -> String {
        guard !existing.isEmpty else { return incoming }
        guard !incoming.isEmpty else { return existing }
        return existing + (existing.last?.isWhitespace == true ? "" : " ") + incoming
    }
}

enum DictationEngineChoice: String, CaseIterable, Identifiable {
    case whisper, apple
    var id: String { rawValue }
    var name: String { self == .whisper ? "Whisper Base" : "Apple Dictation (on-device)" }
}

enum AppleDictationFailure {
    static func isSilenceTimeout(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "kAFAssistantErrorDomain" && error.code == 1110
    }
    static func message(for error: Error) -> String {
        let error = error as NSError
        if error.domain == "kLSRErrorDomain" && error.code == 201 {
            return "Apple Dictation is disabled. Turn on System Settings → Keyboard → Dictation, then try again. Whisper Base works without that setting."
        }
        return "Apple Dictation stopped: \(error.localizedDescription) (\(error.domain), \(error.code))."
    }
}

/// Silence is recoverable. Back off only if the native service repeatedly fails
/// immediately, rather than spinning through recognition tasks at full speed.
struct AppleSilenceRetry {
    private var rapidFailures = 0
    mutating func delay(taskAge: TimeInterval) -> TimeInterval {
        if taskAge >= 1 { rapidFailures = 0; return 0 }
        rapidFailures = min(6, rapidFailures + 1)
        return min(2, 0.1 * pow(2, Double(rapidFailures - 1)))
    }
    mutating func madeProgress() { rapidFailures = 0 }
}

/// UTF-16 ranges match macOS Accessibility's text-range convention.
/// Revisions replace only the dictation span; they are never appended twice.
struct DictationInsertion {
    let original: String
    let selection: NSRange
    private(set) var expected: String
    private(set) var insertedLength: Int

    init(text: String, selection: NSRange) throws {
        guard selection.location >= 0, selection.length >= 0,
              selection.location <= (text as NSString).length,
              selection.length <= (text as NSString).length - selection.location else {
            throw AppError.message("The destination’s text selection is unavailable.")
        }
        original = text
        self.selection = selection
        expected = text
        insertedLength = selection.length
    }

    var replacementRange: NSRange { NSRange(location: selection.location, length: insertedLength) }

    func replacement(for text: String) -> String {
        guard !text.isEmpty else { return "" }
        let value = original as NSString
        let prefix = value.substring(to: selection.location)
        let suffix = value.substring(from: selection.location + selection.length)
        let beginsWord = text.first.map { $0.isLetter || $0.isNumber } == true
        let before = prefix.last.map { !$0.isWhitespace && !"([{\"“‘/".contains($0) } == true && beginsWord ? " " : ""
        let after = suffix.first.map { $0.isLetter || $0.isNumber } == true && text.last?.isWhitespace != true ? " " : ""
        return before + text + after
    }

    func composed(for text: String) -> String {
        (original as NSString).replacingCharacters(in: selection, with: replacement(for: text))
    }

    mutating func accept(_ text: String) {
        expected = composed(for: text)
        insertedLength = (replacement(for: text) as NSString).length
    }
}

struct DictationTranscript {
    private(set) var committed = ""
    private(set) var hypothesis = ""
    var text: String {
        [committed, hypothesis].filter { !$0.isEmpty }.joined(separator: " ")
    }
    mutating func update(_ text: String, final: Bool) {
        let revised = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some native tasks finish with an empty result after useful partials.
        // Keep the last received words rather than deleting them on Stop.
        if !revised.isEmpty { hypothesis = revised }
        else if !final { return }
        if final {
            committed = self.text
            hypothesis = ""
        }
    }
}

/// Apple's local recognizer can report a completed utterance through speech
/// metadata while isFinal remains false. Each native task owns just one editable
/// utterance, so resumed speech and delayed callbacks cannot replace earlier text.
struct AppleDictationTranscript {
    struct Update {
        var text: String
        var utteranceEnded: Bool
    }
    private var transcript = DictationTranscript()
    private var taskID = UUID()
    private var ended = false
    var text: String { transcript.text }

    mutating func beginTask() -> UUID {
        // Preserve the last useful hypothesis if a task was rotated without a
        // final callback. Normally its utterance has already been committed.
        if !ended { transcript.update("", final: true) }
        taskID = UUID(); ended = false
        return taskID
    }
    mutating func accept(_ text: String, task: UUID, final: Bool, speechDuration: Double?) -> Update? {
        guard task == taskID, !ended else { return nil }
        let metadataEnded = speechDuration.map { $0.isFinite && $0 > 0 } ?? false
        let boundary = final || metadataEnded
        transcript.update(text, final: boundary)
        ended = boundary
        return Update(text: transcript.text, utteranceEnded: boundary)
    }
    mutating func invalidate() -> UUID {
        taskID = UUID(); ended = true
        return taskID
    }
}
