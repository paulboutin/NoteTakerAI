import Foundation

func checkProjects(in directory: URL) throws {
    var person = ProjectSpeaker(name: "Alex")
    person.learn([3, 4, 0])
    try require(person.embedding == [0.6, 0.8, 0], "Project voice sample is normalized")
    let project = RecordingProject(name: "Interview", speakers: [person])
    let other = RecordingProject(name: "Other project")
    let store = try ProjectStore(root: directory.appendingPathComponent("projects"))
    try store.save(project)
    try store.save(other)
    let loaded = try store.load()
    try require(loaded.first { $0.id == project.id }?.knownVoices[person.id] != nil, "Project speaker profile survives restart")
    try require(loaded.first { $0.id == other.id }?.knownVoices.isEmpty == true, "Voice lists stay scoped to their project")
    let existing = try store.loadOrCreateStarter()
    try require(existing.count == 2 && !existing.contains(where: { $0.id == RecordingProject.defaultID }), "Existing custom projects do not create an empty default")
    let starterStore = try ProjectStore(root: directory.appendingPathComponent("starter-project"))
    var starter = try starterStore.loadOrCreateStarter()[0]
    let starterID = starter.id
    starter.name = "Interviews"
    starter.speakers = [person]
    try starterStore.save(starter)
    let reopened = try starterStore.loadOrCreateStarter()
    try require(reopened.count == 1 && reopened[0].id == starterID && reopened[0].name == "Interviews", "Renamed starter persists without creating a replacement default")
    try require(reopened[0].speakers == [person], "Renaming preserves remembered voices")
    let knownClip = DetectedSpeakers(turns: [.init(start: 0, end: 4, speaker: 9)], voices: [.init(speaker: 9, embedding: [0.6,0.8,0])])
    var registry = SpeakerRegistry(knownVoices: project.knownVoices)
    try require(registry.map(knownClip, maximum: 2)[9] == person.id, "A later recording recognizes a project voice")
    let changedClip = DetectedSpeakers(turns: [.init(start: 0, end: 4, speaker: 2)], voices: [.init(speaker: 2, embedding: [0.7,0.7,0])])
    var observedOnly = SpeakerRegistry(knownVoices: project.knownVoices)
    try require(observedOnly.map(changedClip)[2] == person.id && observedOnly.embeddings[person.id] == [0.7,0.7,0], "A recording stores observed audio embeddings without mixing in old project profiles")
    var isolated = SpeakerRegistry(knownVoices: other.knownVoices)
    try require(isolated.map(knownClip, maximum: 2)[9] != person.id, "Another project does not inherit the voice")
    let stranger = DetectedSpeakers(turns: [.init(start: 0, end: 4, speaker: 7)], voices: [.init(speaker: 7, embedding: [0,0,1])])
    try require(registry.map(stranger, maximum: 1)[7] != person.id, "An unknown voice is not forced onto a known person")
    var ambiguous = SpeakerRegistry(knownVoices: ["person-a":[1,0], "person-b":[1,0]])
    let uncertain = DetectedSpeakers(turns: [.init(start: 0, end: 1, speaker: 0)], voices: [.init(speaker: 0, embedding: [1,0])])
    try require(ambiguous.map(uncertain)[0]?.hasPrefix("person-") == false, "Ambiguous recognition keeps a generic label")

    var saved = Session(id: UUID(), title: "Earlier unnamed voice", createdAt: Date(), duration: 4,
                        mode: .microphone, status: .transcribed, tracks: [])
    saved.projectID = project.id
    saved.transcript = [TranscriptSegment(start: 0, end: 4, source: "Microphone", text: "Earlier words", speakerID: "speaker-1")]
    saved.voiceEmbeddings = ["speaker-1":[0.6,0.8,0]]
    try require(ProjectVoiceRecognition.apply(to: &saved, project: project) && saved.displayText.contains("Alex: Earlier words"), "A project name propagates to saved unnamed recordings without replaying audio")
    saved.projectSpeakerLinks?["speaker-1"] = "person-user-corrected"
    try require(!ProjectVoiceRecognition.apply(to: &saved, project: project), "Saved manual person links are preserved")

    var session = Session(id: UUID(), title: "Manual anchors", createdAt: Date(), duration: 20,
                          mode: .microphone, status: .transcribed, tracks: [])
    session.speakerNames = ["speaker-1":"Alex", "speaker-2":"Taylor"]
    session.projectID = project.id
    session.transcript = [
        TranscriptSegment(start: 0, end: 3, source: "Microphone", text: "My corrected opening", speakerID: "speaker-1"),
        TranscriptSegment(start: 4, end: 7, source: "Microphone", text: "Second speaker", speakerID: "speaker-2"),
        TranscriptSegment(start: 8, end: 11, source: "Microphone", text: "Same voice as opening"),
        TranscriptSegment(start: 12, end: 15, source: "Microphone", text: "Same second voice")]
    let detection = SpeakerDetection(turns: [
        SpeakerTurn(start: 0, end: 3, source: "Microphone", speakerID: "speaker-2"),
        SpeakerTurn(start: 4, end: 7, source: "Microphone", speakerID: "speaker-1"),
        SpeakerTurn(start: 8, end: 11, source: "Microphone", speakerID: "speaker-2"),
        SpeakerTurn(start: 12, end: 15, source: "Microphone", speakerID: "speaker-1")],
        embeddings: ["speaker-1":[0,1], "speaker-2":[1,0]])
    session.applyVoices(detection)
    try require(session.transcript.map(\.speakerID) == ["speaker-1","speaker-2","speaker-1","speaker-2"], "User anchors propagate identities throughout the recording")
    try require(session.transcript[0].text == "My corrected opening" && session.transcript[0].manualSpeaker == true, "Manual wording and assignments survive automatic detection")
    try require(session.displayText.contains("Alex: Same voice as opening") && session.displayText.contains("Taylor: Same second voice"), "Existing names carry through automatically assigned passages")
    try require(session.voiceEmbeddings?["speaker-1"] == [1,0], "Voice samples follow the anchored identity mapping")
    print("PASS: local projects, persisted voice profiles, cross-recording recognition, project isolation, unknown/ambiguous voices, propagation from manual anchors")
}
