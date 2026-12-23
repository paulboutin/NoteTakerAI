import Foundation

func checkSpeechPolish(in root: URL) async throws {
    let spoken = "Umm, uh, we should, we should... send the the notes, erm, by 3:30."
    let polished = "We should send the notes by 3:30."
    try require(SpeechPolish.apply(spoken) == polished, "Adjacent fillers, restarts, pauses, repeated words and capitalization")
    try require(SpeechPolish.apply("I, um, I think… we [long pause] need need to go.\n\nUh, please (pause) call.") ==
                "I think we need to go.\n\nPlease call.", "Pause markers and fillers respect paragraph boundaries")
    try require(SpeechPolish.apply("Um. I want to I want to help! Um, is it ready?") == "I want to help! Is it ready?", "Sentence punctuation and phrase restarts")
    try require(SpeechPolish.apply("Uh, can you can you send the report report by 3:30... today?") ==
                "Can you send the report by 3:30 today?", "Restarted question, content word repetition and pause after a time")
    try require(SpeechPolish.apply("I was going to I was going to ask for... $25.") ==
                "I was going to ask for $25.", "Longer restart and pause before a currency amount")
    let exact = "I had had a very very long day. I like that that works. No, no! I can't pay $250. 3...5. 22 22. UM. Say “um” or uh-huh. um@example.com."
    try require(SpeechPolish.apply(exact) == exact, "Intentional repeats, negations, amounts, literal fillers and addresses are preserved")
    try require(SpeechPolish.apply("Um... uh.") == "", "Filler-only turn has no dangling punctuation")
    let suite = "NoteTakerAI.Tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    try require(DictationCleanupMode.preference(in: defaults) == .off, "Cleanup defaults to off")
    defaults.set(true, forKey: "dictationCleanupEnabled")
    try require(DictationCleanupMode.preference(in: defaults) == .grammar, "Preserve existing opt-in")
    defaults.set("speech", forKey: DictationCleanupMode.key)
    try require(DictationCleanupMode.preference(in: defaults) == .speech, "Explicit mode takes priority")
    let worker = DictationCleanupWorker(resources: root)
    let prefix = String(repeating: "Um, keep the the original.\n", count: 600)
    let kept = try await DictationCleanupMode.off.clean(spoken, after: prefix, worker: worker)
    let edited = try await DictationCleanupMode.speech.clean(spoken, after: prefix, worker: worker)
    try require(kept == prefix + spoken && edited == prefix + polished, "Only new words polished without a model, including in long documents")
    let empty = try await DictationCleanupMode.speech.clean("Um.", after: "", worker: worker)
    try require(empty == "Um.", "Never blank a dictation on cleanup")
    print("PASS: speech polish, punctuation, meaningful repetition, preferences, continued dictation and model-free editing")

    var session = Session(id: UUID(), title: "Polish", createdAt: Date(), duration: 40,
                          mode: .microphoneAndSystem, status: .transcribed, tracks: [])
    session.transcript = [
        TranscriptSegment(start: 1, end: 5, source: "Microphone", text: spoken, speakerID: "a"),
        TranscriptSegment(start: 6, end: 7, source: "Mac audio", text: "Uh… um.", speakerID: "b"),
        TranscriptSegment(start: 10, end: 13, source: "Microphone", text: "We can", speakerID: "a"),
        TranscriptSegment(start: 13, end: 16, source: "Mac audio", text: "We can, um, do it!", speakerID: "b"),
        TranscriptSegment(start: 22, end: 30, source: "Mac audio", text: "Uh, see you.")
    ]
    session.speakerNames = ["a": "Um, Lee", "b": "Maya: Editor"]
    let store = try SessionStore(root: root.appendingPathComponent("polish"))
    try store.save(session)
    let original = session.displayText
    let export = session.transcriptText(polishSpeech: true)
    try require(export == "[00:00:01] Um, Lee: \(polished)\n\n[00:00:10] Um, Lee: We can\n\n[00:00:13] Maya: Editor: We can do it!\n\n[00:00:22] Mac audio: See you.", "Polish only speech, keep names, timestamps and speaker boundaries")
    let copy = try store.transcriptCopy(for: session)
    try require(original.contains(spoken) && session.displayText == original && (try store.load().sessions.first?.displayText == original)
                && (try String(contentsOf: copy, encoding: .utf8) == original), "Polished export leaves saved, shared and standard transcript untouched")
    session.editedText = "Um, keep my correction."
    try require(session.transcriptText(polishSpeech: true) == "Keep my correction." && session.displayText == "Um, keep my correction.", "Legacy edits take precedence")
    print("PASS: isolated polished export, speaker names, timestamps, manual wording, saved and shared originals")
}
