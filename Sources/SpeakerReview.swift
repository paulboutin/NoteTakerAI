import Foundation

struct TranscriptSplitPlan {
    let left: TranscriptSegment
    let right: TranscriptSegment
    let exactTiming: Bool

    static func wordStarts(in text: String) -> [Int] {
        let regex = try! NSRegularExpression(pattern: #"\S+"#)
        return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map { $0.range.location }
    }
    init(segment: TranscriptSegment, offset: Int, boundary: Double? = nil, speaker: String?) throws {
        let string = segment.text as NSString
        guard Self.wordStarts(in: segment.text).contains(offset), offset > 0, offset < string.length,
              segment.start.isFinite, segment.end.isFinite, segment.end - segment.start > 0.002 else {
            throw AppError.message("Choose a word after the beginning of a section with valid audio timing.")
        }
        let before = string.substring(to: offset).trimmingCharacters(in: .whitespacesAndNewlines)
        let after = string.substring(from: offset).trimmingCharacters(in: .whitespacesAndNewlines)
        var timing: Double?, leftWords: [TranscriptWord]?, rightWords: [TranscriptWord]?
        if let words = segment.words {
            let raw = words.map(\.text).joined()
            if raw.trimmingCharacters(in: .whitespacesAndNewlines) == segment.text {
                // Count only leading whitespace (trailing whitespace must not shift the cut).
                let leadingOnly = (String(raw.prefix(while: { $0.isWhitespace })) as NSString).length
                let cut = offset + leadingOnly
                var position = 0
                for (index, word) in words.enumerated() {
                    let next = position + (word.text as NSString).length
                    if cut < next, cut >= position, index > 0 {
                        let prefix = (word.text as NSString).substring(to: cut - position)
                        if prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           word.start.isFinite, word.start > segment.start, word.start < segment.end {
                            timing = word.start
                            leftWords = Array(words[..<index]); rightWords = Array(words[index...])
                        }
                        break
                    }
                    position = next
                }
            }
        }
        exactTiming = timing != nil
        let proposed = boundary ?? timing ?? (segment.start + (segment.end - segment.start) * Double(offset) / Double(string.length))
        guard proposed.isFinite, proposed > segment.start, proposed < segment.end else {
            throw AppError.message("The split time must be inside this section’s start and end times.")
        }
        var first = segment, second = segment
        first.text = before; first.end = proposed; first.manualSpeaker = true
        second.id = UUID(); second.text = after; second.start = proposed; second.speakerID = speaker; second.manualSpeaker = true
        // Custom timing may disagree with old word timings; discard those rather than invent precision.
        first.words = boundary == nil || boundary == timing ? leftWords : nil
        second.words = boundary == nil || boundary == timing ? rightWords : nil
        left = first; right = second
    }
}

struct TranscriptSplitUndo {
    let sessionID: UUID
    let original: TranscriptSegment
    let left: TranscriptSegment
    let right: TranscriptSegment
    @discardableResult func apply(to session: inout Session) -> Bool {
        guard session.id == sessionID, let index = session.transcript.firstIndex(of: left),
              index + 1 < session.transcript.count, session.transcript[index + 1] == right else { return false }
        session.transcript.replaceSubrange(index...index + 1, with: [original])
        return true
    }
}

struct SpeakerMergeUndo {
    let sessionID: UUID
    let source: String
    let destination: String?
    let prior: Session
    let mergedTurns: [SpeakerTurn]?

    @discardableResult func apply(to session: inout Session) -> Bool {
        let affected = prior.transcript.filter { $0.speakerID == source }
        guard session.id == sessionID, session.speakerTurns == mergedTurns,
              affected.allSatisfy({ old in session.transcript.contains { $0.id == old.id && $0.speakerID == destination } }) else { return false }
        for old in affected {
            if let index = session.transcript.firstIndex(where: { $0.id == old.id }) {
                session.transcript[index].speakerID = old.speakerID
                session.transcript[index].manualSpeaker = old.manualSpeaker
            }
        }
        session.speakerTurns = prior.speakerTurns
        if let name = prior.speakerNames?[source] { session.speakerNames?[source] = name }
        if let link = prior.projectSpeakerLinks?[source] { session.projectSpeakerLinks?[source] = link }
        if let vector = prior.voiceEmbeddings?[source] { session.voiceEmbeddings?[source] = vector }
        return true
    }
}

extension Session {
    mutating func splitPassage(_ original: TranscriptSegment, offset: Int, boundary: Double? = nil, speaker: String?) throws -> TranscriptSplitUndo {
        guard let index = transcript.firstIndex(of: original) else {
            throw AppError.message("This section changed while the split was open. Reopen Split section and try again.")
        }
        guard speaker == nil || speakerIDs.contains(speaker!) else { throw AppError.message("Choose a speaker from this conversation.") }
        let plan = try TranscriptSplitPlan(segment: original, offset: offset, boundary: boundary, speaker: speaker)
        if originalTranscript == nil { originalTranscript = transcript }
        transcript.replaceSubrange(index...index, with: [plan.left, plan.right])
        return TranscriptSplitUndo(sessionID: id, original: original, left: plan.left, right: plan.right)
    }
    /// A conversation-local correction: never retrains a project voice or touches
    /// other recordings. Preserve words, timings, edits, and the target's identity.
    mutating func mergeSpeaker(_ source: String, into destination: String) -> SpeakerMergeUndo? {
        guard source != destination, speakerIDs.contains(source), speakerIDs.contains(destination) else { return nil }
        return removeSpeaker(source, reassigningTo: destination)
    }

    mutating func removeSpeaker(_ source: String, reassigningTo destination: String?) -> SpeakerMergeUndo? {
        guard speakerIDs.contains(source), source != destination,
              destination == nil || speakerIDs.contains(destination!) else { return nil }
        let prior = self
        if originalTranscript == nil { originalTranscript = transcript }
        for index in transcript.indices where transcript[index].speakerID == source {
            transcript[index].speakerID = destination
            transcript[index].manualSpeaker = true
        }
        if var turns = speakerTurns {
            if let destination {
                for index in turns.indices where turns[index].speakerID == source { turns[index].speakerID = destination }
            } else { turns.removeAll { $0.speakerID == source } }
            speakerTurns = turns
        }
        speakerNames?.removeValue(forKey: source)
        projectSpeakerLinks?.removeValue(forKey: source)
        voiceEmbeddings?.removeValue(forKey: source)
        return SpeakerMergeUndo(sessionID: id, source: source, destination: destination, prior: prior, mergedTurns: speakerTurns)
    }
}
