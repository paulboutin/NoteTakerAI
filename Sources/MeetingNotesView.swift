import SwiftUI

struct MeetingNotesView: View {
    @ObservedObject var model: AppModel
    let session: Session

    var body: some View {
        if model.generatingNotes {
            VStack(spacing: 14) {
                Label("Writing meeting notes", systemImage: "sparkles").font(.title3.bold())
                if model.progress == 0 {
                    ProgressView().controlSize(.small)
                } else {
                    ProgressView(value: model.progress)
                }
                Text(model.progressDescription).foregroundStyle(.secondary)
                Button("Cancel", action: model.cancelTranscription)
            }.frame(maxWidth: 340).padding()
        } else if let notes = session.currentNotes {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text(notes.isHighlights ? "Highlights" : "Summary").font(.title2.bold())
                        Spacer()
                        Button("Copy Notes", systemImage: "doc.on.doc", action: model.copyMeetingNotes)
                        Button("Regenerate", systemImage: "arrow.clockwise", action: model.generateMeetingNotes)
                            .disabled(MeetingNotesEngine.unavailableReason != nil)
                    }.disabled(model.busy)
                    if notes.isHighlights {
                        Label("These highlights were saved by an earlier build. Choose Regenerate for a summary.", systemImage: "text.quote")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(verbatim: notes.summary).font(.system(size: 15)).lineSpacing(5).textSelection(.enabled)
                    }
                    section(notes.isHighlights ? "Transcript excerpts" : "Key takeaways", icon: "lightbulb", items: notes.takeaways, empty: "No key takeaways identified.")
                    section(notes.isHighlights ? "Possible follow-ups" : "Follow-ups", icon: "checklist", items: notes.followUps, empty: "No follow-ups identified.")
                    Divider()
                    Label(notes.isHighlights ? "Original transcript excerpts" : (notes.method ?? "Generated on this Mac. Check names and deadlines against the recording."), systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: 830, alignment: .leading).padding(.horizontal, 32).padding(.vertical, 22)
            }.frame(maxWidth: .infinity)
        } else {
            let unavailable = MeetingNotesEngine.unavailableReason
            let stale = session.meetingNotes != nil
            ContentUnavailableView {
                Label(stale ? "Transcript changed" : "Meeting Notes", systemImage: "sparkles")
            } description: {
                Text(unavailable ?? (stale
                    ? "Generate fresh notes to include the latest wording and speaker names."
                    : "Get a summary, key takeaways and follow-ups from this transcript. Everything runs on your Mac."))
            } actions: {
                if unavailable == nil {
                    Button(stale ? "Regenerate Notes" : "Generate Meeting Notes", action: model.generateMeetingNotes)
                        .controlSize(.large).buttonStyle(.borderedProminent).disabled(model.busy)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, icon: String, items: [MeetingNotes.Point], empty: String) -> some View {
        Divider()
        Label(title, systemImage: icon).font(.title3.weight(.semibold))
        if items.isEmpty {
            Text(empty).foregroundStyle(.secondary)
        } else {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("•").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(verbatim: item.text).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
                        if let id = item.segmentID, let source = session.transcript.first(where: { $0.id == id }) {
                            reference(source, through: item.endSegmentID)
                        }
                    }
                }
            }
        }
    }

    private func reference(_ passage: TranscriptSegment, through lastID: UUID?) -> some View {
        let last = lastID.flatMap { id in session.transcript.first { $0.id == id } } ?? passage
        let end = session.playbackEnd(for: last)
        let sourceText = last.id == passage.id ? passage.text : session.transcript
            .filter { $0.start >= passage.start && $0.start <= last.start && $0.source == passage.source && $0.speakerID == passage.speakerID }
            .map(\.text).joined(separator: " ")
        let name = passage.speakerID.map(session.speakerName) ?? passage.source
        let key = "note:" + passage.id.uuidString + ":" + last.id.uuidString
        return DisclosureGroup {
            Text(verbatim: sourceText).lineSpacing(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
        } label: {
            HStack(spacing: 10) {
                Text(name).lineLimit(1).truncationMode(.tail)
                TranscriptClipButton(playback: model.playback, id: session.id.uuidString + ":" + key,
                                     start: passage.start, end: end, disabled: model.busy) {
                    model.playSection(id: key, start: passage.start, end: end, source: passage.source, title: name)
                }.fixedSize()
            }
        }.font(.callout).foregroundStyle(.secondary)
    }
}
