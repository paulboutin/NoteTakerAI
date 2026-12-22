import Foundation

struct ProjectSpeaker: Codable, Identifiable, Equatable {
    var id: String = "person-" + UUID().uuidString
    var name: String
    var embedding: [Double]?
    var samples: Int = 0

    mutating func learn(_ vector: [Double]) {
        guard !vector.isEmpty, vector.allSatisfy(\.isFinite), vector.contains(where: { $0 != 0 }) else { return }
        let normalized = Self.normalized(vector)
        if let old = embedding, old.count == vector.count {
            let weight = Double(min(samples, 5))
            embedding = Self.normalized(zip(old, normalized).map { ($0 * weight + $1) / (weight + 1) })
        } else { embedding = normalized }
        samples += 1
    }

    static func normalized(_ vector: [Double]) -> [Double] {
        let length = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        return length > 0 ? vector.map { $0 / length } : vector
    }
}

struct RecordingProject: Codable, Identifiable {
    var id = UUID()
    var name: String
    var createdAt = Date()
    var speakers: [ProjectSpeaker] = []
    static let defaultID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    var knownVoices: [String: [Double]] {
        Dictionary(uniqueKeysWithValues: speakers.compactMap { person in person.embedding.map { (person.id, $0) } })
    }
}

struct ProjectStore {
    let root: URL
    init(root: URL? = nil) throws {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NoteTakerAI/Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }
    func save(_ project: RecordingProject) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(project).write(to: root.appendingPathComponent(project.id.uuidString + ".json"), options: .atomic)
    }
    func load() throws -> [RecordingProject] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .map { try decoder.decode(RecordingProject.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func loadOrCreateStarter() throws -> [RecordingProject] {
        let projects = try load()
        guard projects.isEmpty else { return projects }
        let starter = RecordingProject(id: RecordingProject.defaultID, name: "Default Project")
        try save(starter)
        return [starter]
    }
}

enum ProjectVoiceRecognition {
    /// Re-use saved embeddings when a project gains a named voice. No audio/model run.
    /// Explicit person links and manual labels are never overwritten by this pass.
    @discardableResult static func apply(to session: inout Session, project: RecordingProject) -> Bool {
        guard session.projectID == project.id, !project.knownVoices.isEmpty else { return false }
        let voices = session.speakerIDs.compactMap { id -> (String, [Double])? in
            session.voiceEmbeddings?[id].map { (id, $0) }
        }
        let detected = DetectedSpeakers(turns: voices.enumerated().map { .init(start: Double($0.offset), end: Double($0.offset + 1), speaker: $0.offset) },
                                        voices: voices.enumerated().map { .init(speaker: $0.offset, embedding: $0.element.1) })
        var registry = SpeakerRegistry(knownVoices: project.knownVoices)
        let matches = registry.map(detected)
        var changed = false
        for (index, voice) in voices.enumerated() {
            let id = voice.0
            guard session.projectSpeakerLinks?[id] == nil, let match = matches[index],
                  let person = project.speakers.first(where: { $0.id == match }) else { continue }
            if session.projectSpeakerLinks == nil { session.projectSpeakerLinks = [:] }
            if session.speakerNames == nil { session.speakerNames = [:] }
            session.projectSpeakerLinks?[id] = person.id
            session.speakerNames?[id] = person.name
            changed = true
        }
        return changed
    }
}

extension Session {
    mutating func remapSpeakers(_ mapping: [String: String]) {
        for index in transcript.indices {
            if let id = transcript[index].speakerID { transcript[index].speakerID = mapping[id] ?? id }
        }
        if var turns = speakerTurns {
            for index in turns.indices { turns[index].speakerID = mapping[turns[index].speakerID] ?? turns[index].speakerID }
            speakerTurns = turns
        }
        if let names = speakerNames {
            speakerNames = Dictionary(names.map { (mapping[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        if let vectors = voiceEmbeddings {
            voiceEmbeddings = Dictionary(vectors.map { (mapping[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// Use the user's existing labelled passages as anchors when detector IDs change.
    /// Names, corrected wording, and explicitly corrected assignments are retained.
    mutating func applyVoices(_ detection: SpeakerDetection, prior: Session? = nil) {
        let previous = prior ?? self
        let anchors = previous.transcript.filter { $0.speakerID != nil && ($0.manualSpeaker == true || previous.speakerTurns == nil) }
        var votes: [String: [String: Double]] = [:]
        for turn in detection.turns {
            for anchor in anchors where anchor.source == turn.source {
                guard let id = anchor.speakerID else { continue }
                let overlap = max(0, min(turn.end, anchor.end) - max(turn.start, anchor.start))
                votes[turn.speakerID, default: [:]][id, default: 0] += overlap * 100
            }
            for old in previous.speakerTurns ?? [] where old.source == turn.source {
                let overlap = max(0, min(turn.end, old.end) - max(turn.start, old.start))
                votes[turn.speakerID, default: [:]][old.speakerID, default: 0] += overlap
            }
        }
        var mapping: [String: String] = [:]
        for id in Set(detection.turns.map(\.speakerID)) where id.hasPrefix("person-") {
            if let alias = previous.projectSpeakerLinks?.first(where: { $0.value == id })?.key { mapping[id] = alias }
        }
        var used = Set(mapping.values)
        let pairs = votes.flatMap { detected, values in values.map { (detected, $0.key, $0.value) } }.sorted { $0.2 > $1.2 }
        for (detected, existing, score) in pairs where score > 0 {
            if mapping[detected] == nil && !used.contains(existing) && !detected.hasPrefix("person-") {
                mapping[detected] = existing
                used.insert(existing)
            }
        }
        let allIDs = Set(detection.turns.map(\.speakerID))
        var reserved = used.union(allIDs.filter { mapping[$0] == nil && !used.contains($0) })
        for id in allIDs where mapping[id] == nil && used.contains(id) {
            if let old = previous.speakerIDs.first(where: { !reserved.contains($0) }) {
                mapping[id] = old; reserved.insert(old)
            } else {
                var number = 1
                while reserved.contains("speaker-\(number)") { number += 1 }
                mapping[id] = "speaker-\(number)"; reserved.insert("speaker-\(number)")
            }
        }
        var turns = detection.turns
        for index in turns.indices { turns[index].speakerID = mapping[turns[index].speakerID] ?? turns[index].speakerID }
        var input = transcript
        for index in input.indices where input[index].manualSpeaker == nil && previous.speakerTurns == nil && input[index].speakerID != nil {
            input[index].manualSpeaker = true
        }
        transcript = SpeakerAlignment.assign(input, turns: turns)
        speakerTurns = turns
        voiceEmbeddings = Dictionary(detection.embeddings.map { (mapping[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        speakerNames = previous.speakerNames
    }
}
