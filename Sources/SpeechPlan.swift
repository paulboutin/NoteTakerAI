import Foundation

/// Detector times and transcript times are on the session clock, including track offsets.
/// Never trim the main transcription to detected speech. The detector can miss quiet words.
struct SpeechPlan {
    let turns: [SpeakerTurn]

    init(turns: [SpeakerTurn], source: String) {
        self.turns = turns.filter { $0.source == source && $0.end > $0.start }.sorted { $0.start < $1.start }
    }

    /// Cut near a natural pause instead of in the middle of a voice. Overlapping turns
    /// count as one continuous interval. Leave room for the tail of the preceding word.
    func boundary(start: Double, limit: Double) -> Double {
        let earliest = limit - min(12, (limit - start) * 0.2)
        var last = earliest
        var best = limit
        for turn in turns where turn.end > earliest {
            if turn.start > limit { break }
            if turn.start - last >= 0.40 { best = (turn.start + last) / 2 }
            last = max(last, turn.end)
        }
        return last <= limit - 0.2 ? limit : best
    }

    /// Retry only entire turns with no transcript, never a region containing edits or
    /// competing voices. Keep this extra work bounded, even on noisy input.
    func retries(start: Double, end: Double, transcript: [TranscriptSegment]) -> [Range<Double>] {
        let local = turns.filter { $0.end > start && $0.start < end }
        var windows: [Range<Double>] = []
        var priorEnd = start
        for (index, turn) in local.enumerated() {
            let before = priorEnd
            priorEnd = max(priorEnd, turn.end)
            guard turn.start >= start, turn.end <= end, (0.55...12).contains(turn.end - turn.start) else { continue }
            let after = index + 1 < local.count ? local[index + 1].start : end
            guard before <= turn.start, turn.end <= after else { continue }
            // Divide the available silence so adjacent retries never share samples.
            var lower = max((before + turn.start) / 2, turn.start - 0.18)
            var upper = min((turn.end + after) / 2, turn.end + 0.18)
            var covered = false
            for segment in transcript where segment.source == turn.source {
                if segment.end <= turn.start { lower = max(lower, segment.end) }
                else if segment.start >= turn.end { upper = min(upper, segment.start) }
                else { covered = true; break }
            }
            guard !covered else { continue }
            windows.append(lower..<upper)
            if windows.count == 3 { break }
        }
        return windows
    }

    static func plausible(_ candidates: [TranscriptSegment], in window: Range<Double>,
                          existing: [TranscriptSegment]) -> Bool {
        func normalized(_ text: String) -> String {
            text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        }
        let text = normalized(candidates.map(\.text).joined(separator: " "))
        guard let first = candidates.first, !text.isEmpty,
              text.split(separator: " ").count <= Int((window.upperBound - window.lowerBound) * 5) + 1 else { return false }
        return !existing.contains { segment in
            guard segment.source == first.source else { return false }
            let nearby = normalized(segment.text)
            if segment.end <= window.lowerBound && window.lowerBound - segment.end < 0.6 {
                return nearby == text || nearby.hasSuffix(" " + text)
            }
            if segment.start >= window.upperBound && segment.start - window.upperBound < 0.6 {
                return nearby == text || nearby.hasPrefix(text + " ")
            }
            return segment.start < window.upperBound && segment.end > window.lowerBound
        }
    }
}
