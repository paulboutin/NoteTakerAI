import SwiftUI

struct TranscriptReviewView: View {
    @ObservedObject var model: AppModel
    let session: Session
    @Binding var isEditing: Bool
    @State private var showSpeakers = false
    @State private var confirmRefresh = false
    @State private var splitting: TranscriptSegment?
    @State private var managingSpeakers = false

    var body: some View {
        let choices = session.speakerIDs.enumerated().map { index, id in
            (id: id, name: session.speakerNames?[id].flatMap { $0.isEmpty ? nil : $0 } ?? "Speaker \(index + 1)")
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Conversation title", text: Binding(get: { model.selected?.title ?? "" }, set: model.updateTitle))
                    .font(.title3.weight(.semibold)).textFieldStyle(.plain).disabled(model.busy)
                Button("Done editing") { isEditing = false }
            }
            HStack {
                Text("Transcript review · \(Session.timestamp(session.duration))")
                Spacer()
                Text("Changes save automatically")
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Open transcript", action: model.openTranscript)
                    .help("Open a separate copy of your current transcript. Edits in that document do not sync back here.")
                Button("Copy transcript", action: model.copyTranscript)
                    .help("Copy the full transcript with your latest wording and speaker names for pasting into an email.")
                Button("Export text…", action: model.exportTranscript)
                Spacer()
                Button("Manage speakers…") { managingSpeakers = true }
            }.disabled(model.busy || session.transcript.isEmpty)
            DisclosureGroup("Speakers and names", isExpanded: $showSpeakers) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Picker("Expected speakers", selection: Binding(get: { model.selected?.speakerCountHint ?? 2 }, set: model.updateSpeakerCount)) {
                            Text("Estimate automatically").tag(0)
                            ForEach(1...8, id: \.self) { Text(String($0)).tag($0) }
                        }.frame(maxWidth: 260).disabled(model.busy)
                        Button("Refresh voices") { confirmRefresh = true }.disabled(model.busy || !model.speakerEngine.isReady)
                        Spacer()
                    }
                    Text("The count applies when you refresh voices. To combine duplicate labels without reprocessing, use Merge into below.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ReviewSpeakerControls(model: model, session: session)
                }.padding(.top, 8)
            }
            if model.canUndoSpeakerMerge {
                Button("Undo speaker change", action: model.undoSpeakerMerge).disabled(model.busy)
            }
            if model.canUndoTranscriptSplit {
                Button("Undo last split", action: model.undoTranscriptSplit).disabled(model.busy)
            }
            if model.isProcessing {
                HStack {
                    ProgressView(value: model.progress)
                    Text(model.progressDescription).font(.caption)
                    Button("Cancel", action: model.cancelTranscription)
                }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(session.transcript) { passage in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                TranscriptClipButton(playback: model.playback, id: session.id.uuidString + ":" + passage.id.uuidString,
                                                     start: passage.start, end: session.playbackEnd(for: passage), disabled: model.busy) {
                                    model.playSection(id: passage.id.uuidString, start: passage.start, end: session.playbackEnd(for: passage),
                                                      source: passage.source, title: choices.first { $0.id == passage.speakerID }?.name ?? "Unassigned")
                                }
                                if session.tracks.count > 1 { Text(passage.source).font(.caption).foregroundStyle(.secondary) }
                                Spacer(minLength: 8)
                                Button("Split section…") { splitting = passage }.font(.caption).disabled(model.busy)
                                Picker("Speaker", selection: Binding(get: {
                                    model.selected?.transcript.first { $0.id == passage.id }?.speakerID ?? ""
                                }, set: { model.updatePassage(passage.id, speaker: $0) })) {
                                    Text("Unassigned").tag("")
                                    ForEach(choices, id: \.id) { choice in Text(choice.name).tag(choice.id) }
                                }.labelsHidden().frame(width: 200).disabled(model.busy)
                                    .accessibilityLabel("Speaker at " + Session.timestamp(passage.start))
                            }
                            TextField("Transcript text", text: Binding(get: {
                                model.selected?.transcript.first { $0.id == passage.id }?.text ?? ""
                            }, set: { model.updatePassage(passage.id, text: $0) }), axis: .vertical)
                                .font(.body).textFieldStyle(.plain).lineLimit(1...100)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading).disabled(model.busy)
                                .accessibilityLabel("Transcript at " + Session.timestamp(passage.start))
                        }.padding(12).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    }
                }.padding(2)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
            TranscriptPlaybackBar(playback: model.playback)
            Text("Play a section to check its speaker, then correct the words or speaker label. Original audio is kept.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(18).frame(minWidth: 550, maxWidth: .infinity, maxHeight: .infinity)
            .sheet(item: $splitting) { passage in
                TranscriptSplitView(model: model, session: session, passage: passage)
            }
            .sheet(isPresented: $managingSpeakers) { SpeakerManagerView(model: model) }
            .alert("Identify speakers again?", isPresented: $confirmRefresh) {
                Button("Cancel", role: .cancel) {}
                Button("Refresh voices") { model.identifySpeakers() }
            } message: { Text("Your names, text corrections, and manually corrected passages will be kept. Other labels will be refreshed using the expected speaker count.") }
    }
}

struct ReviewSpeakerControls: View {
    @ObservedObject var model: AppModel
    let session: Session
    @State private var managingSpeakers = false
    var body: some View {
        HStack {
            Text("Speakers").font(.subheadline.weight(.semibold))
            Text("\(session.speakerIDs.count) labels").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if model.canUndoSpeakerMerge { Button("Undo speaker change", action: model.undoSpeakerMerge).disabled(model.busy) }
            Button("Manage speakers…") { managingSpeakers = true }.disabled(model.busy)
        }.sheet(isPresented: $managingSpeakers) { SpeakerManagerView(model: model) }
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
                .font(.caption.monospacedDigit())
        }.buttonStyle(.borderless).disabled(disabled || (active && playback.isLoading))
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
            }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }
        if let message = playback.message { Text(message).font(.caption).foregroundStyle(.orange) }
    }
}
