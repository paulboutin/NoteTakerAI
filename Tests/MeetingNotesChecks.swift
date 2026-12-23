import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

func checkMeetingNotes(in directory: URL) async throws {
    let store = try SessionStore(root: directory.appendingPathComponent("Meeting Notes"))
    var session = Session(id: UUID(), title: "Launch planning", createdAt: Date(), duration: 90, mode: .watch,
                          status: .transcribed, tracks: [])
    session.speakerNames = ["a": "Paul", "b": "Maya"]
    func segment(_ start: Double, _ id: String, _ text: String) -> TranscriptSegment {
        TranscriptSegment(start: start, end: start + 5, source: "Apple Watch", text: text, speakerID: id)
    }
    session.transcript = [segment(0, "a", "We need to pick a launch date."),
                          segment(8, "b", "We decided to launch in June because the payment integration is late."),
                          segment(16, "a", "I'll send the launch plan to design by Friday.")]
    let sections = try MeetingNotesEngine.sections(session)
    try require(sections.count == 1 && sections[0].last?.text.hasPrefix("Paul: ") == true, "Named speakers supplied")
    let point = MeetingNotesEngine.point("Send the plan by Friday.", line: 3, in: sections[0])!
    try require(point.segmentID == session.transcript.last?.id && point.start == 16, "Source line matches a real segment")
    try require(MeetingNotesEngine.point("Unverified", line: Int.min, in: sections[0])?.segmentID == nil, "Invalid citation never points at unrelated audio")
    let actionsFromText = MeetingNotesEngine.actions([0, 3, 3, 99], in: sections[0])
    try require(actionsFromText.map(\.text) == ["Paul: I'll send the launch plan to design by Friday."],
                "Follow-ups preserve the actual speaker and words without duplicate or invalid references")
    let negative = MeetingNotesEngine.Line(id: UUID(), start: 4, text: "Paul: I don't think I'll send it.")
    try require(MeetingNotesEngine.actions([], in: sections[0] + [negative]) == actionsFromText,
                "Recover a missed explicit promise without converting a negation to a task")
    let notes = MeetingNotes(sourceDigest: session.notesDigest, summary: "Launch moved to June.", takeaways: [], followUps: [point])
    let original = session.displayText
    session.meetingNotes = notes
    try store.save(session)
    let loaded = try store.load().sessions.first!
    try require(loaded.currentNotes == notes && loaded.displayText == original, "Notes persisted separately from transcript")
    let text = notes.plainText(title: session.title)
    try require(text.contains("Follow-ups\n• Send the plan by Friday. [00:00:16]") && text.contains("Key takeaways\nNone identified."), "Plain text includes follow-ups, references and empty sections")
    var edited = loaded
    edited.title = "New title"
    try require(edited.currentNotes != nil, "Renaming a recording preserves notes")
    edited.speakerNames?["a"] = "Jordan"
    try require(edited.currentNotes == nil, "Renaming a speaker invalidates notes")
    edited = loaded
    edited.transcript[0].text = "Edited"
    try require(edited.currentNotes == nil, "Text edits invalidate notes")
    edited.transcript = [segment(0, "a", String(repeating: "Café 東京. ", count: 2000) + "Final words.")]
    let groups = try MeetingNotesEngine.sections(edited)
    try require(groups.count > 1 && groups.allSatisfy { $0.reduce(0) { $0 + $1.text.utf8.count + 8 } <= 5600 }, "Oversized multilingual passages are bounded")
    let restored = groups.flatMap { $0 }.map { String($0.text.dropFirst(6)) }.joined(separator: " ")
    try require(restored == edited.transcript.first?.text, "Long paragraphs include the last words and every chunk")
    edited.transcript = []
    do {
        _ = try MeetingNotesEngine.sections(edited)
        throw AppError.message("CHECK FAILED: Empty transcript accepted")
    } catch let error as AppError { try require(error.localizedDescription.contains("no text"), "Empty transcript rejected") }
    print("PASS: Meeting notes persistence, freshness, timestamps, bounded sections and text export")
    #if canImport(FoundationModels)
    if #available(macOS 26, *) {
        typealias Engine = MeetingNotesEngine
        func refused() -> LanguageModelSession.GenerationError {
            .guardrailViolation(.init(debugDescription: "Synthetic refusal"))
        }
        func draft(_ input: [[Engine.Line]], _ operation: ([Engine.Line]) async throws -> Engine.Section) async throws -> MeetingNotes {
            try await Engine.draft(session, groups: input, progress: { _, _ in }, analyzeSection: operation,
                                   combineSections: { _ in throw refused() })
        }
        var calls = 0
        let fallback = try await draft(sections) { _ in
            calls += 1
            throw refused()
        }
        try require(calls == 1 && fallback.summary.contains("We decided to launch in June because the payment integration is late."), "Summary must cover the decision after one refused request")
        try require(fallback.takeaways.contains { $0.start == 8 && $0.text == "Maya: We decided to launch in June because the payment integration is late." }
                    && fallback.followUps == actionsFromText && fallback.plainText(title: "Sample").contains("Summary"),
                    "Refused requests show only labeled original passages with accurate timestamps")
        var corrected = session
        corrected.transcript = [
            segment(0, "a", "Did we decide to move to Montreal?"),
            segment(5, "b", "No, we are staying in Toronto. Moving is too expensive."),
            segment(8, "a", "The renovation budget is still unresolved. I'll call the landlord on Friday.")
        ]
        let brief = try Engine.extract(Engine.sections(corrected).flatMap { $0 })
        try require(brief.summary.contains("staying in Toronto") && !brief.summary.contains("Montreal")
                    && brief.summary.contains("budget") && brief.followUps.map(\.text) == ["Paul: I'll call the landlord on Friday."],
                    "Keep the correction, unresolved issue and dated task distinct from the proposal")
        var split = session
        split.transcript = [segment(0, "a", "We agreed to release the prototype"),
                            segment(5, "a", "on Tuesday. I'll send the new plan"),
                            segment(10, "a", "to the testers on Friday."),
                            segment(15, "b", "We need more participants.")]
        let joined = try await draft(Engine.sections(split)) { _ in throw refused() }
        try require(joined.summary.contains("We agreed to release the prototype on Tuesday.")
                    && joined.followUps.first?.text == "Paul: I'll send the new plan to the testers on Friday."
                    && joined.followUps.first?.start == 5 && joined.followUps.first?.endSegmentID == split.transcript[2].id, "Rejoin sentences split across recognition windows with their original start time")
        split.transcript[1].speakerID = "b"
        let separate = try Engine.sentenceLines(Engine.sections(split).flatMap { $0 })
        try require(separate.allSatisfy { $0.endID == nil }, "Keep different speakers separate even across unfinished sentences")
        let chunks = sections[0].map { [$0] }
        let mixed = try await draft(chunks) { rows in
            if rows[0].start == 8 { throw refused() }
            return Engine.Section(summary: "Approved section at \(rows[0].start)", takeaways: [], followUps: Engine.actions([], in: rows))
        }
        try require(mixed.partial == true && mixed.summary.contains("Approved section at 0")
                    && mixed.summary.contains("Approved section at 16") && mixed.summary.contains("launch in June")
                    && mixed.followUps == actionsFromText, "Preserve usable sections when one section and synthesis are declined")
        do {
            _ = try await draft(sections) { _ in throw CancellationError() }
            throw AppError.message("CHECK FAILED: Cancellation replaced the notes")
        } catch is CancellationError {}
        try require(session.displayText == original && session.currentNotes == notes, "Transcript and prior saved notes are untouched")
        print("PASS: On-device model refusal, labeled source excerpts, no retry, cancellation")
    }
    #endif
    guard CommandLine.arguments.contains("--meeting-notes") else { return }
    let result = try await MeetingNotesEngine.generate(session) { _, _ in }
    try require(result.summary.lowercased().contains("june") && result.followUps.contains { $0.text.lowercased().contains("friday") && $0.start == 16 }, "Real meeting decision and deadline with source")
    var long = session
    let context = "The test group preferred a larger calendar with weekday labels. The old display required too much scrolling on a small screen. The team compared two versions in a usability study with returning customers."
    long.transcript += (0..<29).map { segment(Double(22 + $0 * 6), "b", "Study group \($0 + 1). " + context) }
    long.transcript.append(segment(200, "b", "I'll schedule the customer interviews on Tuesday."))
    let combined = try await MeetingNotesEngine.generate(long) { _, message in print(message) }
    let actions = combined.followUps.map { $0.text.lowercased() }
    try require(actions.contains { $0.contains("friday") } && actions.contains { $0.contains("tuesday") }, "Both ends of a long meeting retain follow-ups")
    print("PASS: Real on-device meeting summary, source-linked follow-up and long meeting synthesis")
}
