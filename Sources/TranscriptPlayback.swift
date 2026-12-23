import AVFoundation
import Combine

struct TranscriptAudioRange: Equatable {
    let fileStart: Double
    let fileEnd: Double
    let offset: Double
    var start: Double { fileStart + offset }
    var end: Double { fileEnd + offset }

    init(start: Double, end: Double, offset: Double, fileDuration: Double) throws {
        guard [start, end, offset, fileDuration].allSatisfy(\.isFinite), end > start, fileDuration > 0 else {
            throw AppError.message("This section does not have a playable time range.")
        }
        fileStart = max(0, start - offset)
        fileEnd = min(fileDuration, end - offset)
        self.offset = offset
        guard fileEnd > fileStart else { throw AppError.message("This section falls outside the recorded audio track.") }
    }
}

extension Session {
    func playbackTrack(source: String) throws -> AudioTrack {
        if let track = tracks.first(where: { $0.label == source }) { return track }
        if tracks.count == 1, let track = tracks.first { return track }
        throw AppError.message("No recording track matches this section’s audio source.")
    }
    func playbackEnd(for segment: TranscriptSegment) -> Double {
        if segment.end > segment.start { return segment.end }
        // Some punctuation/recognizer fragments have a zero duration. Use the
        // next marker so those fragments can still be checked against the audio.
        return transcript.filter { $0.source == segment.source && $0.start > segment.start }.map(\.start).min()
            ?? min(duration, segment.start + 1)
    }
}

/// AVPlayer streams the saved file. No hour-long audio buffer or AI model is loaded.
@MainActor
final class TranscriptPlayback: ObservableObject {
    @Published private(set) var clipID: String?
    @Published private(set) var title = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var position = 0.0
    @Published private(set) var range: TranscriptAudioRange?
    @Published private(set) var message: String?
    private var player: AVPlayer?
    private let devices: AudioDevices
    private var outputSubscription: AnyCancellable?
    var outputDeviceUID: String? { player?.audioOutputDeviceUniqueID }

    init(devices: AudioDevices) {
        self.devices = devices
        outputSubscription = devices.$output.sink { [weak self] route in
            guard let self, let player = self.player else { return }
            do { try self.applyOutput(route, to: player) }
            catch { self.stop(); self.message = error.localizedDescription }
        }
    }

    private func applyOutput(_ route: AudioRoute, to player: AVPlayer) throws {
        // nil lets AVPlayer follow the system, including output changes during playback.
        player.audioOutputDeviceUniqueID = route.preference.isEmpty ? nil : try route.resolve().id
    }

    private var observer: Any?
    private var ended: NSObjectProtocol?
    private var failed: NSObjectProtocol?
    private var generation = UUID()
    private var seekGeneration = UUID()

    func play(url: URL, id: String, title: String, start: Double, end: Double, offset: Double) async {
        if clipID == id, player != nil, !isLoading { await toggle(); return }
        stop()
        let token = generation
        clipID = id; self.title = title; isLoading = true
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            guard generation == token else { return }
            guard try await asset.load(.isPlayable) else { throw AppError.message("This recording could not be played.") }
            guard generation == token else { return }
            let range = try TranscriptAudioRange(start: start, end: end, offset: offset, fileDuration: duration)
            self.range = range; position = range.start
            let item = AVPlayerItem(asset: asset)
            // The audio engine itself enforces the stop boundary, independently
            // of UI timers or scrolling/editing work on the main thread.
            item.forwardPlaybackEndTime = CMTime(seconds: range.fileEnd, preferredTimescale: 16000)
            let player = AVPlayer(playerItem: item)
            devices.refresh()
            try applyOutput(devices.output, to: player)
            self.player = player
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
                Task { @MainActor in
                    guard let self, self.generation == token, time.seconds.isFinite else { return }
                    self.position = min(range.end, max(range.start, time.seconds + offset))
                }
            }
            ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    guard (self.player?.currentTime().seconds ?? 0) >= range.fileEnd - 0.03 else { return }
                    self.isPlaying = false; self.position = range.end
                }
            }
            failed = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.isPlaying = false; self.message = "Playback stopped. Try replaying this section."
                }
            }
            let ready = await player.seek(to: CMTime(seconds: range.fileStart, preferredTimescale: 16000), toleranceBefore: .zero, toleranceAfter: .zero)
            guard generation == token else { return }
            guard ready else { throw AppError.message("Could not seek to this section of the recording.") }
            isLoading = false; isPlaying = true; player.play()
        } catch {
            guard generation == token else { return }
            stop(); message = error.localizedDescription
        }
    }

    func toggle() async {
        guard let player, let range, !isLoading else { return }
        if isPlaying { player.pause(); isPlaying = false; return }
        let token = generation
        if position >= range.end - 0.03 {
            _ = await player.seek(to: CMTime(seconds: range.fileStart, preferredTimescale: 16000), toleranceBefore: .zero, toleranceAfter: .zero)
            guard generation == token else { return }
            position = range.start
        }
        isPlaying = true; player.play()
    }
    func seek(to seconds: Double) async {
        guard let player, let range, seconds.isFinite else { return }
        let token = generation, resume = isPlaying, seek = UUID()
        seekGeneration = seek
        let target = min(range.end, max(range.start, seconds))
        player.pause()
        _ = await player.seek(to: CMTime(seconds: target - range.offset, preferredTimescale: 16000), toleranceBefore: .zero, toleranceAfter: .zero)
        guard generation == token, seekGeneration == seek else { return }
        position = target
        isPlaying = resume && target < range.end
        if isPlaying { player.play() }
    }
    func stop() {
        generation = UUID()
        seekGeneration = UUID()
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        if let failed { NotificationCenter.default.removeObserver(failed) }
        observer = nil; ended = nil; failed = nil; player = nil
        clipID = nil; range = nil; isPlaying = false; isLoading = false; position = 0; message = nil
    }
}
