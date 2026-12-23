import Foundation

struct SpeakerEnginePaths {
    var executable: URL
    var segmentation: URL
    var embedding: URL
    var isReady: Bool {
        FileManager.default.isExecutableFile(atPath: executable.path) &&
        [segmentation, embedding].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }
    static var bundled: SpeakerEnginePaths {
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        return SpeakerEnginePaths(executable: resources.appendingPathComponent("speaker-detector"),
                                  segmentation: resources.appendingPathComponent("segmentation.int8.onnx"),
                                  embedding: resources.appendingPathComponent("speaker-embedding.onnx"))
    }
}

extension Session {
    /// Upgrade the previous full-text editor without dropping the user's corrections.
    /// Keep the exact old text and original timed passages as backups in the manifest.
    mutating func migrateLegacyEdits() {
        guard let editedText else { return }
        legacyEditedTextBackup = editedText
        if originalTranscript == nil { originalTranscript = transcript }
        let regex = try! NSRegularExpression(pattern: #"(?m)^\[(\d{2,}):(\d{2}):(\d{2})\] ([^:\n]+): ?"#)
        let text = editedText as NSString
        let matches = regex.matches(in: editedText, range: NSRange(location: 0, length: text.length))
        if matches.first?.range.location == 0 {
            var passages: [TranscriptSegment] = []
            for (index, match) in matches.enumerated() {
                let seconds = (Int(text.substring(with: match.range(at: 1))) ?? 0) * 3600 +
                    (Int(text.substring(with: match.range(at: 2))) ?? 0) * 60 + (Int(text.substring(with: match.range(at: 3))) ?? 0)
                let source = text.substring(with: match.range(at: 4))
                let end = index + 1 < matches.count ? matches[index + 1].range.location : text.length
                let body = text.substring(with: NSRange(location: match.range.upperBound, length: end - match.range.upperBound))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let original = transcript.first { Int($0.start) == seconds && $0.source == source }
                passages.append(TranscriptSegment(id: original?.id ?? UUID(), start: original?.start ?? Double(seconds),
                                                  end: original?.end ?? Double(seconds), source: source, text: body))
            }
            for index in passages.indices where passages[index].end <= passages[index].start {
                passages[index].end = index + 1 < passages.count ? passages[index + 1].start : max(duration, passages[index].start)
            }
            transcript = passages
        } else {
            // Unstructured custom text remains intact as one manually editable passage.
            transcript = [TranscriptSegment(start: 0, end: duration, source: tracks.first?.label ?? "Microphone", text: editedText)]
        }
        self.editedText = nil
    }
}

struct DetectedSpeakers: Decodable {
    struct Turn: Decodable { var start: Double; var end: Double; var speaker: Int }
    struct Voice: Decodable { var speaker: Int; var embedding: [Double] }
    var turns: [Turn]
    var voices: [Voice]
}

struct SpeakerDetection {
    var turns: [SpeakerTurn]
    var embeddings: [String: [Double]]
}

/// Session-local matching only: vectors are discarded when processing finishes.
/// Local speaker numbers can change in each two-minute section; embeddings join them.
struct SpeakerRegistry {
    private var prototypes: [String: [Double]] = [:]
    private var knownIDs = Set<String>()
    private var observed: [String: [Double]] = [:]
    private var observationCounts: [String: Int] = [:]
    private var nextID = 1
    init(knownVoices: [String: [Double]] = [:]) {
        prototypes = knownVoices
        knownIDs = Set(knownVoices.keys)
    }
    var embeddings: [String: [Double]] { observed }

    mutating func map(_ detected: DetectedSpeakers, maximum: Int = 0) -> [Int: String] {
        let ordered = detected.voices.sorted { lhs, rhs in
            (detected.turns.first { $0.speaker == lhs.speaker }?.start ?? 0) <
            (detected.turns.first { $0.speaker == rhs.speaker }?.start ?? 0)
        }
        var result: [Int: String] = [:]
        var used = Set<String>()
        // Match strongest pairs first rather than depending on arbitrary local cluster IDs.
        let pairs = ordered.flatMap { voice in
            prototypes.map { (voice.speaker, $0.key, Self.cosine(voice.embedding, $0.value)) }
        }.sorted { $0.2 > $1.2 }
        for (local, global, score) in pairs where score >= (knownIDs.contains(global) ? 0.60 : 0.65) {
            if knownIDs.contains(global) {
                let runnerUp = pairs.filter { $0.0 == local && $0.1 != global && knownIDs.contains($0.1) }.map(\.2).max() ?? -1
                if score - runnerUp < 0.12 { continue }
            }
            if result[local] == nil && !used.contains(global) { result[local] = global; used.insert(global) }
        }
        for voice in ordered where result[voice.speaker] == nil {
            let available = prototypes.filter { !used.contains($0.key) }
            let candidates = available.isEmpty ? prototypes : available
            if knownIDs.isEmpty, maximum > 0, prototypes.count >= maximum,
               let best = candidates.max(by: { Self.cosine(voice.embedding, $0.value) < Self.cosine(voice.embedding, $1.value) }) {
                result[voice.speaker] = best.key
                used.insert(best.key)
            } else {
                let id = "speaker-\(nextID)"
                nextID += 1
                result[voice.speaker] = id
                prototypes[id] = voice.embedding
                used.insert(id)
            }
        }
        for voice in ordered {
            guard let id = result[voice.speaker], !voice.embedding.isEmpty else { continue }
            let count = observationCounts[id, default: 0]
            if let old = observed[id], old.count == voice.embedding.count {
                observed[id] = zip(old, voice.embedding).map { ($0 * Double(count) + $1) / Double(count + 1) }
            } else { observed[id] = voice.embedding }
            observationCounts[id] = count + 1
            if let old = prototypes[id], old.count == voice.embedding.count, !old.isEmpty {
                prototypes[id] = zip(old, voice.embedding).map { $0 * 0.75 + $1 * 0.25 }
            } else { prototypes[id] = voice.embedding }
        }
        return result
    }

    static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        guard !a.isEmpty, a.count == b.count else { return -1 }
        let dot = zip(a,b).reduce(0.0) { $0 + $1.0 * $1.1 }
        let norm = sqrt(a.reduce(0) { $0 + $1*$1 } * b.reduce(0) { $0 + $1*$1 })
        return norm > 0 ? dot / norm : -1
    }
}

enum SpeakerAlignment {
    private struct Attribution {
        var speaker: String?
        var uncertain: Bool
        var nearby: Set<String>
    }
    private struct TimedWord {
        let word: TranscriptWord
        let evidence: Attribution
        let segment: Int
        var endsSentence: Bool {
            let trimmed = word.text.trimmingCharacters(in: CharacterSet(charactersIn: "\"’”')]} "))
            return trimmed.last.map { ".?!…".contains($0) } ?? false
        }
        var token: String { word.text.lowercased().trimmingCharacters(in: .alphanumerics.inverted) }
    }

    // A pause, a clear voice change, a short reply, or a manual edit outweighs
    // grammar. Only reconsider words whose acoustic evidence is weak or tied.
    private static let replies: Set<String> = [
        "yes", "no", "yeah", "yep", "nope", "right", "sure", "okay", "ok", "thanks",
        "absolutely", "exactly", "wait", "sorry", "really", "wow", "oh", "uh", "hmm", "mhm"
    ]
    private static let connectors: Set<String> = [
        "a", "an", "the", "of", "to", "for", "with", "in", "on", "from", "and", "or", "that", "my", "your", "our"
    ]

    static func assign(_ transcript: [TranscriptSegment], turns: [SpeakerTurn]) -> [TranscriptSegment] {
        let bySource = Dictionary(grouping: turns, by: \.source)
        var output: [TranscriptSegment] = []
        var sequence: [TimedWord] = []

        func flush() {
            guard !sequence.isEmpty else { return }
            var groups: [TranscriptSegment] = []
            var previousIndex: Int?
            for index in sequence.indices {
                let item = sequence[index], word = item.word
                let speaker = contextualSpeaker(at: index, in: sequence)
                if let last = groups.indices.last, previousIndex == item.segment, groups[last].speakerID == speaker {
                    groups[last].end = max(groups[last].end, word.end)
                    groups[last].text += word.text
                    groups[last].words?.append(word)
                } else {
                    let original = transcript[item.segment]
                    groups.append(TranscriptSegment(id: previousIndex == item.segment ? UUID() : original.id,
                                                    start: word.start, end: word.end, source: original.source,
                                                    text: word.text, words: [word], speakerID: speaker))
                }
                previousIndex = item.segment
            }
            for index in groups.indices {
                groups[index].text = groups[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            output.append(contentsOf: groups)
            sequence.removeAll(keepingCapacity: true)
        }

        for (index, segment) in transcript.enumerated() {
            if segment.manualSpeaker == true {
                flush()
                output.append(segment)
                continue
            }
            let relevant = (bySource[segment.source] ?? []).filter { $0.end >= segment.start - 0.7 && $0.start <= segment.end + 0.7 }
            guard let words = segment.words, !words.isEmpty,
                  words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) == segment.text else {
                flush()
                var copy = segment
                copy.speakerID = attribution(start: segment.start, end: segment.end, turns: relevant).speaker
                output.append(copy)
                continue
            }
            if let last = sequence.last, transcript[last.segment].source != segment.source { flush() }
            for word in words {
                let evidence = attribution(start: word.start, end: word.end, turns: relevant)
                sequence.append(TimedWord(word: word, evidence: evidence, segment: index))
            }
        }
        flush()
        return output
    }

    private static func contextualSpeaker(at index: Int, in words: [TimedWord]) -> String? {
        let item = words[index], current = item.evidence.speaker
        guard item.evidence.uncertain, current != nil, !replies.contains(item.token) else { return current }
        let before = index > 0 ? words[index - 1] : nil
        let after = index + 1 < words.count ? words[index + 1] : nil
        let left = before.flatMap { item.word.start - $0.word.end <= 0.45 ? $0 : nil }
        let right = after.flatMap { $0.word.start - item.word.end <= 0.45 ? $0 : nil }
        if let left, !left.endsSentence, let speaker = left.evidence.speaker,
           item.evidence.nearby.contains(speaker), !left.evidence.uncertain {
            if item.endsSentence || right?.evidence.speaker == speaker || connectors.contains(left.token) {
                return speaker
            }
        }
        if left?.endsSentence == true, !item.endsSentence, let right, !right.evidence.uncertain,
           let speaker = right.evidence.speaker, item.evidence.nearby.contains(speaker) {
            return speaker
        }
        return current
    }

    private static func attribution(start: Double, end: Double, turns: [SpeakerTurn]) -> Attribution {
        var overlap: [String: Double] = [:]
        var nearby = Set<String>()
        let midpoint = (start + end) / 2
        var nearest: String?
        var distance = 0.7
        for turn in turns {
            let gap = max(0, turn.start - end, start - turn.end)
            if gap <= 0.25 { nearby.insert(turn.speakerID) }
            let delta = max(0, turn.start - midpoint, midpoint - turn.end)
            if delta < distance || (nearest == nil && delta == distance) {
                nearest = turn.speakerID
                distance = delta
            }
            let seconds = min(end, turn.end) - max(start, turn.start)
            if seconds > 0 { overlap[turn.speakerID, default: 0] += seconds }
        }
        let ranked = overlap.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        guard let best = ranked.first else { return Attribution(speaker: nearest, uncertain: true, nearby: nearby) }
        let other = ranked.dropFirst().first?.value ?? 0
        let duration = max(0.01, end - start)
        return Attribution(speaker: best.key, uncertain: best.value < duration * 0.55 || best.value - other < duration * 0.25,
                           nearby: nearby)
    }
}
