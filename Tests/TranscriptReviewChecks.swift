import AVFoundation
import Foundation

func checkSpeakerReview() throws {
    try checkTranscriptSplits()
    var session = Session(id: UUID(), title: "Hour-long review", createdAt: Date(), duration: 3600, mode: .microphone,
                          status: .transcribed, tracks: [AudioTrack(filename: "microphone.caf", label: "Microphone")])
    let a = TranscriptSegment(start: 1, end: 2, source: "Microphone", text: "My corrected words", speakerID: "extra", manualSpeaker: true)
    let b = TranscriptSegment(start: 3, end: 4, source: "Microphone", text: "Keep this voice", speakerID: "target")
    let c = TranscriptSegment(start: 4, end: 5, source: "Microphone", text: "Another person", speakerID: "other", manualSpeaker: true)
    session.transcript = [a, b, c]
    session.speakerNames = ["extra": "Duplicate", "target": "Alex", "other": "Sam", "unused": ""]
    session.speakerTurns = [SpeakerTurn(start: 1, end: 2, source: "Microphone", speakerID: "extra"), SpeakerTurn(start: 3, end: 4, source: "Microphone", speakerID: "target")]
    session.projectSpeakerLinks = ["extra": "person-bad", "target": "person-alex"]
    session.voiceEmbeddings = ["extra": [0, 1], "target": [1, 0]]
    session.speakerCountHint = 3
    let before = session
    let undo = session.mergeSpeaker("extra", into: "target")!
    try require(!session.speakerIDs.contains("extra") && session.transcript[0].speakerID == "target", "Merge removes the duplicate label throughout the conversation")
    try require(session.speakerTurns?.first?.speakerID == "target" && session.transcript[0].manualSpeaker == true, "Merged corrections are explicit anchors for future voice refresh")
    try require(session.transcript.map(\.text) == before.transcript.map(\.text) && session.transcript.map(\.id) == before.transcript.map(\.id), "Merge preserves corrected wording and segment identities")
    try require(session.transcript[2] == c && session.speakerNames?["target"] == "Alex" && session.voiceEmbeddings?["target"] == [1, 0], "Merge preserves other manual labels and does not retrain the target voice")
    try require(session.originalTranscript == before.transcript && session.speakerCountHint == 3, "Original transcript is backed up and the user's expected count stays set")
    session.transcript[0].text = "More corrected words"
    session.speakerNames?["target"] = "Renamed Alex"
    try require(undo.apply(to: &session), "A merge can be undone during review")
    try require(session.transcript[0].speakerID == "extra" && session.transcript[0].text == "More corrected words", "Undo restores labels without discarding newer text edits")
    try require(session.speakerNames?["extra"] == "Duplicate" && session.speakerNames?["target"] == "Renamed Alex" && session.projectSpeakerLinks == before.projectSpeakerLinks, "Undo restores removed metadata and retains subsequent target renaming")
    let unused = session.mergeSpeaker("unused", into: "target")!
    try require(!session.speakerIDs.contains("unused"), "Unused speaker labels can be removed without audio reprocessing")
    try require(unused.apply(to: &session) && session.speakerNames?["unused"] == "", "Removing an unused label can also be undone")
    try require(session.mergeSpeaker("missing", into: "target") == nil && session.mergeSpeaker("target", into: "target") == nil, "Invalid speaker merges do not change the session")
    let removed = session.removeSpeaker("extra", reassigningTo: nil)!
    try require(!session.speakerIDs.contains("extra") && session.transcript[0].speakerID == nil && session.transcript[0].manualSpeaker == true, "Removing a used label preserves its words as explicitly unassigned")
    try require(removed.apply(to: &session) && session.transcript[0].speakerID == "extra", "Removing a used label is undoable")
    _ = session.mergeSpeaker("extra", into: "target")
    session.transcript[0].speakerID = "other"
    try require(!undo.apply(to: &session) && session.transcript[0].speakerID == "other", "Undo never overwrites newer speaker corrections")
    print("PASS: conversation-local speaker merge, manual anchors, original words/timings, target voice isolation, unused labels, undo with newer text edits")
}

private func checkTranscriptSplits() throws {
    var segment = TranscriptSegment(start: 0, end: 6, source: "Microphone", text: "Great to meet you. Perfect.",
                                    words: [TranscriptWord(start: 0, end: 1, text: "Great"), TranscriptWord(start: 1, end: 2, text: " to"),
                                            TranscriptWord(start: 2, end: 3, text: " meet"), TranscriptWord(start: 3, end: 4, text: " you."),
                                            TranscriptWord(start: 5, end: 6, text: " Perfect.")], speakerID: "ramesh")
    let cut = (segment.text as NSString).range(of: "Perfect").location
    let plan = try TranscriptSplitPlan(segment: segment, offset: cut, speaker: "paul")
    try require(plan.exactTiming && plan.left.end == 5 && plan.right.start == 5, "Split uses the selected word's actual timestamp")
    try require(plan.left.text == "Great to meet you." && plan.right.text == "Perfect." && plan.left.speakerID == "ramesh" && plan.right.speakerID == "paul", "Split separates a second speaker without changing earlier wording or identity")
    try require(plan.left.id == segment.id && plan.right.id != segment.id && plan.left.manualSpeaker == true && plan.right.manualSpeaker == true, "Split preserves the first identity and marks both assignments as manual")
    try require(plan.left.words?.count == 4 && plan.right.words?.count == 1, "Matching word timing remains usable for both parts")
    let custom = try TranscriptSplitPlan(segment: segment, offset: cut, boundary: 4.5, speaker: "paul")
    try require(custom.left.end == 4.5 && custom.right.start == 4.5 && custom.left.words == nil, "User-adjusted boundary never retains conflicting word times")
    var session = Session(id: UUID(), title: "Split test", createdAt: Date(), duration: 6, mode: .microphone, status: .transcribed, tracks: [])
    session.transcript = [segment]; session.speakerNames = ["ramesh": "Ramesh", "paul": "Paul"]
    let undo = try session.splitPassage(segment, offset: cut, speaker: "paul")
    try require(session.transcript.count == 2 && session.originalTranscript == [segment], "Splitting backs up the original and persists two passages")
    try require(undo.apply(to: &session) && session.transcript == [segment], "Undo split restores the original section exactly")
    let secondUndo = try session.splitPassage(segment, offset: cut, speaker: "paul")
    session.transcript[1].text = "An intentional correction"
    try require(!secondUndo.apply(to: &session), "Undo cannot discard newer wording edits")
    segment.words = nil
    let approximate = try TranscriptSplitPlan(segment: segment, offset: cut, speaker: nil)
    try require(!approximate.exactTiming && approximate.right.start > 0 && approximate.right.start < 6, "Edited/untimed passages get an explicitly approximate adjustable boundary")
    segment.text = "🙂 Café. Perfect."
    let unicode = try TranscriptSplitPlan(segment: segment, offset: (segment.text as NSString).range(of: "Perfect").location, speaker: "paul")
    try require(unicode.left.text == "🙂 Café." && unicode.right.text == "Perfect.", "Splitting uses correct Unicode/UTF-16 selection boundaries")
    for offset in [0, 1, (segment.text as NSString).length] {
        do { _ = try TranscriptSplitPlan(segment: segment, offset: offset, speaker: nil); throw AppError.message("CHECK FAILED: invalid split accepted") }
        catch let error as AppError { try require(!error.localizedDescription.contains("CHECK FAILED"), "Invalid/empty/mid-word splits are rejected") }
    }
    print("PASS: transcript speaker splits, real/approximate/custom audio timing, original backups, manual anchors, safe undo, Unicode and invalid selections")
}

@MainActor
func checkTranscriptPlayback(in directory: URL) async throws {
    let aligned = try TranscriptAudioRange(start: 12, end: 15, offset: 10, fileDuration: 20)
    try require(aligned.fileStart == 2 && aligned.fileEnd == 5 && aligned.start == 12, "Playback subtracts the recorded track offset")
    let clipped = try TranscriptAudioRange(start: 9, end: 40, offset: 10, fileDuration: 20)
    try require(clipped.fileStart == 0 && clipped.fileEnd == 20, "Playback clamps both ends to audio present on disk")
    for limits in [(Double.nan, 3.0), (3.0, 3.0), (4.0, 2.0), (30.0, 31.0)] {
        do {
            _ = try TranscriptAudioRange(start: limits.0, end: limits.1, offset: 0, fileDuration: 20)
            throw AppError.message("CHECK FAILED: invalid playback range accepted")
        } catch let error as AppError { try require(!error.localizedDescription.contains("CHECK FAILED"), "Invalid ranges do not play outside a section") }
    }
    var session = Session(id: UUID(), title: "Track selection", createdAt: Date(), duration: 3, mode: .microphoneAndSystem, status: .transcribed,
                          tracks: [AudioTrack(filename: "mic.caf", label: "Microphone"), AudioTrack(filename: "computer.caf", label: "Mac audio", offset: 0.5)])
    try require(try session.playbackTrack(source: "Mac audio").filename == "computer.caf", "A section plays its own audio source")
    do { _ = try session.playbackTrack(source: "Unknown"); throw AppError.message("CHECK FAILED: ambiguous track chosen") }
    catch let error as AppError { try require(!error.localizedDescription.contains("CHECK FAILED"), "Ambiguous sources never play another speaker track") }
    let zero = TranscriptSegment(start: 1, end: 1, source: "Microphone", text: "Fragment")
    session.transcript = [zero, TranscriptSegment(start: 1.5, end: 2, source: "Microphone", text: "Next")]
    try require(session.playbackEnd(for: zero) == 1.5, "Zero-duration recognizer fragments play to the next timestamp")

    let url = directory.appendingPathComponent("review-silence.caf")
    let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    do {
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        samples.frameLength = 48000
        memset(samples.floatChannelData![0], 0, 48000 * MemoryLayout<Float>.size)
        try file.write(from: samples)
    }
    let suite = "NoteTakerAI-playback-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let devices = AudioDevices(defaults: defaults)
    let playback = TranscriptPlayback(devices: devices)
    if let output = devices.output.systemDefault {
        devices.select(output.id, for: .output)
        await playback.play(url: url, id: "routed", title: "Silent fixture", start: 0, end: 1, offset: 0)
        try require(playback.isPlaying && playback.outputDeviceUID == output.id, "AVPlayer uses the selected Core Audio UID")
        devices.select("", for: .output)
        try require(playback.isPlaying && playback.outputDeviceUID == nil, "System playback follows macOS again")
        playback.stop()
    }
    await playback.play(url: url, id: "first", title: "Silent fixture", start: 11, end: 11.25, offset: 10)
    try require(playback.message == nil && playback.range?.fileStart == 1 && playback.isPlaying, "Real CAF playback seeks to the requested section")
    // Audio hardware may buffer its initial start, especially during a build.
    // Wait for the end event rather than assuming a wall-clock startup latency.
    let deadline = Date().addingTimeInterval(5)
    while playback.isPlaying && Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
    try require(!playback.isPlaying && abs(playback.position - 11.25) < 0.03, "Native playback stops automatically at the section end")
    await playback.seek(to: 11.1)
    try require(abs(playback.position - 11.1) < 0.02 && !playback.isPlaying, "Scrubbing stays within a paused section")
    await playback.toggle()
    try require(playback.isPlaying, "A paused section resumes")
    playback.stop()
    try require(!playback.isPlaying && playback.clipID == nil && playback.range == nil, "Stop releases the audio and clip state")
    await playback.play(url: directory.appendingPathComponent("missing.caf"), id: "bad", title: "Missing", start: 0, end: 1, offset: 0)
    try require(playback.message != nil && !playback.isPlaying, "Missing recordings produce an actionable playback error")
    playback.stop()
    print("PASS: timestamp playback offsets/source selection, bounded ranges, real CAF seek/end/resume/stop, missing audio")
}
