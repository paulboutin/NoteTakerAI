import Foundation

func checkSpeakers(in directory: URL) throws {
    var session = Session(id: UUID(), title: "Names and corrections", createdAt: Date(), duration: 6,
                          mode: .microphone, status: .transcribed, tracks: [])
    let words = [TranscriptWord(start: 0, end: 1, text: " Hello"), TranscriptWord(start: 1, end: 2, text: " there."),
                 TranscriptWord(start: 3, end: 4, text: " Good"), TranscriptWord(start: 4, end: 5, text: " morning.")]
    let original = TranscriptSegment(start: 0, end: 5, source: "Microphone", text: "Hello there. Good morning.", words: words)
    let turns = [SpeakerTurn(start: 0, end: 2, source: "Microphone", speakerID: "speaker-1"),
                 SpeakerTurn(start: 3, end: 5, source: "Microphone", speakerID: "speaker-2")]
    session.transcript = SpeakerAlignment.assign([original], turns: turns)
    session.speakerTurns = turns
    session.speakerNames = ["speaker-1": "Paul", "speaker-2": "Alex", "speaker-3": "Sam"]
    try require(session.transcript.count == 2, "A timed passage splits at a speaker change")
    try require(session.transcript[0].text == "Hello there." && session.transcript[1].text == "Good morning.", "Splitting preserves complete words")
    try require(session.displayText.contains("Paul: Hello there.") && session.displayText.contains("Alex: Good morning."), "Names render in exports")
    try require(session.speakerIDs.contains("speaker-3"), "Manually added speakers remain available before assignment")
    session.transcript[1].text = "Corrected words."
    session.transcript[1].words = nil
    session.transcript[1].speakerID = "speaker-1"
    session.speakerNames?["speaker-1"] = "Paul Boutin"
    try require(session.displayText == "[00:00:00] Paul Boutin: Hello there. Corrected words.", "Manual text, manual assignment, and global rename combine in the continuous paragraph")
    let store = try SessionStore(root: directory.appendingPathComponent("corrections"))
    try store.save(session)
    let restored = try store.load().sessions[0]
    try require(restored.displayText == session.displayText, "Corrections and names survive restart")
    var interrupted = session
    interrupted.status = .identifyingSpeakers
    try store.save(interrupted)
    let recovered = try store.load().sessions[0]
    try require(recovered.status == .transcribed && recovered.displayText == session.displayText, "Interrupted speaker detection keeps all corrections")
    let reassigned = SpeakerAlignment.assign(session.transcript, turns: turns)
    try require(reassigned[1].text == "Corrected words.", "Re-identification never reconstructs corrected words")

    var legacy = session
    legacy.transcript = [original]
    legacy.editedText = "[00:00:00] Microphone: My previous correction."
    legacy.migrateLegacyEdits()
    try require(legacy.editedText == nil && legacy.transcript[0].text == "My previous correction.", "Old full-text edits become editable passages")
    try require(legacy.legacyEditedTextBackup != nil && legacy.originalTranscript == [original], "Legacy migration keeps exact text and original passage backups")

    var registry = SpeakerRegistry()
    let first = DetectedSpeakers(turns: [.init(start: 0, end: 1, speaker: 9), .init(start: 2, end: 3, speaker: 4)],
                                 voices: [.init(speaker: 9, embedding: [1,0]), .init(speaker: 4, embedding: [0,1])])
    let ids = registry.map(first, maximum: 2)
    let next = DetectedSpeakers(turns: [.init(start: 0, end: 1, speaker: 2), .init(start: 2, end: 3, speaker: 8)],
                                voices: [.init(speaker: 2, embedding: [0,1]), .init(speaker: 8, embedding: [1,0])])
    let nextIDs = registry.map(next, maximum: 2)
    try require(ids[9] == nextIDs[8] && ids[4] == nextIDs[2], "Speaker identities survive local cluster number changes across sections")
    let tokens = directory.appendingPathComponent("words.json")
    try Data(#"{"transcription":[{"offsets":{"from":0,"to":3000},"text":"Hello there.","tokens":[{"id":10,"text":" Hello","offsets":{"from":0,"to":1000}},{"id":11,"text":" there","offsets":{"from":1000,"to":2000}},{"id":12,"text":".","offsets":{"from":2000,"to":2500}},{"id":50257,"text":"[_EOT_]"}]}]}"#.utf8).write(to: tokens)
    let timed = try TranscriptionWorker.readSegments(at: tokens, offset: 120, duration: 3, source: "Microphone")
    try require(timed[0].words?.count == 2 && timed[0].words?.last?.text == " there.", "Token pieces become whole words; special tokens are excluded")
    try require(timed[0].words?.first?.start == 120, "Word timestamps include the chunk offset")
    print("PASS: speaker alignment, word boundaries, manual text and speaker corrections, renaming, persistence, legacy migration, cross-section identity")
}

func checkSentenceAlignment() throws {
    func turn(_ from: Double, _ to: Double, _ who: String) -> SpeakerTurn {
        SpeakerTurn(start: from, end: to, source: "Microphone", speakerID: who)
    }
    func phrase(_ text: String, _ from: Double, _ to: Double) -> TranscriptSegment {
        TranscriptSegment(start: from, end: to, source: "Microphone", text: text,
                          words: [TranscriptWord(start: from, end: to, text: " " + text)])
    }
    // Measured on a two-voice fixture. Whisper extended "price." through the pause
    // to the next voice, whose first question starts immediately afterwards.
    let turns = [turn(12.417, 17.294, "a"), turn(17.868, 18.678, "b")]
    let words = [phrase("included in the", 16.31, 17.34), phrase("price.", 17.34, 18), phrase("Are you sure?", 18.01, 18.96)]
    let assigned = SpeakerAlignment.assign(words, turns: turns)
    try require(assigned.map(\.speakerID) == ["a", "a", "b"], "A weak final word stays with its sentence, not the next question")
    try require(assigned.map(\.words) == words.map(\.words) && assigned.map(\.id) == words.map(\.id), "A refresh retains exact words, IDs and timestamps")
    var manual = words
    manual[1].manualSpeaker = true
    manual[1].speakerID = "b"
    try require(SpeakerAlignment.assign(manual, turns: turns)[1] == manual[1], "Manual labels win over sentence cues")
    manual[1].speakerID = nil
    try require(SpeakerAlignment.assign(manual, turns: turns)[1] == manual[1], "An explicitly unassigned word stays unassigned")
    var separate = words
    separate[1].source = "Mac audio"
    try require(SpeakerAlignment.assign(separate, turns: turns)[1].speakerID == nil, "No borrowing from the other audio track")
    let interruption = [turn(0, 2, "a"), turn(2, 2.35, "b"), turn(2.35, 5, "a")]
    let reply = [phrase("If you", 1, 2), phrase("yes", 2, 2.32), phrase("want me to", 2.4, 3)]
    try require(SpeakerAlignment.assign(reply, turns: interruption).map(\.speakerID) == ["a","b","a"], "Brief interruptions survive")
    let handoff = [phrase("It has to be", 1, 2), phrase("Friday.", 2, 2.35)]
    try require(SpeakerAlignment.assign(handoff, turns: interruption).last?.speakerID == "b", "Clear voice evidence permits finishing another person's sentence")
    let middle = [phrase("We need", 0, 1), phrase("to", 1, 1.4), phrase("review this.", 1.4, 2)]
    let noisy = [turn(0, 1.12, "a"), turn(1.12, 1.32, "b"), turn(1.32, 2, "a")]
    try require(SpeakerAlignment.assign(middle, turns: noisy).allSatisfy { $0.speakerID == "a" }, "Ambiguous mid-sentence flicker does not split one speaker")
    let silence = [phrase("We should", 0, 1), phrase("continue.", 3, 4)]
    try require(SpeakerAlignment.assign(silence, turns: [turn(0, 1, "a")])[1].speakerID == nil, "Long gaps stay unknown")
    print("PASS: sentence endings, ambiguous speaker transitions, interruptions, manual corrections, track isolation")
}
