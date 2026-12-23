import SwiftUI
import WatchConnectivity
import Network
import VisionKit
import UIKit

@main
struct PhoneApp: App {
    @StateObject private var relay = PhoneRelay()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RelayView(relay: relay)
                .onChange(of: phase, initial: true) { _, value in
                    if value == .active { relay.resume() }
                    if value == .background { relay.suspend() }
                }
        }
    }
}

@MainActor
final class PhoneRelay: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var paired = WatchPair.load() != nil
    @Published private(set) var connected = false
    @Published private(set) var live = false
    @Published private(set) var watchStatus = "Checking Apple Watch…"
    @Published private(set) var watchInstalled = false
    @Published private(set) var status = "Waiting for Mac"
    @Published private(set) var clips: [WatchClip] = []
    @Published var error: String?
    private var link: WatchLink?
    private var retry: DispatchWorkItem?
    private var micTimeout: Task<Void, Never>?
    private var active = false
    private var sending: WatchClip?
    private var file: FileHandle?
    private var mac = WatchPair.load()
    nonisolated private static var folder: URL { URL.applicationSupportDirectory.appending(path: "Outbox") }

    override init() {
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }
    func pair(_ code: String) {
        guard let pair = WatchPair(code: code) else { error = "Use the code from Apple Watch settings on your Mac."; return }
        do {
            try pair.save()
            mac = pair
            paired = true
            error = nil
            resume()
        } catch { self.error = error.localizedDescription }
    }
    func forget() {
        do { try WatchPair.forget() } catch { self.error = error.localizedDescription; return }
        mac = nil
        paired = false
        suspend()
    }
    func suspend() {
        active = false
        endMic()
        retry?.cancel()
        link?.close()
        status = "Waiting for Mac"
    }

    private func endMic() {
        micTimeout?.cancel()
        micTimeout = nil
        if live { live = false }
        updateIdleTimer()
    }

    private func receivedMicAudio() {
        if !live {
            live = true
            updateIdleTimer()
        }
        micTimeout?.cancel()
        micTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.endMic()
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = active && (live || file != nil)
    }

    func resume() {
        active = true
        refreshWatch()
        clips = WatchClip.list(Self.folder)
        guard let mac, link == nil else { pump(); return }
        status = "Looking for your Mac…"
        let endpoint = NWEndpoint.service(name: mac.name, type: WatchPair.type, domain: "local.", interface: nil)
        let peer = WatchLink(NWConnection(to: endpoint, using: mac.parameters))
        link = peer
        peer.connected = { [weak self] in
            self?.status = "Connected to Mac"
            self?.connected = true
            self?.pump()
        }
        peer.disconnected = { [weak self] reason in
            guard let self else { return }
            self.link = nil
            self.connected = false
            self.sending = nil
            try? self.file?.close()
            self.file = nil
            self.endMic()
            self.status = reason
            if self.active {
                let item = DispatchWorkItem { [weak self] in self?.resume() }
                self.retry = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
            }
        }
        peer.received = { [weak self] kind, data in
            guard let self, kind == .saved, let clip = self.sending, data == Data(clip.filename.utf8) else { return }
            // Only release the relay copy after the Mac has committed its own file.
            if WCSession.default.activationState == .activated {
                WCSession.default.transferUserInfo(["saved": clip.filename])
            }
            try FileManager.default.removeItem(at: Self.folder.appending(path: clip.filename))
            self.sending = nil
            self.status = "Saved on Mac"
            self.pump()
        }
        peer.start()
    }
    private func pump() {
        clips = WatchClip.list(Self.folder)
        guard active, sending == nil, let clip = clips.first, let link, link.ready else { return }
        do {
            let handle = try FileHandle(forReadingFrom: Self.folder.appending(path: clip.filename))
            let bytes = try handle.seekToEnd()
            try handle.seek(toOffset: 0)
            let header = WatchTransfer(filename: clip.filename, bytes: Int64(bytes))
            let data = try JSONEncoder().encode(header)
            sending = clip
            file = handle
            updateIdleTimer()
            status = "Sending recording…"
            link.send(.begin, data)
            sendChunk()
        } catch { self.error = error.localizedDescription }
    }
    private func sendChunk() {
        guard let link, link.ready, let file else { return }
        do {
            if let bytes = try file.read(upToCount: WatchLink.chunkSize), !bytes.isEmpty {
                link.send(.audio, bytes) { [weak self] ok in if ok { self?.sendChunk() } }
            } else {
                try file.close()
                self.file = nil
                updateIdleTimer()
                link.send(.end)
            }
        } catch { link.close(error.localizedDescription) }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let name = file.metadata?["clip"] as? String, let clip = WatchClip(name) else { return }
        do {
            var folder = Self.folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let final = folder.appending(path: clip.filename)
            // WCSession deletes the temporary URL when this delegate method returns.
            if !FileManager.default.fileExists(atPath: final.path) {
                try FileManager.default.moveItem(at: file.fileURL, to: final)
            }
            Task { @MainActor in self.pump() }
        } catch { Task { @MainActor in self.error = error.localizedDescription } }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                             replyHandler: @escaping (Data) -> Void) {
        Task { @MainActor in
            guard self.active, let link = self.link, link.ready,
                  messageData.count <= WatchLink.chunkSize, messageData.count.isMultiple(of: 2) else {
                replyHandler(Data([0])); return
            }
            if messageData.isEmpty { self.endMic() } else { self.receivedMicAudio() }
            link.send(messageData.isEmpty ? .stopMic : .microphone, messageData) { ok in replyHandler(Data([ok ? 1 : 0])) }
        }
    }
    private func refreshWatch() {
        guard WCSession.isSupported() else {
            watchStatus = "Apple Watch unavailable"
            watchInstalled = false
            return
        }
        let session = WCSession.default
        guard session.activationState == .activated else {
            watchInstalled = false
            watchStatus = "Checking Apple Watch…"
            return
        }
        watchInstalled = session.isPaired && session.isWatchAppInstalled
        if !session.isPaired { watchStatus = "No Apple Watch paired" }
        else if !watchInstalled { watchStatus = "Waiting for Watch app installation" }
        else { watchStatus = "Installed on Apple Watch" }
        #if DEBUG
        print("NoteTakerAI Watch status: \(watchStatus)")
        #endif
    }
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            self.refreshWatch()
            if let error { self.watchStatus = error.localizedDescription }
        }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.refreshWatch() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.refreshWatch() }
    }
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}

private struct RelayView: View {
    @ObservedObject var relay: PhoneRelay
    @State private var scan = false
    @State private var forget = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    if relay.paired {
                        Label(relay.status, systemImage: relay.connected ? "checkmark.circle.fill" : "desktopcomputer")
                            .foregroundStyle(relay.connected ? Color.green : .primary)
                        if relay.live {
                            Label("Watch mic live", systemImage: "mic.fill").foregroundStyle(.red)
                        }
                        if !relay.connected { Button("Reconnect") { relay.suspend(); relay.resume() } }
                        Button("Unpair Mac", role: .destructive) { forget = true }
                    } else {
                        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                            Button("Scan Mac Code", systemImage: "qrcode.viewfinder") { scan = true }
                        }
                        PasteButton(payloadType: String.self) { codes in
                            if let code = codes.first { relay.pair(code) }
                        }
                    }
                } header: { Text("Mac connection") } footer: {
                    Text(relay.paired ? "Keep this app open on the same Wi-Fi as your Mac while syncing or using Mac Mic."
                        : "On Mac, open NoteTakerAI → Settings → Apple Watch. Enable sync, then scan or paste the pairing code. Pending recordings will go to that Mac.")
                }
                if let error = relay.error { Text(error).foregroundStyle(.red) }
                Section {
                    Label(relay.watchStatus, systemImage: relay.watchInstalled ? "checkmark.circle.fill" : "applewatch")
                        .foregroundStyle(relay.watchInstalled ? Color.green : .primary)
                } header: { Text("Apple Watch") } footer: {
                    if !relay.watchInstalled {
                        Text("In the Watch app on your iPhone, select your watch, then look for NoteTakerAI under My Watch → Available Apps.")
                    }
                }
                Section {
                    if relay.clips.isEmpty {
                        Label("No recordings waiting", systemImage: "tray")
                    } else {
                        ForEach(relay.clips) { clip in
                            Label(clip.date.formatted(date: .abbreviated, time: .shortened), systemImage: "waveform")
                        }
                    }
                } header: { Text("Waiting to sync") } footer: {
                    Text("Record on your Apple Watch anywhere. Open this app to deliver new recordings to your Mac for transcription.")
                }
            }
            .navigationTitle("NoteTakerAI")
            .confirmationDialog("Keep pending recordings and disconnect this Mac?", isPresented: $forget) {
                Button("Unpair Mac", role: .destructive) { relay.forget() }
            }
            .sheet(isPresented: $scan) {
                NavigationStack {
                    Scanner { code in
                        scan = false
                        relay.pair(code)
                    }.navigationTitle("Scan Mac Code").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Cancel") { scan = false } }
                }
            }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeCoordinator() -> Delegate { Delegate(found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        scanner.delegate = context.coordinator
        DispatchQueue.main.async { try? scanner.startScanning() }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    final class Delegate: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        var finished = false
        init(_ found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case let .barcode(code) in addedItems where !finished {
                if let value = code.payloadStringValue, WatchPair(code: value) != nil {
                    finished = true
                    dataScanner.stopScanning()
                    found(value)
                }
            }
        }
    }
}
