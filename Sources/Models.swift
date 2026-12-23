import Foundation

enum CaptureMode: String, Codable, CaseIterable, Identifiable {
    case microphone = "Microphone"
    case microphoneAndSystem = "Microphone + Mac audio"
    case imported = "Imported Audio"
    case watch = "Apple Watch"
    case watchAndSystem = "Apple Watch + Mac audio"
    var usesWatch: Bool { self == .watch || self == .watchAndSystem }
    var includesMac: Bool { self == .microphoneAndSystem || self == .watchAndSystem }
    var inputLabel: String { usesWatch ? "Apple Watch" : "Microphone" }
    var id: String { rawValue }
}

enum SessionStatus: String, Codable {
    case recording, ready, transcribing, identifyingSpeakers, transcribed
}

struct AudioTrack: Codable, Equatable {
    var filename: String
    var label: String
    var offset: Double = 0
}

struct TranscriptSegment: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var source: String
    var text: String
    var words: [TranscriptWord]?
    var speakerID: String?
    var manualSpeaker: Bool?
}

struct TranscriptWord: Codable, Equatable {
    var start: Double
    var end: Double
    var text: String
}

struct SpeakerTurn: Codable, Equatable {
    var start: Double
    var end: Double
    var source: String
    var speakerID: String
}

struct Session: Codable, Identifiable {
    var id: UUID
    var title: String
    var createdAt: Date
    var duration: Double
    var mode: CaptureMode
    var status: SessionStatus
    var tracks: [AudioTrack]
    var notice: String?
    var transcript: [TranscriptSegment] = []
    var editedText: String?
    var transcriptionSeconds: Double?
    var transcriptionModel: String?
    var speakerTurns: [SpeakerTurn]?
    var speakerNames: [String: String]?
    var speakerDetectionSeconds: Double?
    var speakerCountHint: Int?
    var originalTranscript: [TranscriptSegment]?
    var legacyEditedTextBackup: String?
    var projectID: UUID?
    var voiceEmbeddings: [String: [Double]]?
    var projectSpeakerLinks: [String: String]?
    var meetingNotes: MeetingNotes?

    var speakerIDs: [String] {
        var seen = Set<String>()
        let turns = (speakerTurns ?? []).sorted { $0.start < $1.start }
        return (turns.map(\.speakerID) + transcript.compactMap(\.speakerID) + (speakerNames ?? [:]).keys.sorted()).filter { seen.insert($0).inserted }
    }

    func speakerName(_ id: String) -> String {
        if let name = speakerNames?[id]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return "Speaker \((speakerIDs.firstIndex(of: id) ?? 0) + 1)"
    }

    var readingBlocks: [TranscriptBlock] {
        TranscriptLayout.blocks(from: transcript, links: projectSpeakerLinks ?? [:], turns: speakerTurns ?? [])
    }

    var displayText: String { transcriptText(polishSpeech: false) }

    func transcriptText(polishSpeech: Bool) -> String {
        if let editedText { return polishSpeech ? SpeechPolish.apply(editedText) : editedText }
        return readingBlocks.compactMap { block -> String? in
            let body = polishSpeech ? SpeechPolish.apply(block.text) : block.text
            if polishSpeech && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            return "[\(Self.timestamp(block.start))] \(block.speakerID.map(speakerName) ?? block.source): \(body)"
        }.joined(separator: "\n\n")
    }

    static func timestamp(_ seconds: Double) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", value / 3600, (value / 60) % 60, value % 60)
    }
}

/// Audio stays on disk; only the small manifest and transcript are loaded into memory.
struct SessionStore {
    let root: URL
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    init(root: URL? = nil) throws {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NoteTakerAI/Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    func directory(for session: Session) -> URL {
        root.appendingPathComponent(session.id.uuidString, isDirectory: true)
    }

    func save(_ session: Session) throws {
        let directory = directory(for: session)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(session).write(to: directory.appendingPathComponent("session.json"), options: .atomic)
    }

    /// A sharing copy is independent of the live autosaved transcript. Opening or
    /// editing it in another app cannot be overwritten by subsequent app edits.
    func transcriptCopy(for session: Session) throws -> URL {
        guard !session.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppError.message("This conversation has no transcript to open yet.")
        }
        let folder = directory(for: session).appendingPathComponent("Transcript copies", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        let title = session.title.components(separatedBy: forbidden).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String((title.isEmpty ? "Conversation" : title).prefix(100))
        let url = folder.appendingPathComponent(name + "-" + UUID().uuidString + ".txt")
        try session.displayText.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func load() throws -> (sessions: [Session], unreadable: Int) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var sessions: [Session] = []
        var unreadable = 0
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            do {
                var session = try decoder.decode(Session.self, from: Data(contentsOf: folder.appendingPathComponent("session.json")))
                guard folder.lastPathComponent == session.id.uuidString else { throw AppError.message("Session folder mismatch") }
                if session.status == .recording || session.status == .transcribing || session.status == .identifyingSpeakers {
                    session.status = session.transcript.isEmpty ? .ready : .transcribed
                    session.notice = "The previous operation was interrupted. Existing audio was kept; check playback before transcribing again."
                    try save(session)
                }
                sessions.append(session)
            } catch { unreadable += 1 }
        }
        return (sessions.sorted { $0.createdAt > $1.createdAt }, unreadable)
    }

    func delete(_ session: Session) throws {
        try FileManager.default.removeItem(at: directory(for: session))
    }
}

enum AppError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

extension Session {
    func matchesLibraryQuery(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || title.localizedStandardContains(term)
            || speakerNames?.values.contains(where: { $0.localizedStandardContains(term) }) == true
            || transcript.contains(where: { $0.text.localizedStandardContains(term) })
    }
}
