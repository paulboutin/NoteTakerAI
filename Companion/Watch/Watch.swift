import SwiftUI
import WatchConnectivity
import AVFoundation

@main
struct WristApp: App {
    @StateObject private var recorder = WristRecorder()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing: 8) {
                    if let date = recorder.started {
                        Text(recorder.streaming ? "Mac Mic" : "Recording")
                            .font(.headline).foregroundStyle(.red)
                        Text(date, style: .timer).monospacedDigit().font(.title2)
                        Button("Stop", systemImage: "stop.fill", action: recorder.stop)
                            .buttonStyle(.borderedProminent).tint(.red)
                    } else if recorder.starting {
                        ProgressView("Starting…")
                    } else {
                        Button("Record", systemImage: "record.circle") { Task { await recorder.start(live: false) } }
                            .buttonStyle(.borderedProminent).tint(.red)
                        Button("Mac Mic", systemImage: "desktopcomputer") { Task { await recorder.start(live: true) } }
                        if recorder.waiting > 0 {
                            Button("Sync \(recorder.waiting)", systemImage: "arrow.triangle.2.circlepath") { recorder.sync() }
                        }
                    }
                    Text(recorder.message).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .onChange(of: phase) { _, value in if value == .active { recorder.sync() } }
        }
    }
}

@MainActor
final class WristRecorder: NSObject, ObservableObject, WCSessionDelegate, AVAudioRecorderDelegate {
    @Published var started: Date?
    @Published var starting = false
    @Published var streaming = false
    @Published var waiting = 0
    @Published var message = "Record here or use this mic in NoteTakerAI."
    private var recorder: AVAudioRecorder?
    private var live: WristMic?
    private var interruption: NSObjectProtocol?
    private let folder = URL.applicationSupportDirectory.appending(path: "Recordings")
    private var delivered: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "receivedOnMac") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "receivedOnMac") }
    }

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                               object: nil, queue: .main) { [weak self] note in
            guard (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, self.started != nil else { return }
                self.stop()
                self.message = "Audio interrupted. Check your recording."
            }
        }
    }

    func start(live useMic: Bool) async {
        guard !starting, started == nil else { return }
        starting = true
        defer { starting = false }
        guard await AVAudioApplication.requestRecordPermission() else { message = "Allow microphone access in Settings."; return }
        if useMic && !WCSession.default.isReachable { message = "Open NoteTakerAI on your iPhone."; return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            if useMic {
                let mic = WristMic()
                live = mic
                try mic.start { [weak self, weak mic] in
                    Task { @MainActor in
                        guard let self, let mic, self.live === mic else { return }
                        self.stop()
                        self.message = "Link lost. Check the iPhone and Mac apps."
                    }
                }
                message = "Live only. Start recording on your Mac."
            } else {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appending(path: WatchClip().filename)
                let recording = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
                    AVSampleRateKey: 16000, AVEncoderBitRateKey: 48000
                ])
                recording.delegate = self
                guard recording.record() else { throw CocoaError(.fileWriteUnknown) }
                recorder = recording
                message = "Saving on Watch"
            }
            streaming = useMic
            started = Date()
        } catch {
            stop()
            message = error.localizedDescription
        }
    }

    func stop() {
        let wasLive = live != nil
        live?.stop()
        live = nil
        recorder?.stop()
        recorder = nil
        started = nil
        streaming = false
        try? AVAudioSession.sharedInstance().setActive(false)
        message = wasLive ? "Mac Mic stopped" : "Saved on Watch"
        sync()
    }

    func sync() {
        let sent = delivered
        let queue = WatchClip.list(folder).filter { !sent.contains($0.filename) && $0.filename != recorder?.url.lastPathComponent }
        waiting = queue.count
        let session = WCSession.default
        guard session.activationState == .activated, !queue.isEmpty else { return }
        let inFlight = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?["clip"] as? String })
        for clip in queue where !inFlight.contains(clip.filename) {
            let url = folder.appending(path: clip.filename)
            guard let file = try? AVAudioFile(forReading: url), file.length > 0 else {
                message = "A recording could not be read."; continue
            }
            session.transferFile(url, metadata: ["clip": clip.filename])
        }
        if started == nil { message = "Queued. Open the iPhone app to sync." }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            if let error { self.message = error.localizedDescription }
            else { self.sync() }
        }
    }
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        Task { @MainActor in
            guard self.started == nil, self.waiting > 0 else { return }
            self.message = error == nil ? "Sent to iPhone. Waiting for Mac." : "Saved here. Tap Sync to retry."
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let name = userInfo["saved"] as? String, let clip = WatchClip(name) else { return }
        Task { @MainActor in
            self.delivered.insert(clip.filename)
            self.sync()
            if self.started == nil && self.waiting == 0 { self.message = "Saved on Mac" }
        }
    }
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            if self.recorder === recorder { self.stop() }
            if !flag { self.message = "Recording interrupted. Check your audio." }
        }
    }
}

/// A distinct, user-started live mode. Bound the number of interactive messages
/// and stop on backpressure instead of silently dropping speech.
final class WristMic: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let capacity = DispatchSemaphore(value: 8)
    private var installed = false
    func start(failure: @escaping @Sendable () -> Void) throws {
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: target) else { throw CocoaError(.fileReadUnsupportedScheme) }
        node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.2), format: format) { [capacity] buffer, _ in
            let frames = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / format.sampleRate)) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: frames) else { failure(); return }
            var used = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if used { status.pointee = .noDataNow; return nil }
                used = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil else { failure(); return }
            guard out.frameLength > 0 else { return }
            guard capacity.wait(timeout: .now()) == .success else { failure(); return }
            let data = Data(bytes: out.int16ChannelData![0], count: Int(out.frameLength) * 2)
            WCSession.default.sendMessageData(data, replyHandler: { response in
                capacity.signal()
                if response.first != 1 { failure() }
            }, errorHandler: { _ in capacity.signal(); failure() })
        }
        installed = true
        try engine.start()
    }
    func stop() {
        if installed { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
        if WCSession.default.isReachable { WCSession.default.sendMessageData(Data(), replyHandler: { _ in }, errorHandler: nil) }
    }
}
