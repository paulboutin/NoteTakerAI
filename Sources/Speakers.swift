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
    static func assign(_ transcript: [TranscriptSegment], turns: [SpeakerTurn]) -> [TranscriptSegment] {
        transcript.flatMap { segment -> [TranscriptSegment] in
            if segment.manualSpeaker == true { return [segment] }
            let relevant = turns.filter { $0.source == segment.source && $0.end >= segment.start - 0.7 && $0.start <= segment.end + 0.7 }
            guard let words = segment.words, !words.isEmpty,
                  words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) == segment.text else {
                var copy = segment
                copy.speakerID = bestSpeaker(start: segment.start, end: segment.end, turns: relevant)
                return [copy]
            }
            var groups: [TranscriptSegment] = []
            for word in words {
                let id = bestSpeaker(start: word.start, end: word.end, turns: relevant)
                if let last = groups.indices.last, groups[last].speakerID == id {
                    groups[last].end = max(groups[last].end, word.end)
                    groups[last].text += word.text
                    groups[last].words?.append(word)
                } else {
                    groups.append(TranscriptSegment(start: word.start, end: word.end, source: segment.source,
                                                    text: word.text, words: [word], speakerID: id))
                }
            }
            for index in groups.indices { groups[index].text = groups[index].text.trimmingCharacters(in: .whitespacesAndNewlines) }
            if groups.count == 1 { groups[0].id = segment.id }
            return groups
        }
    }

    private static func bestSpeaker(start: Double, end: Double, turns: [SpeakerTurn]) -> String? {
        var overlap: [String: Double] = [:]
        for turn in turns {
            overlap[turn.speakerID, default: 0] += max(0, min(end, turn.end) - max(start, turn.start))
        }
        if let best = overlap.max(by: { $0.value < $1.value }), best.value > 0 { return best.key }
        let midpoint = (start + end) / 2
        let nearest = turns.min { distance(midpoint, $0) < distance(midpoint, $1) }
        return nearest.flatMap { distance(midpoint, $0) <= 0.7 ? $0.speakerID : nil }
    }

    private static func distance(_ point: Double, _ turn: SpeakerTurn) -> Double {
        max(0, max(turn.start - point, point - turn.end))
    }
}
