import AVFoundation
import Foundation

/// Make an independent, playable 16 kHz working copy before publishing a session.
/// Decoding runs off the main actor, one sample buffer at a time.
enum AudioImport {
    private struct Recording: Decodable {
        let title: String
        let tracks: [AudioTrack]
    }

    static func prepare(_ url: URL, projectID: UUID, root: URL, watch: WatchClip? = nil,
                        progress: @Sendable (Double) -> Void = { _ in }) async throws -> Session {
        try Task.checkCancellation()
        guard url.isFileURL else { throw AppError.message("Choose a local audio or video file.") }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let directory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let source: Recording
        if directory {
            // Reimport audio and timing only. Never reuse IDs, project links, or edits.
            let manifest = url.appendingPathComponent("session.json")
            guard (try? manifest.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: manifest, options: .mappedIfSafe),
                  let recording = try? JSONDecoder().decode(Recording.self, from: data),
                  (1...2).contains(recording.tracks.count),
                  Set(recording.tracks.map(\.label)).count == recording.tracks.count else {
                throw AppError.message("Select audio files or a folder created by Save Recording.")
            }
            source = recording
        } else {
            source = Recording(title: url.deletingPathExtension().lastPathComponent,
                               tracks: [AudioTrack(filename: url.lastPathComponent, label: "Imported Audio")])
        }
        let staging = root.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        let store = try SessionStore(root: staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        var session = Session(id: UUID(), title: source.title, createdAt: Date(), duration: 0,
                              mode: .imported, status: .ready, tracks: [], projectID: projectID)
        if let watch {
            session.id = watch.id
            session.createdAt = watch.date
            session.title = watch.title
            session.mode = .watch
        }
        let folder = store.directory(for: session)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (index, track) in source.tracks.enumerated() {
            try Task.checkCancellation()
            let input = directory ? url.appendingPathComponent(track.filename) : url
            if directory {
                guard !track.filename.contains("/"), input.pathExtension.lowercased() == "caf",
                      input.resolvingSymlinksInPath().deletingLastPathComponent().path == url.resolvingSymlinksInPath().path,
                      track.offset.isFinite, (0...86400).contains(track.offset) else {
                    throw AppError.message("The recording contains an invalid audio track.")
                }
            }
            guard try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw AppError.message("The audio file is unavailable.")
            }
            let filename = "track-\(index + 1).caf"
            let duration = try await convert(input, to: folder.appendingPathComponent(filename)) { fraction in
                progress((Double(index) + fraction) / Double(source.tracks.count))
            }
            session.tracks.append(AudioTrack(filename: filename, label: watch == nil ? track.label : "Apple Watch", offset: track.offset))
            session.duration = max(session.duration, duration + track.offset)
        }
        if watch != nil {
            try FileManager.default.copyItem(at: url, to: folder.appending(path: "original.m4a"))
        }
        try store.save(session)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent(session.id.uuidString))
        return session
    }

    private static func convert(_ input: URL, to output: URL, progress: (Double) -> Void) async throws -> Double {
        let asset = AVURLAsset(url: input)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) }
        catch {
            try Task.checkCancellation()
            throw AppError.message((error as NSError).localizedFailureReason ?? "This file is damaged or uses an unsupported audio format.")
        }
        guard !tracks.isEmpty else { throw AppError.message("No readable audio track was found.") }
        let seconds = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        let mix = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: format.settings)
        mix.alwaysCopiesSampleData = false
        guard reader.canAdd(mix) else { throw AppError.message("This audio format cannot be decoded.") }
        reader.add(mix)
        try Task.checkCancellation()
        guard reader.startReading() else { throw reader.error ?? AppError.message("Could not open the audio.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let file = try AVAudioFile(forWriting: output, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        var frames: Int64 = 0
        var lastUpdate = -1
        while let sample = mix.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try autoreleasepool {
                let count = sample.numSamples
                guard count > 0 else { return }
                guard count <= Int32.max, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                    throw AppError.message("Invalid audio buffer.")
                }
                pcm.frameLength = AVAudioFrameCount(count)
                guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
                                                                  into: pcm.mutableAudioBufferList) == noErr else {
                    throw AppError.message("Could not decode the audio samples.")
                }
                try file.write(from: pcm)
                frames += Int64(count)
            }
            if seconds.isFinite, seconds > 0 {
                let fraction = min(1, Double(frames) / 16000 / seconds)
                if Int(fraction * 100) > lastUpdate {
                    lastUpdate = Int(fraction * 100)
                    progress(fraction)
                }
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw reader.error ?? AppError.message("The audio could not be read completely.") }
        guard frames > 0 else { throw AppError.message("This recording is empty.") }
        return Double(frames) / 16000
    }
}
