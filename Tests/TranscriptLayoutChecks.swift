import Foundation

func checkTranscriptLayout() throws {
    func segment(_ start: Double, _ end: Double, _ text: String, _ speaker: String? = "speaker-1", source: String = "Microphone") -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, source: source, text: text, speakerID: speaker)
    }
    let raw = [segment(0, 2, "This sentence"), segment(2, 4, "continues across"), segment(5, 6, "a short pause.")]
    let blocks = TranscriptLayout.blocks(from: raw)
    try require(blocks.count == 1 && blocks[0].text == "This sentence continues across a short pause.", "Recognizer sections and short pauses do not break up one speaker")
    try require(blocks[0].start == 0 && blocks[0].end == 6 && blocks[0].segmentIDs == raw.map(\.id), "A reading block retains the opening marker and source timing references")
    let changed = TranscriptLayout.blocks(from: raw + [segment(7, 8, "Someone else replies.", "speaker-2"), segment(8, 9, "Back again.")])
    try require(changed.count == 3, "Every change of speaker starts a new block, including a return to the first voice")
    let longPause = TranscriptLayout.blocks(from: [segment(0, 1, "Before."), segment(6, 7, "After.")])
    try require(longPause.count == 2, "A five-second pause starts another block")
    let chunkBoundary = TranscriptLayout.blocks(from: [segment(118, 120, "Still speaking"), segment(120, 124, "after the processing boundary.")])
    try require(chunkBoundary.count == 1, "Two-minute model boundaries do not split a speaker turn")
    let aliases = TranscriptLayout.blocks(from: [segment(0, 1, "Same"), segment(1, 2, "person.", "speaker-3")], links: ["speaker-1":"person-alex", "speaker-3":"person-alex"])
    try require(aliases.count == 1, "Two voice aliases linked to the same project person read as one speaker")
    let interruption = TranscriptLayout.blocks(from: [segment(0, 1, "Before."), segment(3, 4, "After.")], turns: [SpeakerTurn(start: 1.5, end: 2.5, source: "Microphone", speakerID: "speaker-2")])
    try require(interruption.count == 2, "A detected interruption is respected even if its words were missed")
    var timed = segment(0, 15, "Before. After.")
    timed.words = [TranscriptWord(start: 1, end: 2, text: "Before."), TranscriptWord(start: 8, end: 9, text: " After.")]
    let internalPause = TranscriptLayout.blocks(from: [timed])
    try require(internalPause.count == 2 && Set(internalPause.map(\.id)).count == 2, "Word timing can reveal a long pause inside a recognizer section")
    let acrossPause = TranscriptLayout.blocks(from: [timed, segment(15, 16, "Later.")])
    try require(acrossPause.count == 3, "Word end times reveal silence hidden by broad segment intervals")
    let punctuation = TranscriptLayout.blocks(from: [segment(0, 1, "A thought"), segment(1, 2, ", continued.")])
    try require(punctuation[0].text == "A thought, continued.", "Joining does not insert a space before punctuation")
    let unknown = TranscriptLayout.blocks(from: [segment(0, 1, "Unknown.", nil), segment(1, 2, "Known.")])
    try require(unknown.count == 2, "Unknown speech is not silently attributed to a known person")
    var session = Session(id: UUID(), title: "Readable transcript", createdAt: Date(), duration: 6, mode: .microphone, status: .transcribed, tracks: [])
    session.transcript = raw
    session.speakerNames = ["speaker-1":"Alex"]
    try require(session.displayText == "[00:00:00] Alex: This sentence continues across a short pause.", "Plain-text exports use the same continuous speaker paragraphs")
    try require(session.transcript == raw, "Reading and exporting never alter source segments, wording, or detailed timing")
    print("PASS: continuous speaker paragraphs, short/long pauses, speaker changes, interruptions, project aliases, word timing, exports, original data preservation")
}
