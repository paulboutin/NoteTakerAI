import Foundation

struct TranscriptBlock: Identifiable, Equatable {
    var id: String
    var start: Double
    var end: Double
    var speakerID: String?
    var source: String
    var text: String
    var segmentIDs: [UUID]
}

/// Reading/export layout, independent of the recognizer's processing sections.
/// Original segments, word timings, manual corrections and voice labels stay intact.
enum TranscriptLayout {
    static let longPause: Double = 5

    static func blocks(from segments: [TranscriptSegment], links: [String: String] = [:],
                       turns: [SpeakerTurn] = [], pause: Double = longPause) -> [TranscriptBlock] {
        var result: [TranscriptBlock] = []
        func identity(_ id: String?) -> String? { id.map { links[$0] ?? $0 } }
        for segment in segments.sorted(by: { $0.start < $1.start }) {
            for piece in pieces(segment, pause: pause) {
                if let index = result.indices.last,
                   let speaker = identity(piece.speakerID), speaker == identity(result[index].speakerID),
                   piece.source == result[index].source,
                   piece.start - result[index].end < pause,
                   !turns.contains(where: { turn in
                       turn.source == piece.source && identity(turn.speakerID) != speaker &&
                       turn.start >= result[index].end && turn.end <= piece.start && turn.end > turn.start
                   }) {
                    result[index].text = join(result[index].text, piece.text)
                    result[index].end = max(result[index].end, piece.end)
                    if !result[index].segmentIDs.contains(segment.id) { result[index].segmentIDs.append(segment.id) }
                } else { result.append(piece) }
            }
        }
        return result
    }

    private static func pieces(_ segment: TranscriptSegment, pause: Double) -> [TranscriptBlock] {
        func block(index: Int, start: Double, end: Double, text: String) -> TranscriptBlock {
            TranscriptBlock(id: segment.id.uuidString + ":\(index)", start: start, end: end,
                            speakerID: segment.speakerID, source: segment.source, text: text,
                            segmentIDs: [segment.id])
        }
        guard let words = segment.words, !words.isEmpty,
              words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) == segment.text,
              words.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start }) else {
            return [block(index: 0, start: segment.start, end: segment.end, text: segment.text)]
        }
        var result: [TranscriptBlock] = []
        for word in words {
            if let last = result.indices.last, word.start - result[last].end < pause {
                result[last].text += word.text
                result[last].end = max(result[last].end, word.end)
            } else { result.append(block(index: result.count, start: word.start, end: word.end, text: word.text)) }
        }
        for index in result.indices { result[index].text = result[index].text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return result
    }

    private static func join(_ left: String, _ right: String) -> String {
        guard !left.isEmpty else { return right }
        guard !right.isEmpty else { return left }
        if left.last?.isWhitespace == true || right.first?.isWhitespace == true ||
            right.first.map({ ",.;:!?)]}…".contains($0) }) == true { return left + right }
        return left + " " + right
    }
}
