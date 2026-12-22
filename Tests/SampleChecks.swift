import Foundation

func checkProjectSample(project: URL) async throws {
    let recordings = project.appendingPathComponent("recordings")
    let folders = try FileManager.default.contentsOfDirectory(at: recordings, includingPropertiesForKeys: nil)
    guard let source = folders.first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("session.json").path) }) else {
        throw AppError.message("No exported sample session was found under recordings/.")
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var session = try decoder.decode(Session.self, from: Data(contentsOf: source.appendingPathComponent("session.json")))
    let originals = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        .filter { !$0.hasDirectoryPath }.map { ($0, try Data(contentsOf: $0)) }
    session.id = UUID()
    session.createdAt = Date()
    session.title = "POC review · Base + speakers"
    session.status = .ready
    session.transcript = []
    session.originalTranscript = nil
    session.editedText = nil
    session.legacyEditedTextBackup = nil
    session.speakerTurns = nil
    session.speakerNames = nil
    session.speakerCountHint = 2
    session.notice = nil
    let store = try SessionStore(root: project.appendingPathComponent(".build/feature-validation"))
    try store.save(session)
    let directory = store.directory(for: session)
    for track in session.tracks {
        try require(!track.filename.contains("/"), "Safe track filename")
        try FileManager.default.copyItem(at: source.appendingPathComponent(track.filename), to: directory.appendingPathComponent(track.filename))
    }
    let resources = project.appendingPathComponent(".build/NoteTakerAI.app/Contents/Resources")
    let engine = EnginePaths(executable: resources.appendingPathComponent("whisper-cli"), model: resources.appendingPathComponent("ggml-base.en-q5_1.bin"))
    let began = Date()
    session.transcript = try await TranscriptionWorker(paths: engine).run(session: session, directory: directory) { _, _, _ in }
    session.transcriptionSeconds = Date().timeIntervalSince(began)
    session.transcriptionModel = "Whisper base.en Q5_1"
    session.originalTranscript = session.transcript
    try require(!session.transcript.isEmpty && session.transcript.contains { !($0.words ?? []).isEmpty }, "Base emits text and word timings")
    let speakers = SpeakerEnginePaths(executable: resources.appendingPathComponent("speaker-detector"),
                                     segmentation: resources.appendingPathComponent("segmentation.int8.onnx"),
                                     embedding: resources.appendingPathComponent("speaker-embedding.onnx"))
    let speakerBegan = Date()
    let turns = try await TranscriptionWorker(paths: engine).identifySpeakers(paths: speakers, session: session, directory: directory, count: 2) { _, _ in }
    try require(Set(turns.map(\.speakerID)).count == 2, "Two voices detected in the two-person sample")
    session.speakerTurns = turns
    session.transcript = SpeakerAlignment.assign(session.transcript, turns: turns)
    session.speakerDetectionSeconds = Date().timeIntervalSince(speakerBegan)
    session.status = .transcribed
    try require(Set(session.transcript.compactMap(\.speakerID)).count == 2, "Both detected voices appear in the transcript")
    try store.save(session)
    try session.displayText.write(to: directory.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
    try directory.path.write(to: project.appendingPathComponent(".build/feature-validation/latest-session-path"), atomically: true, encoding: .utf8)
    for (file, before) in originals { try require(try Data(contentsOf: file) == before, "Original export unchanged") }
    let cancelled = TranscriptionWorker(paths: engine)
    let cancellationTask = Task {
        try await cancelled.identifySpeakers(paths: speakers, session: session, directory: directory, count: 2) { _, _ in }
    }
    try await Task.sleep(nanoseconds: 500_000_000)
    cancelled.cancel()
    do {
        _ = try await cancellationTask.value
        throw AppError.message("CHECK FAILED: speaker detection ignored cancellation")
    } catch is CancellationError { print("PASS: in-flight speaker process cancels without replacing the transcript") }
    print("PASS: Base + local speaker detection on the project sample; both voices assigned; original export untouched")
    print("Base: \(Int(session.transcriptionSeconds ?? 0))s; speakers: \(Int(session.speakerDetectionSeconds ?? 0))s")
    print("Review session: \(directory.path)")
}
