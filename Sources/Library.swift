import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var polishExport: Session?
    @State private var narrowToolbar = false
    @State private var dropTargeted = false
    @State private var query = ""
    @State private var confirmDelete = false
    @State private var confirmRetranscribe = false
    @State private var confirmSpeakerDetection = false
    @State private var isEditing = false
    @State private var managingSpeakers = false
    @State private var showNewProject = false
    @State private var newProjectName = ""
    @State private var showRenameProject = false
    @State private var projectName = ""

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 230, ideal: 276, max: 370)
        } detail: {
            Group {
                if let name = model.importTitle, !model.isTranscribing || model.selected?.status != .transcribing {
                    VStack(spacing: 14) {
                        Label(model.isTranscribing ? "Transcribing Audio" : "Importing Audio", systemImage: "square.and.arrow.down").font(.title2.bold())
                        Text(name).lineLimit(2).truncationMode(.middle)
                        ProgressView(value: model.progress)
                        Text(model.progressDescription).foregroundStyle(.secondary)
                        Button("Cancel", action: model.cancelTranscription)
                    }.frame(maxWidth: 340).padding()
                } else if let session = model.selected {
                    RecordingDetail(model: model, session: session, isEditing: isEditing)
                        .id(session.id)
                } else {
                    ContentUnavailableView {
                        Label(model.visibleSessions.isEmpty ? "No Recordings" : "Select a Recording", systemImage: "waveform")
                    } description: {
                        Text("Record a conversation or drop audio and video files here to transcribe them on this Mac.")
                    } actions: {
                        HStack {
                            importAudio
                            newRecording.buttonStyle(.borderedProminent)
                        }.controlSize(.large)
                    }
                }
            }
            .frame(minWidth: 490, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .onGeometryChange(for: Bool.self) { $0.size.width < 630 } action: { narrowToolbar = $0 }
            .navigationTitle("Recordings")
            .toolbar { libraryToolbar }
        }
        .frame(minWidth: 790, minHeight: 500)
        .overlay {
            if dropTargeted && !model.busy {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.busy, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            model.importAudio(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .onChange(of: model.importTitle) { if model.importTitle != nil { query = ""; isEditing = false } }
        .onChange(of: model.selection) { isEditing = false; managingSpeakers = false }
        .onChange(of: model.selectedProjectID) { query = "" }
        .onChange(of: model.isRecording) { if model.isRecording { query = "" } }
        .sheet(item: $polishExport) { session in
            PolishedExportPreview(session: session) { text in
                polishExport = nil
                model.saveText(text, title: session.title, polished: true)
            }
        }
        .sheet(isPresented: $managingSpeakers) { SpeakerManagerView(model: model) }
        .alert("New local project", isPresented: $showNewProject) {
            TextField("Project name", text: $newProjectName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { model.createProject(newProjectName) }
                .disabled(newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("Recordings and remembered speakers are grouped within this project on your Mac.") }
        .alert("Rename project", isPresented: $showRenameProject) {
            TextField("Project name", text: $projectName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.renameProject(projectName) }
                .disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("All conversations and remembered speakers stay in this project.") }
        .alert("NoteTakerAI", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .alert("Delete this conversation?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { model.deleteSelected() }
        } message: { Text("This permanently deletes this app’s local recording and transcript. Exported copies are kept.") }
        .alert("Replace this transcript?", isPresented: $confirmRetranscribe) {
            Button("Cancel", role: .cancel) {}
            Button("Transcribe again") { model.transcribe() }
        } message: { Text("A successful new transcription replaces the current text and your edits. Export it first if you want to keep a copy.") }
        .alert("Identify speakers again?", isPresented: $confirmSpeakerDetection) {
            Button("Cancel", role: .cancel) {}
            Button("Identify speakers") { model.identifySpeakers() }
        } message: { Text("Your names, text corrections, and manually corrected passages will be kept. The remaining voice labels will be refreshed automatically.") }
    }

    private var sidebar: some View {
        let sessions = model.visibleSessions.filter { $0.matchesLibraryQuery(query) }
        return List(selection: $model.selection) {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                    projectMenu
                    Spacer(minLength: 0)
                    Button("New Project", systemImage: "folder.badge.plus") {
                        newProjectName = ""
                        showNewProject = true
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).help("New Project")
                }
            }
            Section("Recordings") {
                ForEach(sessions) { session in
                    RecordingRow(session: session, elapsed: model.elapsed).tag(session.id)
                }
                if sessions.isEmpty {
                    Text(query.isEmpty ? "No recordings yet" : "No matching recordings")
                        .foregroundStyle(.secondary).padding(.vertical, 6)
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $query, placement: .sidebar, prompt: "Search recordings")
        .disabled(model.busy)
    }

    private var projectMenu: some View {
        Menu {
            Picker("Project", selection: Binding(get: { model.selectedProjectID }, set: model.selectProject)) {
                ForEach(model.projects) { Text($0.name).tag(Optional($0.id)) }
            }.pickerStyle(.inline)
            Divider()
            Button("Rename Project…", systemImage: "pencil") {
                projectName = model.currentProject?.name ?? ""
                showRenameProject = true
            }
            Button("New Project…", systemImage: "folder.badge.plus") { newProjectName = ""; showNewProject = true }
            if let speakers = model.currentProject?.speakers, !speakers.isEmpty {
                Menu("Project Speakers", systemImage: "person.2") {
                    ForEach(speakers) { person in
                        Label(person.name, systemImage: person.embedding == nil ? "person" : "person.wave.2")
                    }
                }
            }
        } label: {
            Text(model.currentProject?.name ?? "Project")
                .font(.headline).lineLimit(1)
        }.menuStyle(.borderlessButton).menuIndicator(.visible).padding(.vertical, 5)
            .help("Switch or rename project")
    }

    private var importAudio: some View {
        Button("Import Audio…", systemImage: "square.and.arrow.down", action: model.chooseAudio)
            .disabled(model.busy).help("Import audio or video and transcribe it (⌘I)")
    }

    private var newRecording: some View {
        Button("New Recording", systemImage: "record.circle") { model.recordAction?() }
            .disabled(model.busy)
    }

    @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            newRecording.labelStyle(RecordingActionStyle(compact: narrowToolbar && model.selected?.transcript.isEmpty == false))
                .help("New Recording (⇧⌘R)")
        }
        ToolbarItem(placement: .primaryAction) {
            importAudio.labelStyle(.titleAndIcon)
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        }
        if let session = model.selected {
            if !session.transcript.isEmpty {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(isEditing ? "Done" : "Edit", systemImage: isEditing ? "checkmark" : "pencil") {
                        isEditing.toggle()
                    }.labelStyle(RecordingActionStyle(compact: narrowToolbar)).help(isEditing ? "Done Editing" : "Edit Transcript").disabled(model.busy)
                    Button("Speakers", systemImage: "person.2") { managingSpeakers = true }
                        .labelStyle(RecordingActionStyle(compact: narrowToolbar)).help("Manage Speakers").disabled(model.busy)
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Menu("Share", systemImage: "square.and.arrow.up") {
                    if !session.transcript.isEmpty {
                        Button("Copy Transcript", systemImage: "doc.on.doc", action: model.copyTranscript)
                        Button("Open Transcript Copy", systemImage: "doc.text", action: model.openTranscript)
                        Button("Export Text…", systemImage: "square.and.arrow.down", action: model.exportTranscript)
                        Button("Export Polished Text…", systemImage: "wand.and.stars") { polishExport = session }
                        if session.currentNotes != nil {
                            Divider()
                            Button("Copy Meeting Notes", systemImage: "doc.on.doc", action: model.copyMeetingNotes)
                            Button("Export Meeting Notes…", systemImage: "square.and.arrow.down", action: model.exportMeetingNotes)
                        }
                        Divider()
                    }
                    Button("Save Recording…", systemImage: "waveform", action: model.exportRecording)
                }.help("Share or Export").disabled(model.busy)
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Show in Finder", systemImage: "folder", action: model.revealSelected)
                    if !session.transcript.isEmpty {
                        Divider()
                        SpeakerCountPicker(model: model)
                        Button("Refresh Voices…", systemImage: "person.2.wave.2") { confirmSpeakerDetection = true }
                            .disabled(!model.speakerEngine.isReady)
                        Button("Transcribe Again…", systemImage: "arrow.clockwise") { confirmRetranscribe = true }
                            .disabled(!model.engine.isReady)
                    }
                    Divider()
                    Button("Delete Recording…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }.help("Recording Options").disabled(model.busy)
            }
        }
    }
}

private struct RecordingActionStyle: LabelStyle {
    let compact: Bool

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if compact { configuration.icon }
        else { Label(configuration).labelStyle(.titleAndIcon) }
    }
}

private struct PolishedExportPreview: View {
    let session: Session
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export Polished Text").font(.title2.bold())
            Text("This copy skips fillers, pause marks and accidental repeats. Your saved transcript and audio stay unchanged.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Group {
                if let preview {
                    if preview.isEmpty {
                        Text("No speech remains after polishing. Use Export Text to keep the original wording.")
                    } else {
                        ScrollView {
                            Text(verbatim: preview).lineSpacing(4).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding()
                        }
                    }
                } else {
                    ProgressView("Polishing speech…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text(session.title).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save…") { if let preview { save(preview) } }
                    .disabled(preview?.isEmpty != false).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 580, height: 460)
        .task {
            preview = await Task.detached(priority: .userInitiated) { [session] in
                session.transcriptText(polishSpeech: true)
            }.value
        }
    }
}

private struct RecordingRow: View {
    let session: Session
    let elapsed: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(session.title.isEmpty ? "Untitled Recording" : session.title)
                .font(.headline).lineLimit(2)
            HStack {
                Text(session.createdAt, format: .dateTime.month(.abbreviated).day().year())
                Spacer()
                Text(Session.timestamp(session.status == .recording ? elapsed : session.duration)).monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            if session.status != .transcribed {
                Label(status, systemImage: session.status == .ready ? "waveform" : "record.circle")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let first = session.transcript.first {
                Text(first.text).lineLimit(1).font(.callout).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 6)
    }
    private var status: String {
        switch session.status {
        case .ready: "Audio only"
        case .recording: "Recording"
        case .transcribing: "Transcribing…"
        case .identifyingSpeakers: "Identifying speakers…"
        case .transcribed: "Transcribed"
        }
    }
}

struct SpeakerCountPicker: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Picker("Expected Speakers", selection: Binding(get: { model.selected?.speakerCountHint ?? 0 }, set: model.updateSpeakerCount)) {
            Text("Detect Automatically").tag(0)
            ForEach(1...8, id: \.self) { Text(String($0)).tag($0) }
        }.disabled(model.busy)
    }
}
