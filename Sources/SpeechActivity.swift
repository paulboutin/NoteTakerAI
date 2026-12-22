import AVFoundation
import Foundation

/// Lightweight microphone activity feedback, independent of recognizer latency.
/// No UI notifications or timers run on the audio render thread.
final class SpeechActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var lastVoice = -Double.infinity

    func observe(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { return }
        var loudest = 0.0
        for channel in 0..<Int(buffer.format.channelCount) {
            var sum = 0.0, count = 0
            for index in stride(from: 0, to: Int(buffer.frameLength), by: 4) {
                let sample = Double(channels[channel][index * buffer.stride])
                sum += sample * sample; count += 1
            }
            loudest = max(loudest, sqrt(sum / Double(max(1, count))))
        }
        observe(level: loudest, at: ProcessInfo.processInfo.systemUptime)
    }
    func observe(level: Double, at time: TimeInterval) {
        guard level.isFinite, level >= 0.004, time.isFinite else { return }
        lock.lock(); lastVoice = time; lock.unlock()
    }
    func isRecent(at time: TimeInterval) -> Bool {
        lock.lock(); let voice = lastVoice; lock.unlock()
        return time >= voice && time - voice < 0.28
    }
    func reset() { lock.lock(); lastVoice = -Double.infinity; lock.unlock() }
}
