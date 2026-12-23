import AVFoundation
import Foundation

func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw AppError.message("CHECK FAILED: \(message)") }
}

@main
struct Checks {
    static func main() async throws {
        let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("NoteTakerAI-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = try SessionStore(root: temporary)
        var session = Session(id: UUID(), title: "Recovery check", createdAt: Date(), duration: 11,
                              mode: .microphone, status: .recording,
                              tracks: [AudioTrack(filename: "microphone.caf", label: "Microphone")])
        try store.save(session)
        let recovered = try store.load()
        try require(recovered.sessions.count == 1, "Manifest round trip")
        try require(recovered.sessions[0].status == .ready, "Interrupted recording becomes recoverable")
        try require(recovered.sessions[0].notice != nil, "Recovery is visible")

        session.status = .transcribed
        session.transcript = [TranscriptSegment(start: 3, end: 6, source: "Microphone", text: "Original text")]
        session.editedText = "My reviewed text"
        var searchable = session
        searchable.speakerNames = ["1": "Élodie"]
        try require(searchable.matchesLibraryQuery("  recovery ") && searchable.matchesLibraryQuery("ORIGINAL TEXT")
                    && searchable.matchesLibraryQuery("elodie") && searchable.matchesLibraryQuery("  ")
                    && !searchable.matchesLibraryQuery("missing"), "Search matches title, passage, and speaker")
        try store.save(session)
        try require(try store.load().sessions[0].displayText == "My reviewed text", "Reviewed text survives restart")
        try require(Session.timestamp(3661) == "01:01:01", "Hour-long timestamp")
        let shared = try store.transcriptCopy(for: session)
        try require(try String(contentsOf: shared, encoding: .utf8) == session.displayText, "Sharing copy includes current reviewed wording")
        session.editedText = "Later app edits"
        let newer = try store.transcriptCopy(for: session)
        try require(shared != newer && (try String(contentsOf: shared, encoding: .utf8)) == "My reviewed text", "Later sharing never overwrites an earlier copy")
        try Data("Edits made in another editor".utf8).write(to: shared)
        try store.save(session)
        try require(try String(contentsOf: shared, encoding: .utf8) == "Edits made in another editor", "App autosaving preserves external document edits")
        session.title = "An / interview: notes\nwith a name"
        let named = try store.transcriptCopy(for: session)
        try require(named.deletingLastPathComponent().lastPathComponent == "Transcript copies" && !named.lastPathComponent.contains("/"), "Sharing uses safe names in the conversation folder")
        let corruptFolder = temporary.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: corruptFolder, withIntermediateDirectories: true)
        try Data("bad json".utf8).write(to: corruptFolder.appendingPathComponent("session.json"))
        try require(try store.load().unreadable == 1, "Corrupted manifests are reported without deletion")

        let json = temporary.appendingPathComponent("result.json")
        try Data(#"{"transcription":[{"offsets":{"from":1000,"to":4500},"text":"  Hello there  "}]}"#.utf8).write(to: json)
        let parsed = try TranscriptionWorker.readSegments(at: json, offset: 122, duration: 4, source: "Mac audio")
        try require(parsed.count == 1 && parsed[0].start == 123 && parsed[0].end == 126, "Chunk timestamps and track offset")
        try require(parsed[0].text == "Hello there" && parsed[0].source == "Mac audio", "Source label and text parsing")
        try store.delete(session)
        try require(!FileManager.default.fileExists(atPath: store.directory(for: session).path), "Explicit session deletion")
        print("PASS: persistence, recovery, corruption handling, transcript edits, timestamp offsets, deletion")
        try await checkAudioImport(in: temporary)
        try await checkWatchAudio(in: temporary)
        try await checkMeetingNotes(in: temporary)
        try checkSystemAudioWriting(in: temporary)
        try await checkAudioDevices(in: temporary)
        try checkSpeakers(in: temporary)
        try checkSentenceAlignment()
        try checkSpeechPlan(in: temporary)
        if CommandLine.arguments.contains("--conversation") { try await checkConversation(project: project, directory: temporary) }
        try checkProjects(in: temporary)
        try checkTranscriptLayout()
        try checkSpeakerReview()
        try await checkTranscriptPlayback(in: temporary)
        try checkDictationText()
        try checkDictationDocumentIsolation(in: temporary)
        try checkAppleDictationConfiguration()
        try await checkAppleDictationContinuity()
        try checkAppleRetryAudio()
        try checkCaptureControls()
        try await checkSpeechPolish(in: temporary)
        try await checkDictationCleanup(in: temporary)
        if CommandLine.arguments.contains("--cleanup") { try await checkRealDictationCleanup(project: project, temporary: temporary) }
        if CommandLine.arguments.contains("--dictation") { try await checkWhisperDictation(project: project, temporary: temporary) }

        if CommandLine.arguments.contains("--sample") { try await checkProjectSample(project: project) }
        guard CommandLine.arguments.contains("--integration") else { return }
        let paths = EnginePaths(executable: project.appendingPathComponent(".build/whisper/bin/whisper-cli"),
                                model: project.appendingPathComponent("models/ggml-base.en-q5_1.bin"))
        var integration = Session(id: UUID(), title: "Known speech fixture", createdAt: Date(), duration: 11,
                                  mode: .microphone, status: .ready,
                                  tracks: [AudioTrack(filename: "sample.wav", label: "Microphone", offset: 7)])
        try store.save(integration)
        let directory = store.directory(for: integration)
        try FileManager.default.copyItem(at: project.appendingPathComponent("vendor/whisper.cpp/samples/jfk.wav"),
                                        to: directory.appendingPathComponent("sample.wav"))
        let began = Date()
        // Small chunks exercise the same disk conversion / multi-chunk path used for long meetings.
        let segments = try await TranscriptionWorker(paths: paths, chunkSeconds: 6).run(session: integration, directory: directory) { _, _, _ in }
        let text = segments.map(\.text).joined(separator: " ").lowercased()
        try require(text.contains("country"), "Real local engine recognizes known speech")
        try require(segments.count > 1 && segments.allSatisfy { $0.start >= 7 }, "Multi-chunk transcription preserves offsets")
        try require(segments.contains { $0.start >= 13 }, "Later chunks keep their position")
        try require(try !FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix(".transcription-") }, "Temporary audio chunks are cleaned up")
        print("PASS: real offline transcription with bounded chunks (\(String(format: "%.1f", Date().timeIntervalSince(began)))s)")
        print(text)

        let imported = try await AudioImport.prepare(directory.appendingPathComponent("sample.wav"), projectID: UUID(), root: store.root)
        let importedText = try await TranscriptionWorker(paths: paths).run(session: imported, directory: store.directory(for: imported)) { _, _, _ in }
        try require(importedText.contains { $0.text.lowercased().contains("country") } &&
                    importedText.allSatisfy { $0.source == imported.tracks[0].label }, "Local engine transcribes the imported working copy")
        print("PASS: imported audio transcribes locally with playback source labels")

        let cancelled = TranscriptionWorker(paths: paths)
        cancelled.cancel()
        do {
            _ = try await cancelled.run(session: integration, directory: directory) { _, _, _ in }
            throw AppError.message("CHECK FAILED: cancellation was ignored")
        } catch is CancellationError { print("PASS: cancellation stops transcription and keeps original audio") }
        try require(FileManager.default.fileExists(atPath: directory.appendingPathComponent("sample.wav").path), "Cancellation retains audio")

        let running = TranscriptionWorker(paths: paths)
        let task = Task { try await running.run(session: integration, directory: directory) { _, _, _ in } }
        try await Task.sleep(nanoseconds: 500_000_000)
        running.cancel()
        do {
            _ = try await task.value
            throw AppError.message("CHECK FAILED: running process ignored cancellation")
        } catch is CancellationError { print("PASS: in-flight engine process terminates on cancellation") }

        // A silent two-hour file exercises long-session chunking without running 60 model jobs.
        let silenceURL = directory.appendingPathComponent("silence.caf")
        try createSilence(at: silenceURL, seconds: 7200)
        integration.tracks = [AudioTrack(filename: "silence.caf", label: "Microphone")]
        let silent = try await TranscriptionWorker(paths: paths).run(session: integration, directory: directory) { _, _, _ in }
        try require(silent.isEmpty, "Two-hour silence does not hallucinate text or need whole-file loading")
        print("PASS: two-hour recording chunk path, silent audio skips inference")
    }

    static func createSilence(at url: URL, seconds: Int) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000)!
        buffer.frameLength = 16000
        memset(buffer.floatChannelData![0], 0, 16000 * MemoryLayout<Float>.size)
        for _ in 0..<seconds { try file.write(from: buffer) }
    }
}
