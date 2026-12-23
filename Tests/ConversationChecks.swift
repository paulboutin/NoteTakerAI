import AVFoundation
import Foundation

func checkSpeechPlan(in directory: URL) throws {
    let voice = "Microphone"
    func turn(_ start: Double, _ end: Double, _ source: String = "Microphone") -> SpeakerTurn {
        SpeakerTurn(start: start, end: end, source: source, speakerID: "a")
    }
    let plan = SpeechPlan(turns: [turn(111, 115), turn(117, 124), turn(110, 130, "Mac audio")], source: voice)
    try require(plan.boundary(start: 0, limit: 120) == 116, "Prefer an actual pause to cutting a sentence at two minutes")
    let continuous = SpeechPlan(turns: [turn(100, 119), turn(112, 127)], source: voice)
    try require(continuous.boundary(start: 0, limit: 120) == 120, "Overlapping voices do not imply a pause")
    let missing = SpeechPlan(turns: [turn(10, 12), turn(12.3, 13.6), turn(14, 17)], source: voice)
    let before = TranscriptSegment(start: 10, end: 12.2, source: voice, text: "Can you check?")
    let after = TranscriptSegment(start: 13.7, end: 17, source: voice, text: "Thank you.")
    let words = [before, after]
    let windows = missing.retries(start: 10, end: 18, transcript: words)
    try require(windows == [12.2..<13.7], "Retry the omitted turn in session time without entering its neighbors")
    let reply = TranscriptSegment(start: 12.2, end: 13.6, source: voice, text: "Of course.")
    try require(missing.retries(start: 10, end: 18, transcript: words + [reply]).isEmpty, "No retry for recognized speech")
    try require(SpeechPlan.plausible([reply], in: windows[0], existing: words), "Accept a distinct reply")
    var duplicate = reply
    duplicate.text = "check."
    try require(!SpeechPlan.plausible([duplicate], in: windows[0], existing: words), "Do not repeat adjacent wording")
    let json = directory.appendingPathComponent("low-confidence.json")
    try Data(#"{"transcription":[{"offsets":{"from":0,"to":1000},"text":"guess","tokens":[{"text":"guess","id":1,"p":0.2}]}]}"#.utf8).write(to: json)
    try require(try TranscriptionWorker.readSegments(at: json, offset: 0, duration: 1, source: voice, requireConfidence: true).isEmpty,
                "Reject low-confidence recovery")
    try require(try TranscriptionWorker.readSegments(at: json, offset: 0, duration: 1, source: voice).count == 1,
                "No confidence filtering on the primary pass")
    print("PASS: voice-guided chunk cuts, isolated gaps, duplicate rejection and recovery confidence")
}

/// Optional macOS integration check. Only synthetic speech and temporary files are used.
func checkConversation(project: URL, directory: URL) async throws {
    let script = [
        "We need to finish the budget before the end of the week. Can you review the numbers today?",
        "Yes, I can do that.",
        "Great. The original estimate was twelve thousand dollars, but we should check the shipping cost.",
        "I already called the supplier. They said delivery is included in the price.",
        "Are you sure?",
        "Absolutely. I have it in writing.",
        "Then let us send the final proposal to the team on Friday."
    ]
    let url = directory.appendingPathComponent("dialogue.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    let settings = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!.settings
    let audio = try AVAudioFile(forWriting: url, settings: settings)
    for (index, text) in script.enumerated() {
        let clip = directory.appendingPathComponent("line-\(index).wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", index.isMultiple(of: 2) ? "Samantha" : "Reed", "-r", "170",
                         "-o", clip.path, "--data-format=LEI16@16000", text]
        try say.run()
        say.waitUntilExit()
        try require(say.terminationStatus == 0, "Create the dialogue fixture")
        let input = try AVAudioFile(forReading: clip)
        let line = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(input.length))!
        try input.read(into: line)
        try audio.write(from: line)
        let pause = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        pause.frameLength = 1600
        pause.floatChannelData![0].update(repeating: 0, count: 1600)
        try audio.write(from: pause)
    }
    audio.close()
    let resources = project.appendingPathComponent(".build/NoteTakerAI.app/Contents/Resources")
    let engine = EnginePaths(executable: resources.appendingPathComponent("whisper-cli"), model: resources.appendingPathComponent("ggml-base.en-q5_1.bin"))
    let speakers = SpeakerEnginePaths(executable: resources.appendingPathComponent("speaker-detector"),
                                     segmentation: resources.appendingPathComponent("segmentation.int8.onnx"),
                                     embedding: resources.appendingPathComponent("speaker-embedding.onnx"))
    let worker = TranscriptionWorker(paths: engine)
    var session = Session(id: UUID(), title: "Dialogue", createdAt: Date(), duration: 26, mode: .microphone, status: .ready,
                          tracks: [AudioTrack(filename: url.lastPathComponent, label: "Microphone", offset: 3)])
    let detection = try await worker.detectVoices(paths: speakers, session: session, directory: directory, count: 0) { _, _ in }
    session.transcript = try await worker.run(session: session, directory: directory, turns: detection.turns) { _, _, _ in }
    session.applyVoices(detection)
    let blocks = session.readingBlocks
    try require(blocks.count == script.count && Set(blocks.compactMap(\.speakerID)).count == 2, "Seven turns from two voices")
    for (i, keyword) in ["budget", "yes", "shipping", "price", "sure", "writing", "friday"].enumerated() {
        try require(blocks[i].text.localizedCaseInsensitiveContains(keyword) &&
                    blocks[i].speakerID == blocks[i % 2].speakerID, "Expected speaker for " + keyword)
    }
    print("PASS: automatic detection, seven alternating turns including a short question, sentence ending attributed correctly")

    // Simulate the primary recognizer missing one reply. The retry runs the real
    // engine on the corresponding interval, including a nonzero track offset.
    let wrapper = directory.appendingPathComponent("omit-reply.sh")
    let body = """
    #!/bin/bash
    set -eu
    args=("$@")
    for ((i=0;i<$#;i++)); do
        if [[ ${args[i]} == -bs && ${args[i+1]} == 3 ]]; then exec "$(dirname "$2")/whisper-cli" "$@"; fi
        if [[ ${args[i]} == -of ]]; then prefix=${args[i+1]}; fi
    done
    echo '{"transcription":[{"offsets":{"from":0,"to":4840},"text":"Can you review the numbers today?"},{"offsets":{"from":6840,"to":26000},"text":"Great."}]}' > "$prefix.json"
    """
    try body.write(to: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
    let retry = TranscriptionWorker(paths: EnginePaths(executable: wrapper, model: engine.model))
    let recovered = try await retry.run(session: session, directory: directory, turns: detection.turns) { _, _, _ in }
    try require(recovered.count == 3 && recovered[1].text.lowercased().contains("i can do that")
                && recovered[1].start >= 7.83 && recovered[1].end <= 9.85,
                "A missing reply is recovered from the right audio interval exactly once")
    print("PASS: real audio recovery of an omitted reply with both neighbors intact")
}
