import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var projects: [RecordingProject] = []
    @Published var selectedProjectID: UUID?
    @Published var selection: UUID?
    @Published var mode: CaptureMode = .microphone
    @Published var isRecording = false
    @Published var isPreparing = false
    @Published private(set) var importTitle: String?
    @Published var isTranscribing = false
    @Published var isIdentifyingSpeakers = false
    @Published private(set) var generatingNotes = false
    @Published var elapsed: Double = 0
    @Published var progress: Double = 0
    @Published var progressDescription = ""
    @Published var error: String?
    let store: SessionStore
    let projectStore: ProjectStore
    let engine = EnginePaths.bundled
    let speakerEngine = SpeakerEnginePaths.bundled
    @Published private(set) var dictation = DictationController()
    @Published private(set) var captureSessionID: UUID?
    @Published private(set) var isReservingDictation = false
    let devices = AudioDevices()
    lazy var watch = WatchReceiver(root: store.root.deletingLastPathComponent().appending(path: "Watch Inbox"))
    private var shuttingDown = false
    private(set) lazy var playback = TranscriptPlayback(devices: devices)
    @Published private(set) var canUndoSpeakerMerge = false
    private var speakerMergeUndo: SpeakerMergeUndo?
    @Published private(set) var canUndoTranscriptSplit = false
    private var transcriptSplitUndo: TranscriptSplitUndo?
    private var selectionSubscription: AnyCancellable?
    var dictateAction: (() -> Void)?
    var recordAction: (() -> Void)?
    private var dictationSubscription: AnyCancellable?
    private let recorder = Recorder()
    private var timer: Timer?
    private var started: Date?
    private var recordingID: UUID?
    private var worker: TranscriptionWorker?
    private var job: Task<Void, Never>?
    private var pendingSave: DispatchWorkItem?

    var selected: Session? { sessions.first { $0.id == selection } }
    var currentProject: RecordingProject? { projects.first { $0.id == selectedProjectID } }
    var visibleSessions: [Session] { sessions.filter { $0.projectID == selectedProjectID } }
    var isProcessing: Bool { importTitle != nil || isTranscribing || isIdentifyingSpeakers || generatingNotes }
    var busy: Bool { isRecording || isPreparing || isProcessing || dictation.isActive || isReservingDictation }

    init() throws {
        store = try SessionStore()
        projectStore = try ProjectStore()
        projects = try projectStore.loadOrCreateStarter()
        let savedProject = UserDefaults.standard.string(forKey: "selectedProjectID").flatMap(UUID.init(uuidString:))
        selectedProjectID = projects.first(where: { $0.id == savedProject })?.id ?? projects.first?.id
        let legacyProjectID = projects.first(where: { $0.id == RecordingProject.defaultID })?.id ?? selectedProjectID
        do {
            let result = try store.load()
            sessions = result.sessions
            for index in sessions.indices where sessions[index].editedText != nil {
                sessions[index].migrateLegacyEdits()
                try store.save(sessions[index])
            }
            for index in sessions.indices where sessions[index].projectID == nil {
                sessions[index].projectID = legacyProjectID
                if sessions[index].speakerTurns == nil {
                    for passage in sessions[index].transcript.indices where sessions[index].transcript[passage].speakerID != nil {
                        sessions[index].transcript[passage].manualSpeaker = true
                    }
                }
                if let projectIndex = projects.firstIndex(where: { $0.id == legacyProjectID }) {
                    for (id, name) in sessions[index].speakerNames ?? [:] where !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        var person = projects[projectIndex].speakers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? ProjectSpeaker(name: name)
                        if let vector = sessions[index].voiceEmbeddings?[id], person.embedding == nil { person.learn(vector) }
                        if !projects[projectIndex].speakers.contains(where: { $0.id == person.id }) { projects[projectIndex].speakers.append(person) }
                        if sessions[index].projectSpeakerLinks == nil { sessions[index].projectSpeakerLinks = [:] }
                        sessions[index].projectSpeakerLinks?[id] = person.id
                    }
                    try projectStore.save(projects[projectIndex])
                }
                try store.save(sessions[index])
            }
            for index in sessions.indices {
                if let project = projects.first(where: { $0.id == sessions[index].projectID }),
                   ProjectVoiceRecognition.apply(to: &sessions[index], project: project) { persist(sessions[index]) }
            }
            selection = visibleSessions.first?.id
            if result.unreadable > 0 { error = "\(result.unreadable) session folder(s) could not be read. They were kept in \(store.root.path)." }
        } catch { self.error = error.localizedDescription }
        dictationSubscription = dictation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        selectionSubscription = $selection.removeDuplicates().sink { [weak self] _ in
            self?.playback.stop(); self?.clearSpeakerMergeUndo(); self?.clearTranscriptSplitUndo()
        }
        recorder.onFailure = { [weak self] message, fatal in
            guard let self else { return }
            if let id = self.recordingID, let index = self.sessions.firstIndex(where: { $0.id == id }) {
                self.sessions[index].notice = message
                self.persist(self.sessions[index])
            }
            self.error = message
            if fatal && self.isRecording { Task { await self.stopRecording() } }
        }
    }

    func selectProject(_ id: UUID?) {
        guard !busy else { return }
        saveNow()
        selectedProjectID = id
        UserDefaults.standard.set(id?.uuidString, forKey: "selectedProjectID")
        selection = visibleSessions.first?.id
    }

    func createProject(_ name: String) {
        guard !busy else { return }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let project = RecordingProject(name: title)
        do {
            try projectStore.save(project)
            projects.append(project)
            selectProject(project.id)
        } catch { self.error = error.localizedDescription }
    }

    func renameProject(_ name: String) {
        guard !busy, let index = projects.firstIndex(where: { $0.id == selectedProjectID }) else { return }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        var renamed = projects[index]
        renamed.name = title
        do {
            try projectStore.save(renamed)
            projects[index] = renamed
        } catch { self.error = "Could not rename the project: \(error.localizedDescription)" }
    }

    func toggleRecording() {
        guard !isPreparing, !isProcessing, !dictation.isActive, !isReservingDictation else { return }
        Task {
            // Recheck after scheduling: a different capture shortcut may have
            // started its task in the same event-loop turn.
            guard !isPreparing, !isProcessing, !dictation.isActive, !isReservingDictation else { return }
            if isRecording { await stopRecording() } else { await startRecording() }
        }
    }
    func prepareRecordingWindow() {
        guard !busy else { return }
        captureSessionID = nil; elapsed = 0; error = nil
    }

    func useDictation(_ controller: DictationController) {
        guard (!dictation.isActive && !isReservingDictation) || dictation === controller else { return }
        dictationSubscription?.cancel()
        dictation = controller
        dictationSubscription = controller.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
    func reserveDictationStart(_ controller: DictationController) -> Bool {
        guard !busy else { return false }
        useDictation(controller); isReservingDictation = true
        return true
    }
    func finishDictationStart() { isReservingDictation = false }

    private func startRecording() async {
        playback.stop()
        error = nil
        isPreparing = true
        captureSessionID = nil
        saveNow()
        let date = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        var session = Session(id: UUID(), title: "Conversation · \(formatter.string(from: date))", createdAt: date,
                              duration: 0, mode: mode, status: .recording,
                              tracks: [AudioTrack(filename: "microphone.caf", label: mode.inputLabel)] +
                                (mode.includesMac ? [AudioTrack(filename: "computer.caf", label: "Mac audio")] : []))
        session.projectID = selectedProjectID
        do {
            try store.save(session)
            try await recorder.start(in: store.directory(for: session), mode: mode, devices: devices, watch: watch)
            sessions.insert(session, at: 0)
            selection = session.id
            recordingID = session.id
            captureSessionID = session.id
            started = Date()
            elapsed = 0
            isRecording = true
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.elapsed = self.started.map { Date().timeIntervalSince($0) } ?? 0
                }
            }
        } catch {
            var interrupted = session
            interrupted.status = .ready
            interrupted.notice = "Recording could not start: \(error.localizedDescription)"
            interrupted.tracks = session.tracks.filter { FileManager.default.fileExists(atPath: store.directory(for: session).appendingPathComponent($0.filename).path) }
            if interrupted.tracks.isEmpty { try? store.delete(session) }
            else {
                persist(interrupted)
                sessions.insert(interrupted, at: 0)
                selection = interrupted.id
            }
            self.error = error.localizedDescription
        }
        isPreparing = false
    }

    func stopRecording() async {
        guard isRecording, !isPreparing, let id = recordingID else { return }
        isPreparing = true
        timer?.invalidate()
        timer = nil
        let result = await recorder.stop()
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index].duration = result.duration
            sessions[index].tracks = result.tracks
            sessions[index].status = .ready
            if let notice = result.notice { sessions[index].notice = notice }
            persist(sessions[index])
        }
        isRecording = false
        isPreparing = false
        recordingID = nil
        started = nil
    }

    func chooseAudio() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Audio"
        panel.message = "Choose audio, video, or saved NoteTakerAI recording folders to transcribe in \(currentProject?.name ?? "this project")."
        panel.prompt = "Import and Transcribe"
        panel.allowedContentTypes = [.audio, .movie, .folder]
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importAudio(panel.urls)
    }

    func receiveWatchClip() {
        guard !shuttingDown, !busy, watch.problem == nil, let url = watch.pending.first,
              let project = watch.projectID, let clip = WatchClip(url.lastPathComponent) else { return }
        if sessions.contains(where: { $0.id == clip.id }) {
            do { try watch.completed(url) } catch { watch.problem = error.localizedDescription }
            return
        }
        importAudio([url], watchProject: project)
    }

    func importAudio(_ urls: [URL], watchProject: UUID? = nil) {
        guard !busy, !urls.isEmpty, let projectID = watchProject ?? selectedProjectID else { return }
        playback.stop()
        saveNow()
        importTitle = urls[0].lastPathComponent
        progress = 0
        job = Task { [self] in
            defer { importTitle = nil; job = nil }
            var failures: [String] = []
            for (index, url) in urls.enumerated() {
                if Task.isCancelled { break }
                let number = urls.count > 1 ? "\(index + 1) of \(urls.count) · " : ""
                let clip = watchProject == nil ? nil : WatchClip(url.lastPathComponent)
                let title = clip?.title ?? (number + url.lastPathComponent)
                importTitle = title
                progress = 0
                progressDescription = "Preparing audio…"
                do {
                    let session = try await AudioImport.prepare(url, projectID: projectID, root: store.root, watch: clip) { fraction in
                        Task { @MainActor [weak self] in
                            guard let self, self.importTitle == title, !self.isTranscribing else { return }
                            self.progress = fraction
                        }
                    }
                    sessions.insert(session, at: 0)
                    if clip == nil || (selectedProjectID == projectID && selection == nil) { selection = session.id }
                    if clip != nil { try watch.completed(url) }
                    try Task.checkCancellation()
                    guard engine.isReady else { throw AppError.message("Audio saved. The local transcription engine is missing.") }
                    try await transcribe(session)
                } catch is CancellationError {
                    if clip != nil, watch.pending.contains(url) { watch.problem = "Sync paused. Retry to finish importing." }
                    break
                } catch {
                    if clip != nil { watch.problem = error.localizedDescription; break }
                    failures.append("\(url.lastPathComponent) — \(error.localizedDescription)")
                }
            }
            if !failures.isEmpty {
                let more = failures.count > 5 ? "\n… and \(failures.count - 5) more." : ""
                error = failures.prefix(5).joined(separator: "\n") + more
            }
        }
    }

    func transcribe() {
        guard !busy, let session = selected else { return }
        clearTranscriptSplitUndo()
        playback.stop(); clearSpeakerMergeUndo()
        saveNow()
        guard engine.isReady else { error = "The local transcription files are missing. Rebuild with scripts/build.sh."; return }
        isTranscribing = true
        job = Task {
            defer { job = nil }
            do { try await transcribe(session) }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }
    }

    private func transcribe(_ session: Session) async throws {
        isTranscribing = true
        defer { isTranscribing = false; self.worker = nil }
        try Task.checkCancellation()
        progress = 0
        progressDescription = "Finding voices and pauses…"
        let worker = TranscriptionWorker(paths: engine)
        self.worker = worker
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index].status = .transcribing
            persist(sessions[index])
        }
        let directory = store.directory(for: session)
        do {
            let voiceStart = Date()
            var detection: SpeakerDetection?
            do {
                detection = try await detect(session, worker: worker, forTranscription: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Voice analysis is advisory. Always transcribe the full recording.
                detection = nil
            }
            try worker.checkCancellation()
            progress = 0.4
            progressDescription = "Transcribing audio…"
            let voiceTime = Date().timeIntervalSince(voiceStart)
            let began = Date()
            let segments = try await worker.run(session: session, directory: directory, turns: detection?.turns ?? []) { [weak self] done, total, partial in
                Task { @MainActor in
                    guard let self, self.worker === worker, self.isTranscribing else { return }
                    self.progress = 0.4 + 0.6 * (total > 0 ? done / total : 0)
                    self.progressDescription = "Transcribing · \(Session.timestamp(done)) of \(Session.timestamp(total))"
                    if let data = try? JSONEncoder().encode(partial) {
                        try? data.write(to: directory.appendingPathComponent("partial-transcript.json"), options: .atomic)
                    }
                }
            }
            try worker.checkCancellation()
            guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
            guard !segments.isEmpty else {
                sessions[index].status = session.transcript.isEmpty ? .ready : .transcribed
                sessions[index].notice = "No text was detected. Audio and any earlier transcript were kept."
                persist(sessions[index])
                return
            }
            var updated = session
            updated.transcript = segments
            updated.editedText = nil
            updated.originalTranscript = segments
            updated.speakerTurns = nil
            updated.speakerDetectionSeconds = nil
            updated.voiceEmbeddings = nil
            updated.transcriptionModel = "Whisper base.en Q5_1"
            updated.status = .transcribed
            updated.transcriptionSeconds = Date().timeIntervalSince(began)
            sessions[index] = updated
            if let detection {
                apply(detection, at: index, prior: session, seconds: voiceTime)
            } else {
                sessions[index].notice = "Transcript saved without voice labels. Choose Identify Voices to try again."
                persist(sessions[index])
            }
        } catch {
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].status = session.transcript.isEmpty ? .ready : .transcribed
                sessions[index].notice = error is CancellationError
                    ? "Transcription cancelled. Audio and any earlier transcript were kept."
                    : "Transcription failed. Audio and any earlier transcript were kept."
                persist(sessions[index])
            }
            throw error
        }
    }

    func generateMeetingNotes() {
        guard !busy, let session = selected, !session.transcript.isEmpty else { return }
        playback.stop()
        generatingNotes = true
        progress = 0
        progressDescription = "Preparing meeting notes…"
        job = Task {
            defer { generatingNotes = false; job = nil }
            do {
                let notes = try await MeetingNotesEngine.generate(session) { [weak self] fraction, message in
                    guard !Task.isCancelled else { return }
                    self?.progress = fraction
                    self?.progressDescription = message
                }
                try Task.checkCancellation()
                guard let index = sessions.firstIndex(where: { $0.id == session.id }),
                      sessions[index].notesDigest == notes.sourceDigest else { return }
                if notes.usedFallback, let previous = sessions[index].currentNotes, !previous.usedFallback {
                    self.error = "Apple Intelligence declined this pass. Your previously saved notes are unchanged."
                    return
                }
                var updated = sessions[index]
                updated.meetingNotes = notes
                try store.save(updated)
                sessions[index] = updated
            } catch {
                if !Task.isCancelled && !(error is CancellationError) {
                    self.error = "Couldn’t generate meeting notes. \(error.localizedDescription)"
                }
            }
        }
    }

    func cancelTranscription() {
        job?.cancel()
        worker?.cancel()
        progressDescription = "Cancelling…"
    }

    func identifySpeakers() {
        clearTranscriptSplitUndo()
        playback.stop(); clearSpeakerMergeUndo()
        guard !busy, let session = selected, !session.transcript.isEmpty else { return }
        saveNow()
        isIdentifyingSpeakers = true
        progress = 0
        progressDescription = "Identifying voices locally…"
        let worker = TranscriptionWorker(paths: engine)
        self.worker = worker
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index].status = .identifyingSpeakers
            persist(sessions[index])
        }
        job = Task {
            do {
                let began = Date()
                let detection = try await detect(session, worker: worker, forTranscription: false)
                try worker.checkCancellation()
                guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { throw CancellationError() }
                apply(detection, at: index, prior: session, seconds: Date().timeIntervalSince(began))
            } catch {
                if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                    sessions[index].status = .transcribed
                    sessions[index].notice = error is CancellationError
                        ? "Speaker detection cancelled. Your transcript and previous labels were kept."
                        : "Speaker detection did not finish. Your transcript and previous labels were kept."
                    persist(sessions[index])
                }
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
            isIdentifyingSpeakers = false
            self.worker = nil
            job = nil
        }
    }

    private func detect(_ session: Session, worker: TranscriptionWorker, forTranscription: Bool) async throws -> SpeakerDetection {
        let project = projects.first { $0.id == session.projectID }
        let detection = try await worker.detectVoices(paths: speakerEngine, session: session, directory: store.directory(for: session),
                                                     count: session.speakerCountHint ?? 0, knownVoices: project?.knownVoices ?? [:]) { [weak self] done, total in
            Task { @MainActor in
                guard let self, self.worker === worker, self.isProcessing, !forTranscription || self.progress < 0.4 else { return }
                let fraction = total > 0 ? done / total : 0
                self.progress = forTranscription ? 0.4 * fraction : fraction
                self.progressDescription = "Finding voices · \(Session.timestamp(done)) of \(Session.timestamp(total))"
            }
        }
        guard !detection.turns.isEmpty else { throw AppError.message("No clear voices were detected. Your text and corrections were kept.") }
        return detection
    }

    private func apply(_ detection: SpeakerDetection, at index: Int, prior: Session, seconds: Double) {
        sessions[index].applyVoices(detection, prior: prior)
        sessions[index].speakerDetectionSeconds = seconds
        sessions[index].status = .transcribed
        sessions[index].notice = nil
        if let pi = projects.firstIndex(where: { $0.id == prior.projectID }) {
            for id in sessions[index].speakerIDs {
                let personID = sessions[index].projectSpeakerLinks?[id] ?? id
                if let person = projects[pi].speakers.firstIndex(where: { $0.id == personID }) {
                    if sessions[index].projectSpeakerLinks == nil { sessions[index].projectSpeakerLinks = [:] }
                    sessions[index].projectSpeakerLinks?[id] = personID
                    if sessions[index].speakerNames == nil { sessions[index].speakerNames = [:] }
                    sessions[index].speakerNames?[id] = projects[pi].speakers[person].name
                    // Only an explicitly named/linked voice is enrolled. Predictions do not train themselves.
                    if projects[pi].speakers[person].embedding == nil, prior.projectSpeakerLinks?[id] == personID,
                       let vector = sessions[index].voiceEmbeddings?[id] { projects[pi].speakers[person].learn(vector) }
                }
            }
            do { try projectStore.save(projects[pi]) } catch { self.error = error.localizedDescription }
            for si in sessions.indices where sessions[si].projectID == projects[pi].id {
                if ProjectVoiceRecognition.apply(to: &sessions[si], project: projects[pi]) { persist(sessions[si]) }
            }
        }
        persist(sessions[index])
    }

    func updateSpeakerCount(_ count: Int) {
        guard !busy, let index = sessions.firstIndex(where: { $0.id == selection }) else { return }
        sessions[index].speakerCountHint = count
        scheduleSave()
    }

    func mergeSpeaker(_ source: String, into destination: String) {
        guard !busy, let index = sessions.firstIndex(where: { $0.id == selection }) else { return }
        saveNow()
        clearTranscriptSplitUndo()
        if let undo = sessions[index].mergeSpeaker(source, into: destination) {
            speakerMergeUndo = undo; canUndoSpeakerMerge = true
            persist(sessions[index])
        }
    }
    func removeSpeaker(_ source: String, reassigningTo destination: String?) {
        guard !busy, let index = sessions.firstIndex(where: { $0.id == selection }) else { return }
        saveNow(); clearTranscriptSplitUndo()
        if let undo = sessions[index].removeSpeaker(source, reassigningTo: destination) {
            speakerMergeUndo = undo; canUndoSpeakerMerge = true
            persist(sessions[index])
        }
    }
    func undoSpeakerMerge() {
        guard !busy, let undo = speakerMergeUndo,
              let index = sessions.firstIndex(where: { $0.id == selection }), undo.sessionID == selection else { return }
        if undo.apply(to: &sessions[index]) { persist(sessions[index]) }
        clearSpeakerMergeUndo()
    }
    private func clearSpeakerMergeUndo() { speakerMergeUndo = nil; canUndoSpeakerMerge = false }

    func renameSpeaker(_ id: String, name: String) {
        guard !busy, let index = sessions.firstIndex(where: { $0.id == selection }) else { return }
        if sessions[index].speakerNames == nil { sessions[index].speakerNames = [:] }
        sessions[index].speakerNames?[id] = name
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let pi = projects.firstIndex(where: { $0.id == sessions[index].projectID }) else { scheduleSave(); return }
        let linked = sessions[index].projectSpeakerLinks?[id] ?? id
        var person = projects[pi].speakers.first { $0.id == linked } ?? ProjectSpeaker(name: trimmed)
        person.name = trimmed
        if person.embedding == nil, let vector = sessions[index].voiceEmbeddings?[id] { person.learn(vector) }
        if let existing = projects[pi].speakers.firstIndex(where: { $0.id == person.id }) { projects[pi].speakers[existing] = person }
        else { projects[pi].speakers.append(person) }
        if sessions[index].projectSpeakerLinks == nil { sessions[index].projectSpeakerLinks = [:] }
        sessions[index].projectSpeakerLinks?[id] = person.id
        for si in sessions.indices where sessions[si].projectID == projects[pi].id {
            for alias in sessions[si].speakerIDs where (sessions[si].projectSpeakerLinks?[alias] ?? alias) == person.id {
                if sessions[si].speakerNames == nil { sessions[si].speakerNames = [:] }
                sessions[si].speakerNames?[alias] = trimmed
            }
        }
        do { try projectStore.save(projects[pi]) } catch { self.error = error.localizedDescription }
        for si in sessions.indices where sessions[si].projectID == projects[pi].id {
            _ = ProjectVoiceRecognition.apply(to: &sessions[si], project: projects[pi])
        }
        scheduleSave()
    }

    func linkSpeaker(_ id: String, to personID: String) {
        guard !busy, let si = sessions.firstIndex(where: { $0.id == selection }),
              let pi = projects.firstIndex(where: { $0.id == sessions[si].projectID }),
              let person = projects[pi].speakers.firstIndex(where: { $0.id == personID }) else { return }
        if sessions[si].projectSpeakerLinks == nil { sessions[si].projectSpeakerLinks = [:] }
        if sessions[si].speakerNames == nil { sessions[si].speakerNames = [:] }
        sessions[si].projectSpeakerLinks?[id] = personID
        sessions[si].speakerNames?[id] = projects[pi].speakers[person].name
        if let vector = sessions[si].voiceEmbeddings?[id] { projects[pi].speakers[person].learn(vector) }
        do { try projectStore.save(projects[pi]) } catch { self.error = error.localizedDescription }
        for index in sessions.indices where sessions[index].projectID == projects[pi].id {
            _ = ProjectVoiceRecognition.apply(to: &sessions[index], project: projects[pi])
        }
        scheduleSave()
    }

    func addSpeaker() {
        guard !busy, let index = sessions.firstIndex(where: { $0.id == selection }) else { return }
        let next = (sessions[index].speakerIDs.compactMap { Int($0.replacingOccurrences(of: "speaker-", with: "")) }.max() ?? 0) + 1
        if sessions[index].speakerNames == nil { sessions[index].speakerNames = [:] }
        sessions[index].speakerNames?["speaker-\(next)"] = ""
        scheduleSave()
    }

    func updatePassage(_ id: UUID, text: String? = nil, speaker: String? = nil) {
        guard !busy, let index = sessions.firstIndex(where: { $0.id == selection }),
              let passage = sessions[index].transcript.firstIndex(where: { $0.id == id }) else { return }
        if sessions[index].originalTranscript == nil { sessions[index].originalTranscript = sessions[index].transcript }
        clearTranscriptSplitUndo()
        if let text {
            sessions[index].transcript[passage].text = text
            sessions[index].transcript[passage].words = nil
        }
        if let speaker {
            clearSpeakerMergeUndo()
            sessions[index].transcript[passage].speakerID = speaker.isEmpty ? nil : speaker
            sessions[index].transcript[passage].manualSpeaker = true
        }
        scheduleSave()
    }

    func updateTitle(_ title: String, for id: UUID) {
        guard !busy, selection == id, let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].title = title
        scheduleSave()
    }

    func splitPassage(sessionID: UUID, original: TranscriptSegment, offset: Int, boundary: Double?, speaker: String?) throws {
        guard !busy, selection == sessionID, let index = sessions.firstIndex(where: { $0.id == sessionID }) else {
            throw AppError.message("Return to this conversation before splitting the section.")
        }
        let undo = try sessions[index].splitPassage(original, offset: offset, boundary: boundary, speaker: speaker)
        playback.stop(); clearSpeakerMergeUndo()
        transcriptSplitUndo = undo; canUndoTranscriptSplit = true
        persist(sessions[index])
    }
    func undoTranscriptSplit() {
        guard !busy, let undo = transcriptSplitUndo, undo.sessionID == selection,
              let index = sessions.firstIndex(where: { $0.id == selection }) else { return }
        if undo.apply(to: &sessions[index]) { playback.stop(); persist(sessions[index]) }
        clearTranscriptSplitUndo()
    }
    private func clearTranscriptSplitUndo() { transcriptSplitUndo = nil; canUndoTranscriptSplit = false }

    private func scheduleSave() {
        pendingSave?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        // Save all small manifests so switching selections cannot lose a queued edit.
        for session in sessions { persist(session) }
    }

    private func persist(_ session: Session) {
        do {
            try store.save(session)
            if !session.displayText.isEmpty || session.status == .transcribed {
                try session.displayText.write(to: store.directory(for: session).appendingPathComponent("transcript.txt"),
                                              atomically: true, encoding: .utf8)
            }
        }
        catch { self.error = "Could not save the session: \(error.localizedDescription)" }
    }

    func deleteSelected() {
        guard !busy, let session = selected else { return }
        playback.stop()
        pendingSave?.cancel()
        pendingSave = nil
        do {
            try store.delete(session)
            sessions.removeAll { $0.id == session.id }
            selection = visibleSessions.first?.id
        } catch { self.error = error.localizedDescription }
    }

    func revealSelected() {
        guard let selected else { return }
        saveNow()
        NSWorkspace.shared.open(store.directory(for: selected))
    }

    func exportTranscript() {
        guard !busy, let session = selected else { return }
        saveText(session.displayText, title: session.title)
    }

    func saveText(_ text: String, title: String, polished: Bool = false) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = safeFilename(title) + (polished ? " - Polished.txt" : ".txt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { self.error = error.localizedDescription }
    }

    func openTranscript() {
        guard !busy, let session = selected else { return }
        saveNow()
        do {
            let url = try store.transcriptCopy(for: session)
            if !NSWorkspace.shared.open(url) { error = "Could not open the transcript copy. Use Export text… to save it elsewhere." }
        } catch { self.error = "Could not open the transcript: \(error.localizedDescription)" }
    }

    func copyMeetingNotes() {
        guard !busy, let session = selected, let notes = session.currentNotes else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(notes.plainText(title: session.title), forType: .string)
    }

    func exportMeetingNotes() {
        guard !busy, let session = selected, let notes = session.currentNotes else { return }
        saveText(notes.plainText(title: session.title), title: session.title + " - Meeting Notes")
    }

    func copyTranscript() {
        guard !busy, let session = selected, !session.displayText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.displayText, forType: .string)
    }

    func exportRecording() {
        guard !busy, let session = selected else { return }
        saveNow()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save recording here"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let name = safeFilename(session.title) + "-" + String(session.id.uuidString.prefix(8))
        let target = destination.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.copyItem(at: store.directory(for: session), to: target)
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch { self.error = "Could not export: \(error.localizedDescription)" }
    }

    private func safeFilename(_ string: String) -> String {
        let name = string.components(separatedBy: CharacterSet(charactersIn: "/:\n\r")).joined(separator: "-")
        return String((name.isEmpty ? "Conversation" : name).prefix(100))
    }

    func play(_ track: AudioTrack) {
        guard !busy, let session = selected else { return }
        playSection(id: "track:" + track.filename, start: track.offset, end: session.duration,
                    source: track.label, title: track.label)
    }
    func playSection(id: String, start: Double, end: Double, source: String, title: String) {
        guard !busy, let session = selected else { return }
        do {
            let track = try session.playbackTrack(source: source)
            let url = store.directory(for: session).appendingPathComponent(track.filename)
            Task {
                guard self.selection == session.id, !self.busy else { return }
                await self.playback.play(url: url, id: session.id.uuidString + ":" + id, title: title,
                                         start: start, end: end, offset: track.offset)
            }
        } catch { self.error = error.localizedDescription }
    }

    func prepareForQuit() async {
        shuttingDown = true
        watch.stop()
        playback.stop()
        await dictation.stop(cleanup: false)
        if isRecording { await stopRecording() }
        job?.cancel()
        worker?.cancel()
        await job?.value
        saveNow()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    var model: AppModel!
    private var window: NSWindow!
    private var recordingWindow: NSWindow?
    private var dictationWindows: [UUID: (window: NSWindow, controller: DictationController)] = [:]
    private var dictationNumber = 0
    private var lastDictationDocument: DictationController?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem!
    private var menuIndicator: MenuBarIndicator!
    private var subscription: AnyCancellable?
    private var sleepObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var lastExternalApplication: NSRunningApplication?
    private let shortcuts = CaptureShortcuts()
    private var recordItem: NSMenuItem!
    private var dictateItem: NSMenuItem!
    private var copyDictationItem: NSMenuItem!
    private var dictationStatusItem: NSMenuItem!
    private var dictationEngineItem: NSMenuItem!
    private var dictationEngineItems: [NSMenuItem] = []
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) { NSApp.applicationIconImage = icon }
        do { model = try AppModel() }
        catch {
            let alert = NSAlert()
            alert.messageText = "Could not open the recordings folder"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        lastExternalApplication = NSWorkspace.shared.frontmostApplication
        lastDictationDocument = model.dictation
        model.dictateAction = { [weak self] in self?.toggleDictation() }
        model.recordAction = { [weak self] in self?.newRecordingWindow() }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                                object: nil, queue: .main) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor in self?.lastExternalApplication = app }
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Recordings"
        window.toolbarStyle = .unified
        window.contentViewController = NSHostingController(rootView: ContentView(model: model))
        window.setContentSize(NSSize(width: 1080, height: 740))
        window.setFrameAutosaveName("Recordings")
        window.isReleasedWhenClosed = false
        window.center()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        menuIndicator = MenuBarIndicator(button: statusItem.button!, activity: model.dictation.speechActivity)
        let menu = NSMenu()
        menu.addItem(withTitle: "Recordings", action: #selector(showWindow), keyEquivalent: "")
        recordItem = menu.addItem(withTitle: "Record", action: #selector(toggleRecording), keyEquivalent: "r")
        recordItem.keyEquivalentModifierMask = [.control, .shift]
        dictateItem = menu.addItem(withTitle: "Dictate", action: #selector(toggleDictation), keyEquivalent: "d")
        dictateItem.keyEquivalentModifierMask = [.control, .shift]
        dictationEngineItem = menu.addItem(withTitle: "Dictation engine", action: nil, keyEquivalent: "")
        let engines = NSMenu(title: "Dictation engine")
        engines.autoenablesItems = false
        for choice in DictationEngineChoice.allCases {
            let item = engines.addItem(withTitle: choice.name, action: #selector(chooseDictationEngine(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = choice.rawValue
            dictationEngineItems.append(item)
        }
        dictationEngineItem.submenu = engines
        dictationStatusItem = menu.addItem(withTitle: "Dictation stays in the original app", action: nil, keyEquivalent: "")
        dictationStatusItem.isEnabled = false
        copyDictationItem = menu.addItem(withTitle: "Copy last dictation", action: #selector(copyDictation), keyEquivalent: "")
        menu.addItem(withTitle: "New dictation window", action: #selector(newDictationWindow), keyEquivalent: "")
        menu.addItem(withTitle: "Open last dictation", action: #selector(openLastDictation), keyEquivalent: "")
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").keyEquivalentModifierMask = .command
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit NoteTakerAI", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items { item.target = self }
        menu.autoenablesItems = false
        statusItem.menu = menu
        shortcuts.action = { [weak self] choice in
            guard let self else { return }
            switch choice {
            case .dictation: self.toggleDictation()
            case .recording: self.toggleRecording()
            }
        }
        let unavailable = shortcuts.register()
        if !unavailable.isEmpty {
            model.error = "Global shortcut unavailable: \(unavailable.map(\.name).joined(separator: ", ")). Use the menu bar controls."
        }
        model.watch.onArrival = { [weak self] in self?.model.receiveWatchClip() }
        model.watch.restore(projects: model.projects)
        refreshMenu()
        subscription = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshMenu() }
        }
        let mainMenu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About NoteTakerAI", action: #selector(about), keyEquivalent: "")
        appMenu.addItem(withTitle: "Open last dictation", action: #selector(openLastDictation), keyEquivalent: "")
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit NoteTakerAI", action: #selector(quit), keyEquivalent: "q")
        for item in appMenu.items { item.target = self }
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New Recording…", action: #selector(newRecordingWindow), keyEquivalent: "R").target = self
        fileMenu.addItem(withTitle: "New Dictation", action: #selector(newDictationWindow), keyEquivalent: "n").target = self
        fileMenu.addItem(withTitle: "Import Audio…", action: #selector(importAudioFiles), keyEquivalent: "i").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let fileItem = NSMenuItem()
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        let windows = NSMenu(title: "Window")
        let windowsItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        windowsItem.submenu = windows; mainMenu.addItem(windowsItem); NSApp.windowsMenu = windows
        NSApp.mainMenu = mainMenu
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.model.isRecording {
                    await self.model.stopRecording()
                    self.model.error = "Recording stopped because this Mac went to sleep. The audio captured so far was kept."
                }
                self.model.playback.stop()
                if self.model.generatingNotes { self.model.cancelTranscription() }
                if self.model.dictation.isActive {
                    await self.model.dictation.stop(cleanup: false)
                    self.model.dictation.showMessage("Dictation stopped because this Mac went to sleep. Your text was kept.")
                }
            }
        }
        showWindow()
    }

    private func refreshMenu() {
        model.receiveWatchClip()
        if !model.dictation.text.isEmpty { lastDictationDocument = model.dictation }
        menuIndicator.activity = model.dictation.speechActivity
        let dictating = model.dictation.isDictating && !model.dictation.isStopping
        let description: String
        if model.isRecording { description = "NoteTakerAI — Recording · Control–Shift–R to stop" }
        else if model.dictation.isStarting { description = "NoteTakerAI — Starting dictation" }
        else if model.dictation.isCleaning { description = "NoteTakerAI — Cleaning up dictation · Control–Shift–D to skip" }
        else if model.dictation.isStopping { description = "NoteTakerAI — Finishing captured speech" }
        else if dictating { description = "NoteTakerAI — Dictating into \(model.dictation.targetName) · Control–Shift–D to stop" }
        else if model.dictation.message != nil { description = "NoteTakerAI — Dictation needs attention · Open the menu for details" }
        else { description = "NoteTakerAI — Record: Control–Shift–R · Dictate: Control–Shift–D" }
        let background = dictating && !dictationWindows.values.contains { $0.controller === model.dictation }
        menuIndicator.update(recording: model.isRecording, dictating: dictating, background: background, description: description)
        recordItem.title = model.isRecording ? "Stop recording" : "Record"
        recordItem.isEnabled = !model.isPreparing && !model.isProcessing && !model.dictation.isActive
        dictateItem.title = model.dictation.isCleaning ? "Skip cleanup" : model.dictation.isStopping ? "Finishing dictation…" : model.dictation.isActive ? "Stop dictation" : "Dictate"
        dictateItem.isEnabled = !model.isRecording && !model.isPreparing && !model.isProcessing && (!model.dictation.isStopping || model.dictation.isCleaning)
        dictationEngineItem.title = "Dictation engine: \(model.dictation.selectedEngine.name)"
        dictationEngineItem.isEnabled = !model.busy
        for item in dictationEngineItems {
            item.state = (item.representedObject as? String) == model.dictation.selectedEngine.rawValue ? .on : .off
            item.isEnabled = !model.busy
        }
        copyDictationItem.isEnabled = !(lastDictationDocument?.text.isEmpty ?? true)
        dictationStatusItem.title = model.dictation.isActive ? "Destination: \(model.dictation.targetName)" : "Dictation stays in the original app"
        dictationStatusItem.action = nil; dictationStatusItem.isEnabled = false
        if !model.dictation.isActive, model.dictation.message != nil {
            dictationStatusItem.title = "Dictation needs attention · Open NoteTakerAI"
            dictationStatusItem.action = #selector(openCurrentDictation); dictationStatusItem.isEnabled = true
        }
    }

    @objc func toggleDictation() {
        guard !model.isRecording, !model.isPreparing, !model.isProcessing else { return }
        if model.dictation.isCleaning { model.dictation.skipCleanup(); return }
        if model.dictation.isActive { Task { await model.dictation.stop() }; return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        // Starting from our own app creates an internal document. Starting from
        // another app pins that app's field before deciding whether to show a window.
        let external = frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier ? frontmost : nil
        if external != nil, !DictationTarget.hasPermission {
            DictationTarget.requestPermission()
            let controller = DictationController(restoreLatest: false)
            controller.showMessage("Enable NoteTakerAI in System Settings → Privacy & Security → Accessibility to dictate into another app. You can still dictate into this window.")
            model.useDictation(controller); showDictationDocument(controller, activate: true)
            return
        }
        do {
            let target = try external.map { try DictationTarget.capture(application: $0) }
            let controller = DictationController(restoreLatest: false)
            guard model.reserveDictationStart(controller) else { return }
            if DictationWindowPreference.shouldShow(hasExternalTarget: target != nil) {
                showDictationDocument(controller, activate: false)
            }
            Task {
                defer { model.finishDictationStart() }
                guard !model.isRecording, !model.isPreparing, !model.isProcessing, !controller.isActive else { return }
                model.playback.stop()
                await controller.start(devices: model.devices, target: target)
            }
        } catch {
            let controller = DictationController(restoreLatest: false)
            controller.showMessage(error.localizedDescription)
            model.useDictation(controller); showDictationDocument(controller, activate: true)
        }
    }

    @objc func newDictationWindow() {
        let controller = DictationController(restoreLatest: false)
        if !model.dictation.isActive { model.useDictation(controller) }
        showDictationDocument(controller, activate: true)
    }
    @objc func openCurrentDictation() { showDictationDocument(model.dictation, activate: true) }

    @objc func openLastDictation() {
        if model.dictation.isActive || model.isReservingDictation { openCurrentDictation() }
        else { showDictationDocument(lastDictationDocument ?? model.dictation, activate: true) }
    }

    private func showDictationDocument(_ controller: DictationController, activate: Bool) {
        let panel: NSWindow
        if let existing = dictationWindows.values.first(where: { $0.controller === controller }) { panel = existing.window }
        else {
            let id = UUID()
            panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 540),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            dictationNumber += 1
            panel.title = "Dictation \(dictationNumber)"; panel.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
            panel.isReleasedWhenClosed = false; panel.delegate = self
            panel.contentView = NSHostingView(rootView: DictationDocumentView(model: model, controller: controller, resume: { [weak self, weak controller] in
                guard let self, let controller, self.model.reserveDictationStart(controller) else { return }
                self.model.playback.stop()
                Task {
                    defer { self.model.finishDictationStart() }
                    await controller.start(devices: self.model.devices, continuing: true)
                }
            }, newDocument: { [weak self] in self?.newDictationWindow() }))
            panel.center(); dictationWindows[id] = (panel, controller)
        }
        if activate { panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
        else { panel.orderFront(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow,
              let id = dictationWindows.first(where: { $0.value.window === panel })?.key,
              let document = dictationWindows.removeValue(forKey: id) else { return }
        Task { await document.controller.stop(cleanup: false); document.controller.detachDestination() }
    }
    func windowDidBecomeKey(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow,
              let document = dictationWindows.values.first(where: { $0.window === panel }) else { return }
        model.useDictation(document.controller)
    }
    @objc func copyDictation() { (lastDictationDocument ?? model.dictation).copyText() }
    @objc func chooseDictationEngine(_ sender: NSMenuItem) {
        guard !model.busy, let raw = sender.representedObject as? String,
              let choice = DictationEngineChoice(rawValue: raw) else { return }
        model.dictation.selectEngine(choice)
    }

    @objc func showWindow() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    @objc func showSettings() {
        if settingsWindow == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.title = "Settings"; panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: SettingsView(model: model))
            panel.center(); settingsWindow = panel
        }
        settingsWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    @objc func toggleRecording() {
        guard !model.isPreparing, !model.isProcessing, !model.dictation.isActive, !model.isReservingDictation else { return }
        if model.isRecording { model.toggleRecording(); return }
        showRecordingWindow(startImmediately: true)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(importAudioFiles) || !model.busy
    }
    @objc func importAudioFiles() {
        guard !model.busy else { return }
        showWindow()
        model.chooseAudio()
    }
    @objc func newRecordingWindow() {
        if model.isRecording {
            recordingWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
        }
        showRecordingWindow(startImmediately: false)
    }
    private func showRecordingWindow(startImmediately: Bool) {
        guard !model.busy else { return }
        recordingWindow?.close()
        model.prepareRecordingWindow()
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 470),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        panel.title = "Recording"; panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: RecordingCaptureView(model: model, openRecording: { [weak self] in
            guard let self, !self.model.busy,
                  let capture = self.model.sessions.first(where: { $0.id == self.model.captureSessionID }) else { return }
            if capture.projectID != self.model.selectedProjectID { self.model.selectProject(capture.projectID) }
            self.model.selection = capture.id
            self.recordingWindow?.close()
            self.showWindow()
        }, newRecording: { [weak self] in self?.newRecordingWindow() }))
        panel.center(); recordingWindow = panel
        panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        if startImmediately { model.toggleRecording() }
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func about() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: "NoteTakerAI", .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0",
            .credits: NSAttributedString(string: "Whisper Base transcription · sherpa-onnx speaker detection\nAll processing stays on this Mac.")
        ]
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) { options[.applicationIcon] = icon }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model != nil else { return .terminateNow }
        if quitting { return .terminateNow }
        if model.isPreparing { model.error = "Wait for recording setup or stopping to finish, then quit."; showWindow(); return .terminateCancel }
        if model.isRecording {
            let alert = NSAlert()
            alert.messageText = "Stop recording and quit?"
            alert.informativeText = "The audio captured so far will be kept."
            alert.addButton(withTitle: "Stop and quit")
            alert.addButton(withTitle: "Keep recording")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        quitting = true
        Task { await model.prepareForQuit(); NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main
enum NoteTakerMain {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}
