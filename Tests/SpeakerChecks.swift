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
