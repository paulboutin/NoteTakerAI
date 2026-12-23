import Foundation

/// The same identifier follows a recording through retries on all three devices.
struct WatchClip: Equatable, Identifiable, Codable {
    let id: UUID
    let seconds: Int64
    var date: Date { Date(timeIntervalSince1970: Double(seconds)) }
    var filename: String { "\(seconds)_\(id.uuidString).m4a" }
    var title: String { "Apple Watch · " + date.formatted(date: .abbreviated, time: .shortened) }
    init(date: Date = Date()) {
        id = UUID()
        seconds = Int64(date.timeIntervalSince1970)
    }
    init?(_ name: String) {
        let fields = name.split(separator: "_")
        guard fields.count == 2, let time = Int64(fields[0]), (0...4_102_444_800).contains(time),
              let uuid = UUID(uuidString: String(fields[1].dropLast(4))) else { return nil }
        seconds = time
        id = uuid
        guard filename == name else { return nil }
    }
    static func list(_ folder: URL) -> [WatchClip] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .sorted().compactMap { WatchClip($0) }
    }
}

#if !os(watchOS)
import CryptoKit
import Network
import Security

/// A random shared key pairs the phone to one Mac. Only the service name is advertised.
struct WatchPair {
    static let type = "_ntawatch._tcp"
    private let key: Data
    var code: String { key.base64EncodedString() }
    var name: String { "NoteTaker-" + SHA256.hash(data: key).prefix(8).map { String(format: "%02x", $0) }.joined() }
    init() { key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    init?(code: String) {
        guard let data = Data(base64Encoded: code.trimmingCharacters(in: .whitespacesAndNewlines)), data.count == 32 else { return nil }
        self.key = data
    }

    private static var keyFile: URL {
        URL.applicationSupportDirectory.appending(path: "NoteTakerAI/WatchPair/key")
    }
    static func load() -> WatchPair? {
        guard let code = try? String(contentsOf: keyFile, encoding: .utf8) else { return nil }
        return WatchPair(code: code)
    }
    func save() throws {
        var folder = Self.keyFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try Data(code.utf8).write(to: Self.keyFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.keyFile.path)
    }
    static func forget() throws {
        if FileManager.default.fileExists(atPath: keyFile.path) { try FileManager.default.removeItem(at: keyFile) }
    }

    var parameters: NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let psk = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(name.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, psk as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true
        return params
    }
}

enum WatchPacket: UInt8 { case begin = 1, audio, end, saved, microphone, stopMic, failed }

struct WatchTransfer: Codable {
    let filename: String
    let bytes: Int64
}

/// A single ordered, authenticated stream. File chunks and live audio can interleave.
@MainActor
final class WatchLink {
    static let chunkSize = 64 * 1024
    private let connection: NWConnection
    private(set) var ready = false
    private var closed = false
    var connected: (() -> Void)?
    var received: ((WatchPacket, Data) throws -> Void)?
    var disconnected: ((String) -> Void)?

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                switch state {
                case .ready:
                    self.ready = true
                    self.connected?()
                    self.read(4, header: true)
                case .failed(let error): self.close(error.localizedDescription)
                case .cancelled: self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            if let self, !self.ready { self.close("Could not reach the paired device.") }
        }
    }
    func close(_ reason: String = "Disconnected") {
        guard !closed else { return }
        closed = true
        ready = false
        connection.cancel()
        disconnected?(reason)
    }
    func send(_ kind: WatchPacket, _ data: Data = Data(), completion: ((Bool) -> Void)? = nil) {
        guard ready, data.count <= Self.chunkSize else { completion?(false); return }
        var size = UInt32(data.count + 1).bigEndian
        var frame = withUnsafeBytes(of: &size) { Data($0) }
        frame.append(kind.rawValue)
        frame.append(data)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                if let error { self?.close(error.localizedDescription) }
                completion?(error == nil && self?.ready == true)
            }
        })
    }
    private func read(_ count: Int, header: Bool) {
        guard ready else { return }
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, self.ready else { return }
                guard error == nil, let data, data.count == count else { self.close(); return }
                if header {
                    let length = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
                    guard (1...Self.chunkSize + 1).contains(length) else { self.close(); return }
                    self.read(length, header: false)
                } else {
                    guard let type = WatchPacket(rawValue: data[data.startIndex]) else { self.close(); return }
                    do { try self.received?(type, Data(data.dropFirst())) }
                    catch { self.close(error.localizedDescription); return }
                    self.read(4, header: true)
                }
            }
        }
    }
}
#endif
