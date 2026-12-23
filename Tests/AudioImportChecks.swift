import AVFoundation

func checkAudioImport(in directory: URL) async throws {
    let store = try SessionStore(root: directory.appendingPathComponent("Imported"))
    let project = UUID()
    let source = directory.appendingPathComponent("Conversation 01.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
    buffer.frameLength = buffer.frameCapacity
    for i in 0..<48_000 {
        buffer.floatChannelData![0][i] = 0
        buffer.floatChannelData![1][i] = 0.5 * sin(2 * .pi * 440 * Float(i) / 48_000)
    }
    do {
        let file = try AVAudioFile(forWriting: source, settings: format.settings)
        try file.write(from: buffer)
    }
    let original = try Data(contentsOf: source)
    let imported = try await AudioImport.prepare(source, projectID: project, root: store.root)
    try require(imported.title == "Conversation 01" && imported.projectID == project && imported.mode == .imported &&
                imported.status == .ready && abs(imported.duration - 1) < 0.01, "Import attaches the correct title, project and duration")
    try require(try Data(contentsOf: source) == original, "Original audio stays untouched")
    try FileManager.default.removeItem(at: source)
    let track = try imported.playbackTrack(source: "Imported Audio")
    let copy = store.directory(for: imported).appendingPathComponent(track.filename)
    let file = try AVAudioFile(forReading: copy)
    let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16000)!
    try file.read(into: audio)
    try require(file.processingFormat.channelCount == 1 && file.processingFormat.sampleRate == 16_000 && audio.frameLength > 15900,
                "Playable independent mono copy at the transcription sample rate")
    try require(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength)).contains(where: { abs($0) > 0.1 }),
                "Downmix includes speech from the second channel")
    let archive = try SessionStore(root: directory.appendingPathComponent("Saved"))
    var old = imported
    old.editedText = "Do not import this."
    old.projectID = UUID()
    old.tracks = [AudioTrack(filename: "microphone.caf", label: "Microphone"),
                  AudioTrack(filename: "computer.caf", label: "Mac audio", offset: 0.75)]
    try archive.save(old)
    let folder = archive.directory(for: old)
    for track in old.tracks {
        try FileManager.default.copyItem(at: copy, to: folder.appendingPathComponent(track.filename))
    }
    let restored = try await AudioImport.prepare(folder, projectID: project, root: store.root)
    try require(restored.id != old.id && restored.projectID == project && restored.displayText.isEmpty &&
                restored.tracks.map(\.label) == ["Microphone", "Mac audio"] && restored.tracks.last?.offset == 0.75 &&
                abs(restored.duration - 1.75) < 0.02, "Reimport keeps both tracks and offsets without inheriting project data or edits")
    let saved = try store.load()
    try require(saved.sessions.count == 2 && saved.unreadable == 0, "Imported recordings survive restart")
    let bad = directory.appendingPathComponent("invalid.m4a")
    try Data("not audio".utf8).write(to: bad)
    old.tracks[1].filename = "../outside.caf"
    try archive.save(old)
    for url in [bad, folder] {
        do { _ = try await AudioImport.prepare(url, projectID: project, root: store.root) }
        catch { continue }
        throw AppError.message("CHECK FAILED: accepted a broken recording")
    }
    let task = Task {
        try await AudioImport.prepare(copy, projectID: project, root: store.root) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    do {
        _ = try await task.value
        throw AppError.message("CHECK FAILED: import ignored cancellation")
    } catch is CancellationError {}
    try require(try FileManager.default.contentsOfDirectory(atPath: store.root.path).count == 2, "Failed/cancelled imports leave no partial folders")
    print("PASS: stereo import, downmix, playable independent audio, project isolation, multi-track reimport, invalid input and cancellation")
}
