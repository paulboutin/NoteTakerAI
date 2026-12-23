import AVFoundation
import Combine
import Network

/// The phone may retry a complete delivery when its acknowledgement was lost.
/// Never publish a partial file or trust a remote pathname.
final class WatchInbox {
    let root: URL
    private var pending: (clip: WatchClip, project: UUID, remaining: Int64, file: FileHandle, url: URL)?
    init(root: URL) { self.root = root }

    func begin(_ transfer: WatchTransfer, project: UUID) throws {
        abort()
        guard let clip = WatchClip(transfer.filename), (1...2_147_483_648).contains(transfer.bytes) else {
            throw AppError.message("Invalid Watch recording.")
        }
        let folder = root.appending(path: project.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appending(path: ".receiving")
        try Data().write(to: temp, options: .atomic)
        pending = (clip, project, transfer.bytes, try FileHandle(forWritingTo: temp), temp)
    }

    func append(_ data: Data) throws {
        guard let pending, !data.isEmpty, data.count <= pending.remaining else {
            throw AppError.message("Unexpected Watch audio.")
        }
        try pending.file.write(contentsOf: data)
        self.pending?.remaining -= Int64(data.count)
    }

    func finish() throws -> (WatchClip, URL?) {
        guard let pending, pending.remaining == 0 else { throw AppError.message("Incomplete Watch recording.") }
        try pending.file.synchronize()
        try pending.file.close()
        defer { abort() }
        let target = pending.url.deletingLastPathComponent().appending(path: pending.clip.filename)
        guard !FileManager.default.fileExists(atPath: receipt(pending.clip).path) else { return (pending.clip, nil) }
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.moveItem(at: pending.url, to: target)
        }
        return (pending.clip, target)
    }

    private func receipt(_ clip: WatchClip) -> URL { root.appending(path: clip.id.uuidString + ".received") }
    func complete(_ url: URL) throws {
        guard let clip = WatchClip(url.lastPathComponent) else { return }
        try Data().write(to: receipt(clip), options: .atomic)
        try FileManager.default.removeItem(at: url)
    }
    func abort() {
        guard let pending else { return }
        try? pending.file.close()
        try? FileManager.default.removeItem(at: pending.url)
        self.pending = nil
    }
}

@MainActor
final class WatchReceiver: ObservableObject {
    @Published private(set) var pair: WatchPair?
    @Published private(set) var projectID: UUID?
    @Published private(set) var status = "Off"
    @Published private(set) var micAvailable = false
    @Published private(set) var pending: [URL] = []
    @Published var problem: String?
    var onArrival: (() -> Void)?
    var microphone: ((Data) -> Void)?
    var interrupted: (() -> Void)?
    private var timeout: DispatchWorkItem?
    private var listener: NWListener?
    private var client: WatchLink?
    private var connecting: WatchLink?
    private let inbox: WatchInbox
    private static let projectKey = "watchSyncProject"
    init(root: URL) { inbox = WatchInbox(root: root) }

    func restore(projects: [RecordingProject]) {
        guard let id = UserDefaults.standard.string(forKey: Self.projectKey).flatMap(UUID.init(uuidString:)),
              projects.contains(where: { $0.id == id }), let saved = WatchPair.load() else { return }
        listen(saved, project: id)
    }

    func enable(project: UUID) {
        do {
            let key = WatchPair()
            try key.save()
            UserDefaults.standard.set(project.uuidString, forKey: Self.projectKey)
            listen(key, project: project)
        } catch { problem = error.localizedDescription }
    }
    func disable() {
        stop()
        pair = nil
        projectID = nil
        pending = []
        problem = nil
        status = "Off"
        UserDefaults.standard.removeObject(forKey: Self.projectKey)
        do { try WatchPair.forget() } catch { problem = error.localizedDescription }
    }
    func stop() {
        listener?.cancel()
        listener = nil
        connecting?.close()
        client?.close()
        stopMic()
        inbox.abort()
    }
    func retry() {
        guard let pair, let projectID else { return }
        listen(pair, project: projectID)
    }
    private func listen(_ key: WatchPair, project: UUID) {
        stop()
        pair = key
        projectID = project
        problem = nil
        let folder = inbox.root.appending(path: project.uuidString)
        pending = WatchClip.list(folder).map { folder.appending(path: $0.filename) }
        do {
            let server = try NWListener(using: key.parameters)
            listener = server
            status = "Starting…"
            server.service = NWListener.Service(name: key.name, type: WatchPair.type)
            server.newConnectionHandler = { [weak self, weak server] connection in
                MainActor.assumeIsolated {
                    guard let self, let server, self.listener === server, self.connecting == nil else {
                        connection.cancel(); return
                    }
                    self.accept(connection)
                }
            }
            server.stateUpdateHandler = { [weak self, weak server] state in
                MainActor.assumeIsolated {
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready: if self.client == nil { self.status = "Waiting for iPhone" }
                    case .failed(let error): self.problem = error.localizedDescription; self.status = "Unavailable"
                    default: break
                    }
                }
            }
            server.start(queue: .main)
        } catch { problem = error.localizedDescription; status = "Unavailable" }
        onArrival?()
    }

    private func accept(_ connection: NWConnection) {
        let link = WatchLink(connection)
        connecting = link
        link.connected = { [weak self, weak link] in
            guard let self, let link else { return }
            self.client?.close()
            self.client = link
            self.connecting = nil
            self.status = "iPhone connected"
        }
        link.disconnected = { [weak self, weak link] _ in
            guard let self, let link else { return }
            if self.connecting === link { self.connecting = nil }
            if self.client === link {
                self.client = nil
                self.inbox.abort()
                self.stopMic()
                self.status = "Waiting for iPhone"
            }
        }
        link.received = { [weak self, weak link] type, data in
            guard let self, let link, self.client === link, let projectID = self.projectID else { return }
            switch type {
            case .begin:
                try self.inbox.begin(JSONDecoder().decode(WatchTransfer.self, from: data), project: projectID)
                self.status = "Receiving recording…"
            case .audio: try self.inbox.append(data)
            case .end:
                let (clip, url) = try self.inbox.finish()
                if let url, !self.pending.contains(url) { self.pending.append(url) }
                link.send(.saved, Data(clip.filename.utf8))
                self.status = "iPhone connected"
                self.onArrival?()
            case .microphone:
                guard !data.isEmpty, data.count.isMultiple(of: 2) else { throw AppError.message("Invalid microphone audio.") }
                self.receiveMic(data)
            case .stopMic: self.stopMic()
            default: link.close()
            }
        }
        link.start()
    }

    func completed(_ url: URL) throws {
        try inbox.complete(url)
        pending.removeAll { $0 == url }
    }

    func receiveMic(_ data: Data) {
        if !micAvailable { micAvailable = true }
        microphone?(data)
        timeout?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.stopMic() }
        timeout = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: item)
    }
    func stopMic() {
        timeout?.cancel()
        timeout = nil
        if micAvailable { micAvailable = false; interrupted?() }
    }
}
