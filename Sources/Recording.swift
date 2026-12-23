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
final class Recorder {
    private weak var watch: WatchReceiver?
    private var microphone: MicrophoneInput?
    private var relay: MicrophoneRelay?
    private var inputFailure: String?
    private var stream: SCStream?
    private var writer: SystemAudioWriter?
    private var beganAt: Date?
    var onFailure: ((String, Bool) -> Void)?

    func start(in directory: URL, mode: CaptureMode, devices: AudioDevices, watch: WatchReceiver) async throws {
        if !mode.usesWatch {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw AppError.message("Microphone permission is required to record from this Mac.")
            }
        }
        var filter: SCContentFilter?
        if mode.includesMac {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { throw AppError.message("No display is available for Mac audio capture.") }
            filter = SCContentFilter(display: display, excludingWindows: [])
        }
        let destination = directory.appendingPathComponent("microphone.caf")
        inputFailure = nil
        do {
            if mode.usesWatch {
                guard watch.micAvailable else { throw AppError.message("Start Mac Mic on your Watch and keep the iPhone app open.") }
                let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
                let relay = try MicrophoneRelay(format: format, url: destination) { [weak self] message in
                    Task { @MainActor in self?.interruptWatch(message) }
                }
                self.watch = watch
                self.relay = relay
                watch.microphone = { [weak relay] data in
                    let frames = AVAudioFrameCount(data.count / 2)
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
                    buffer.frameLength = frames
                    data.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer.int16ChannelData![0], count: data.count))
                    relay?.append(buffer)
                }
                watch.interrupted = { [weak self] in self?.interruptWatch("Watch microphone disconnected. Check the saved audio.") }
            } else {
                devices.refresh()
                let input = try MicrophoneInput(device: devices.input.resolve())
                let relay = try MicrophoneRelay(format: input.format, url: destination) { [weak self, weak input] message in
                    Task { @MainActor in
                        guard let input else { return }
                        self?.interrupt(input, message: message)
                    }
                }
                self.relay = relay
                microphone = input
                try input.start(receive: { buffer in relay.append(buffer) }, interrupted: { [weak self, weak input] in
                    guard let input else { return }
                    self?.interrupt(input, message: "Microphone disconnected or changed. Check the saved audio.")
                })
            }
            let startTime = CMClockGetTime(CMClockGetHostTimeClock())
            beganAt = Date()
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
            if let inputFailure { throw AppError.message(inputFailure) }
        } catch {
            _ = await stop()
            throw error
        }
    }

    func stop() async -> (duration: Double, tracks: [AudioTrack], notice: String?) {
        let duration = beganAt.map { Date().timeIntervalSince($0) } ?? 0
        let label = watch == nil ? "Microphone" : "Apple Watch"
        watch?.microphone = nil
        watch?.interrupted = nil
        watch = nil
        microphone?.stop()
        microphone = nil
        let pending = relay
        relay = nil
        if let stream { try? await stream.stopCapture() }
        stream = nil
        var tracks = [AudioTrack(filename: "microphone.caf", label: label)]
        let writeFailure = await pending?.finishRecording()
        var notice = inputFailure ?? writeFailure
        if let writer {
            let result = writer.finish()
            if result.hasAudio { tracks.append(AudioTrack(filename: "computer.caf", label: "Mac audio", offset: result.offset)) }
            notice = notice ?? result.failure
            if !result.hasAudio && notice == nil { notice = "No Mac audio was received. The microphone recording was kept." }
        }
        writer = nil
        beganAt = nil
        return (duration, tracks, notice)
    }

    private func interruptWatch(_ message: String) {
        guard watch != nil, inputFailure == nil else { return }
        inputFailure = message
        onFailure?(message, true)
    }

    private func interrupt(_ input: MicrophoneInput, message: String) {
        guard microphone === input, inputFailure == nil else { return }
        inputFailure = message
        onFailure?(message, true)
    }
}
