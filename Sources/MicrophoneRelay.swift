import AVFoundation

/// Copies the ephemeral tap buffer, converts on a serial utility queue, and caps
/// queued microphone work at two seconds even if the helper stops reading.
final class MicrophoneRelay: @unchecked Sendable {
    private let queue = DispatchQueue(label: "NoteTakerAI.microphone", qos: .utility)
    private let lock = NSLock()
    private var accepting = true, cancelled = false
    private var queuedFrames = 0
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private enum Destination {
        case dictation(WhisperDictationWorker)
        case recording(AVAudioFile)
    }
    private let destination: Destination
    private var failureMessage: String?
    private let failure: @Sendable (String) -> Void

    convenience init(format: AVAudioFormat, worker: WhisperDictationWorker, failure: @escaping @Sendable (String) -> Void) throws {
        try self.init(format: format, destination: .dictation(worker), failure: failure)
    }

    convenience init(format: AVAudioFormat, url: URL, failure: @escaping @Sendable (String) -> Void) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try self.init(format: format, destination: .recording(file), failure: failure)
    }

    private init(format: AVAudioFormat, destination: Destination, failure: @escaping @Sendable (String) -> Void) throws {
        outputFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        guard let converter = AVAudioConverter(from: format, to: outputFormat) else { throw AppError.message("Could not convert the microphone to 16 kHz audio.") }
        self.converter = converter; self.destination = destination; self.failure = failure
    }
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard accepting else { lock.unlock(); return }
        guard queuedFrames + Int(buffer.frameLength) <= Int(buffer.format.sampleRate * 2) else {
            accepting = false; lock.unlock(); report("Microphone processing fell behind. Capture stopped."); return
        }
        // Finish must enqueue its flush after every buffer accepted by this tap.
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            lock.unlock(); report("Could not allocate a microphone buffer."); return
        }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, destination) {
            if let fromData = from.mData, let toData = to.mData { memcpy(toData, fromData, Int(from.mDataByteSize)) }
        }
        queuedFrames += Int(copy.frameLength)
        queue.async {
            defer { self.lock.lock(); self.queuedFrames -= Int(copy.frameLength); self.lock.unlock() }
            self.lock.lock(); let cancelled = self.cancelled; self.lock.unlock()
            guard !cancelled else { return }
            do { try self.convert(copy) }
            catch { self.report("Could not process microphone audio: \(error.localizedDescription)") }
        }
        lock.unlock()
    }
    private func convert(_ buffer: AVAudioPCMBuffer?) throws {
        let frames = buffer.map { Int(ceil(Double($0.frameLength) * 16000 / $0.format.sampleRate)) + 128 } ?? 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames)) else { throw AppError.message("Could not allocate a conversion buffer.") }
        var supplied = false
        repeat {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if let buffer, !supplied { supplied = true; inputStatus.pointee = .haveData; return buffer }
                inputStatus.pointee = buffer == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let error { throw error }
            if output.frameLength > 0 {
                switch destination {
                case .dictation(let worker):
                    try worker.append(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
                case .recording(let file):
                    try file.write(from: output)
                }
            }
            if status != .haveData || output.frameLength == 0 { break }
        } while true
    }
    func finish(completion: @escaping @Sendable (String?) -> Void = { _ in }) {
        lock.lock(); accepting = false; lock.unlock()
        queue.async {
            self.lock.lock(); let cancelled = self.cancelled; self.lock.unlock()
            if !cancelled {
                do {
                    try self.convert(nil)
                    if case .dictation(let worker) = self.destination { try worker.finishInput() }
                } catch { self.report("Could not finish microphone audio: \(error.localizedDescription)") }
            }
            if case .recording(let file) = self.destination { file.close() }
            self.lock.lock(); let message = self.failureMessage; self.lock.unlock()
            completion(message)
        }
    }

    func finishRecording() async -> String? {
        await withCheckedContinuation { continuation in
            finish { continuation.resume(returning: $0) }
        }
    }
    private func report(_ message: String) {
        lock.lock()
        guard !cancelled else { lock.unlock(); return }
        cancelled = true; accepting = false; failureMessage = message; lock.unlock()
        failure(message)
        if case .dictation(let worker) = destination { worker.cancel() }
    }
    func cancel() { lock.lock(); accepting = false; cancelled = true; lock.unlock() }
}
