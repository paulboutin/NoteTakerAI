import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Streams system audio to a CAF file. No recording-length array or audio ring buffer.
final class SystemAudioWriter: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "NoteTakerAI.system-audio", qos: .utility)
    private var file: AVAudioFile?
    private let url: URL
    private let startTime: CMTime
    private(set) var offset: Double = 0
    private(set) var failure: String?
    var onFailure: ((String) -> Void)?

    init(url: URL, startTime: CMTime) {
        self.url = url
        self.startTime = startTime
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.report("Mac audio stopped: \(error.localizedDescription). Stop and restart recording to restore it.") }
    }

    private func report(_ message: String) {
        if failure == nil { failure = message; onFailure?(message) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        append(sampleBuffer)
    }

    /// Call on queue. Kept separate from SCStream so the audio path can be tested without live capture.
    func append(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer), failure == nil,
              let description = sampleBuffer.formatDescription else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        let result = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList)
        guard result == noErr else { report("Could not read Mac audio (\(result))."); return }
        do {
            let time = CMTimeGetSeconds(CMTimeSubtract(sampleBuffer.presentationTimeStamp, startTime))
            if file == nil {
                offset = time.isFinite ? max(0, time) : 0
                file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            }
            if let file {
                // Preserve silent gaps in the source clock so transcript timestamps stay aligned.
                if time.isFinite {
                    let expectedFrame = max(0, Int64((time - offset) * format.sampleRate))
                    var gap = expectedFrame - file.length
                    if gap > Int64(format.sampleRate * 0.1) {
                        guard gap < Int64(format.sampleRate * 3600 * 24) else { throw AppError.message("Invalid audio clock.") }
                        while gap > 0 {
                            let frames = AVAudioFrameCount(min(gap, 4096))
                            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { break }
                            silence.frameLength = frames
                            for audioBuffer in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                                if let data = audioBuffer.mData { memset(data, 0, Int(audioBuffer.mDataByteSize)) }
                            }
                            try file.write(from: silence)
                            gap -= Int64(frames)
                        }
                    }
                }
                try file.write(from: buffer)
            }
        } catch { report("Could not save Mac audio: \(error.localizedDescription)") }
    }

    func finish() -> (offset: Double, failure: String?, hasAudio: Bool) {
        queue.sync {
            let hasAudio = (file?.length ?? 0) > 0
            file = nil
            return (offset, failure, hasAudio)
        }
    }
}

@MainActor
final class Recorder: NSObject, AVAudioRecorderDelegate {
    private var microphone: AVAudioRecorder?
    private var stream: SCStream?
    private var writer: SystemAudioWriter?
    private var beganAt: Date?
    var onFailure: ((String, Bool) -> Void)?

    func start(in directory: URL, mode: CaptureMode) async throws {
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard allowed else { throw AppError.message("Microphone access is required. Enable NoteTakerAI in System Settings → Privacy & Security → Microphone.") }

        // Request Mac audio permission before starting the mic, so a denied prompt leaves no hidden recording.
        var filter: SCContentFilter?
        if mode == .microphoneAndSystem {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { throw AppError.message("No display is available for Mac audio capture.") }
            filter = SCContentFilter(display: display, excludingWindows: [])
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let recorder = try AVAudioRecorder(url: directory.appendingPathComponent("microphone.caf"), settings: settings)
        recorder.delegate = self
        guard recorder.prepareToRecord() else { throw AppError.message("Could not prepare the microphone. Check the selected input in Sound settings.") }
        let startTime = CMClockGetTime(CMClockGetHostTimeClock())
        beganAt = Date()
        guard recorder.record() else { throw AppError.message("Could not start the microphone.") }
        microphone = recorder
        do {
            if let filter {
                let writer = SystemAudioWriter(url: directory.appendingPathComponent("computer.caf"), startTime: startTime)
                writer.onFailure = { [weak self] message in
                    Task { @MainActor in self?.onFailure?(message, false) }
                }
                self.writer = writer
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 16000
                config.channelCount = 1
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 1)
                config.queueDepth = 3
                // Only subscribe to audio; no screen images are saved or processed.
                let stream = SCStream(filter: filter, configuration: config, delegate: writer)
                self.stream = stream
                try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue)
                try await stream.startCapture()
            }
        } catch {
            recorder.stop()
            microphone = nil
            if let stream { try? await stream.stopCapture() }
            stream = nil
            _ = writer?.finish()
            writer = nil
            throw error
        }
    }

    func stop() async -> (duration: Double, tracks: [AudioTrack], notice: String?) {
        let duration = beganAt.map { Date().timeIntervalSince($0) } ?? 0
        microphone?.stop()
        microphone = nil
        if let stream { try? await stream.stopCapture() }
        stream = nil
        var tracks = [AudioTrack(filename: "microphone.caf", label: "Microphone")]
        var notice: String?
        if let writer {
            let result = writer.finish()
            if result.hasAudio { tracks.append(AudioTrack(filename: "computer.caf", label: "Mac audio", offset: result.offset)) }
            notice = result.failure
            if !result.hasAudio && notice == nil { notice = "No Mac audio was received. The microphone recording was kept." }
        }
        writer = nil
        beganAt = nil
        return (duration, tracks, notice)
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in self.onFailure?("Microphone recording failed: \(error?.localizedDescription ?? "Unknown error"). The recording has been stopped.", true) }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        if !flag { Task { @MainActor in self.onFailure?("Microphone recording ended unexpectedly. Check the saved audio.", true) } }
    }
}
