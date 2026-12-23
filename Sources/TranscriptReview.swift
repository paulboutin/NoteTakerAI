import SwiftUI

struct RecordingDetail: View {
    @ObservedObject var model: AppModel
    let session: Session
    let isEditing: Bool
    @State private var splitting: TranscriptSegment?
    @State private var showingNotes = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                RecordingTitle(model: model, session: session)
                    .font(.system(size: 26, weight: .bold)).disabled(model.busy)
                HStack(spacing: 10) {
                    Text(session.createdAt, format: .dateTime.month(.wide).day().year().hour().minute())
                    Text("·")
                    Label(Session.timestamp(model.isRecording ? model.elapsed : session.duration), systemImage: "clock")
                        .monospacedDigit()
                    Text("·")
                    Text(session.mode.rawValue)
                }.font(.callout).foregroundStyle(.secondary)
                if let notice = session.notice {
                    Label(notice, systemImage: "info.circle").foregroundStyle(.orange).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !session.transcript.isEmpty && !isEditing {
                    Picker("Recording view", selection: $showingNotes) {
                        Text("Transcript").tag(false)
                        Text("Meeting Notes").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .disabled(model.isProcessing)
                }
                if model.isProcessing && !model.generatingNotes {
                    VStack(alignment: .leading) {
                        if let name = model.importTitle {
                            Text(name).font(.callout).lineLimit(1).truncationMode(.middle)
                        }
                        ProgressView(value: model.progress)
                        HStack {
                            Text(model.progressDescription).foregroundStyle(.secondary)
                            Spacer()
                            Button("Cancel", action: model.cancelTranscription)
                        }.font(.callout)
                    }
                } else if !session.transcript.isEmpty && !showingNotes {
                    if session.speakerTurns == nil {
                        HStack {
                            SpeakerCountPicker(model: model).fixedSize()
                            Button("Identify Voices", action: model.identifySpeakers)
                                .disabled(model.busy || !model.speakerEngine.isReady)
                        }
                    }
                    if isEditing || model.canUndoSpeakerMerge || model.canUndoTranscriptSplit {
                        HStack {
                            if isEditing { Text("Editing · Changes save automatically").foregroundStyle(.secondary) }
                            Spacer()
                            if model.canUndoSpeakerMerge { Button("Undo Speaker Change", action: model.undoSpeakerMerge) }
                            if model.canUndoTranscriptSplit { Button("Undo Split", action: model.undoTranscriptSplit) }
                        }.font(.callout).buttonStyle(.link).disabled(model.busy)
                    }
                }
                Divider().padding(.top, 10)
            }.frame(maxWidth: 830, alignment: .leading).padding(.horizontal, 32).padding(.top, 24)
            Group {
                if model.isRecording {
                    ContentUnavailableView {
                        Label("Recording", systemImage: "waveform").foregroundStyle(.red)
                    } description: {
                        Text(Session.timestamp(model.elapsed)).monospacedDigit()
                    } actions: {
                        Button("Stop Recording", systemImage: "stop.fill", action: model.toggleRecording)
                            .buttonStyle(.borderedProminent).tint(.red).disabled(model.isPreparing)
                    }
                } else if session.transcript.isEmpty {
                    if model.isProcessing {
                        ContentUnavailableView(model.progress < 0.4 ? "Finding Speakers" : "Transcribing Audio", systemImage: model.progress < 0.4 ? "person.2" : "text.alignleft",
                                               description: Text("Your transcript will appear here."))
                    } else {
                        ContentUnavailableView {
                            Label("Recording Saved", systemImage: "waveform")
                        } description: {
                            Text("Create a transcript and identify speakers on this Mac.")
                        } actions: {
                            VStack(spacing: 16) {
                                SpeakerCountPicker(model: model).fixedSize()
                                Button("Transcribe", systemImage: "text.alignleft", action: model.transcribe)
                                    .buttonStyle(.borderedProminent).controlSize(.large)
                                    .disabled(model.busy || !model.engine.isReady)
                                if !model.engine.isReady { Text("The transcription engine is missing. Rebuild the app.").font(.caption) }
                            }
                        }
                    }
                } else if showingNotes && !isEditing {
                    MeetingNotesView(model: model, session: session)
                } else {
                    transcript
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.isRecording {
                RecordingPlayer(model: model, playback: model.playback, tracks: session.tracks)
            }
        }
        .onChange(of: isEditing) { if isEditing { showingNotes = false } }
        .sheet(item: $splitting) { passage in
            TranscriptSplitView(model: model, session: session, passage: passage)
        }
    }

    private var transcript: some View {
        let speakers = session.speakerIDs
        let names = speakers.enumerated().map { index, id in
            session.speakerNames?[id].flatMap { $0.isEmpty ? nil : $0 } ?? "Speaker \(index + 1)"
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if isEditing {
                    ForEach(session.transcript) { passage in
                        let end = session.playbackEnd(for: passage)
                        let index = passage.speakerID.flatMap { speakers.firstIndex(of: $0) }
                        HStack(alignment: .top, spacing: 14) {
                            SpeakerBadge(index: index, name: index.map { names[$0] })
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Picker("Speaker", selection: Binding(get: { passage.speakerID ?? "" },
                                        set: { model.updatePassage(passage.id, speaker: $0) })) {
                                        Text("Unassigned").tag("")
                                        ForEach(speakers.indices, id: \.self) { i in Text(names[i]).tag(speakers[i]) }
                                    }.labelsHidden().frame(maxWidth: 165)
                                        .accessibilityLabel("Speaker at " + Session.timestamp(passage.start))
                                    clip(passage.id.uuidString, passage.start, end, passage.source, index.map { names[$0] })
                                    Spacer()
                                    Button("Split…", systemImage: "scissors") { splitting = passage }
                                        .buttonStyle(.borderless).help("Split section")
                                }
                                if session.tracks.count > 1 { Text(passage.source).font(.caption).foregroundStyle(.secondary) }
                                TextField("Transcript text", text: Binding(get: { passage.text },
                                    set: { model.updatePassage(passage.id, text: $0) }), axis: .vertical)
                                    .textFieldStyle(.plain).font(.system(size: 15)).lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityLabel("Transcript at " + Session.timestamp(passage.start))
                                Divider()
                            }
                        }.disabled(model.busy)
                    }
                } else {
                    ForEach(session.readingBlocks) { block in
                        let index = block.speakerID.flatMap { speakers.firstIndex(of: $0) }
                        let name = index.map { names[$0] }
                        HStack(alignment: .top, spacing: 14) {
                            SpeakerBadge(index: index, name: name)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 12) {
                                    Text(name ?? block.source).font(.headline)
                                    clip(block.id, block.start, block.end, block.source, name)
                                }
                                Text(block.text).font(.system(size: 15)).lineSpacing(5).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }.frame(maxWidth: 830).padding(.horizontal, 32).padding(.vertical, 24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func clip(_ id: String, _ start: Double, _ end: Double, _ source: String, _ name: String?) -> some View {
        TranscriptClipButton(playback: model.playback, id: session.id.uuidString + ":" + id,
                             start: start, end: end, disabled: model.busy) {
            model.playSection(id: id, start: start, end: end, source: source, title: name ?? source)
        }
    }
}

private struct RecordingTitle: View {
    @ObservedObject var model: AppModel
    let session: Session
    @State private var renaming = false
    @FocusState private var focused: Bool
    var body: some View {
        if renaming {
            TextField("Untitled Recording", text: Binding(get: { session.title }, set: { model.updateTitle($0, for: session.id) }))
                .textFieldStyle(.plain).focused($focused)
                .onAppear { focused = true }
                .onSubmit { renaming = false }
                .onChange(of: focused) { if !focused { renaming = false } }
        } else {
            Button { renaming = true } label: {
                Text(session.title.isEmpty ? "Untitled Recording" : session.title)
                    .lineLimit(2).multilineTextAlignment(.leading)
            }.buttonStyle(.plain).help("Rename recording").accessibilityHint("Rename recording")
        }
    }
}

struct SpeakerBadge: View {
    let index: Int?
    let name: String?
    var body: some View {
        let colors: [Color] = [.indigo, .teal, .orange, .pink, .purple, .green]
        let tint = index.map { colors[$0 % colors.count] } ?? .secondary
        let initials = name?.split(separator: " ").prefix(2).compactMap(\.first) ?? []
        ZStack {
            Circle().fill(tint.opacity(0.15))
            if initials.isEmpty { Image(systemName: "person.fill") }
            else { Text(String(initials).uppercased()).font(.system(size: 13, weight: .semibold, design: .rounded)) }
        }.foregroundStyle(tint).frame(width: 36, height: 36).accessibilityHidden(true)
    }
}

private struct RecordingPlayer: View {
    @ObservedObject var model: AppModel
    @ObservedObject var playback: TranscriptPlayback
    let tracks: [AudioTrack]
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 18) {
                if playback.clipID == nil {
                    ForEach(tracks, id: \.filename) { track in
                        Button { model.play(track) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.tint)
                                Text(tracks.count == 1 ? "Play Recording" : track.label).font(.headline)
                            }
                        }.buttonStyle(.plain).disabled(model.busy).help("Play " + track.label)
                    }
                    Spacer()
                    if let message = playback.message {
                        Text(message).font(.callout).foregroundStyle(.orange)
                    }
                } else {
                    TranscriptPlaybackBar(playback: playback)
                }
                AudioDevicePicker(devices: model.devices, direction: .output)
                    .pickerStyle(.menu).labelStyle(.iconOnly).frame(maxWidth: 270)
            }.padding(.horizontal, 28).frame(minHeight: 62)
        }.background(.bar)
    }
}

struct TranscriptClipButton: View {
    @ObservedObject var playback: TranscriptPlayback
    let id: String
    let start: Double, end: Double
    var disabled = false
    let action: () -> Void
    var body: some View {
        let active = playback.clipID == id
        Button(action: action) {
            Label("\(Session.timestamp(start))–\(Session.timestamp(end))", systemImage: active && playback.isPlaying ? "pause.circle.fill" : "play.circle")
                .font(.callout.monospacedDigit())
        }.buttonStyle(.plain).foregroundStyle(active ? Color.accentColor : .secondary).disabled(disabled || (active && playback.isLoading))
            .help("Play only this timestamped section; stops at the end")
            .accessibilityLabel("\(active && playback.isPlaying ? "Pause" : "Play") section \(Session.timestamp(start)) to \(Session.timestamp(end))")
    }
}

struct TranscriptPlaybackBar: View {
    @ObservedObject var playback: TranscriptPlayback
    var body: some View {
        if playback.clipID != nil {
            HStack(spacing: 10) {
                Button { Task { await playback.toggle() } } label: { Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill") }
                    .disabled(playback.isLoading).accessibilityLabel(playback.isPlaying ? "Pause audio" : "Resume audio")
                Button(action: playback.stop) { Image(systemName: "stop.fill") }.accessibilityLabel("Stop audio")
                if let range = playback.range {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(playback.title) · \(Session.timestamp(range.start))–\(Session.timestamp(range.end))").font(.caption).lineLimit(1)
                        Slider(value: Binding(get: { playback.position }, set: { value in Task { await playback.seek(to: value) } }), in: range.start...range.end)
                            .accessibilityLabel("Position within audio section")
                    }
                    Text(Session.timestamp(playback.position)).font(.caption.monospacedDigit())
                } else { Text("Loading audio…").font(.caption); Spacer() }
            }.buttonStyle(.borderless)
        }
        if let message = playback.message { Text(message).font(.caption).foregroundStyle(.orange) }
    }
}
