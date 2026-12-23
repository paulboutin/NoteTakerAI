import SwiftUI

struct SpeakerManagerView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var source: String?
    @State private var destination = ""
    @State private var removing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Speakers").font(.title2.bold())
            Text("Names are shared across this project. Merging or removing a speaker only changes this recording.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let session = model.selected {
                let ids = session.speakerIDs
                List {
                    ForEach(Array(ids.enumerated()), id: \.element) { number, id in
                        let count = session.transcript.filter { $0.speakerID == id }.count
                        HStack(spacing: 12) {
                            SpeakerBadge(index: number, name: session.speakerName(id))
                            VStack(alignment: .leading, spacing: 4) {
                                TextField("Speaker \(number + 1)", text: Binding(
                                    get: { model.selected?.speakerNames?[id] ?? "" },
                                    set: { if model.selection == session.id { model.renameSpeaker(id, name: $0) } }
                                )).textFieldStyle(.plain).font(.headline)
                                    .accessibilityLabel("Name for speaker \(number + 1)")
                                Text(count == 1 ? "1 section" : "\(count) sections")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu {
                                if let people = model.currentProject?.speakers, !people.isEmpty {
                                    Menu("Use Project Speaker", systemImage: "person.2") {
                                        ForEach(people) { person in
                                            Button(person.name) { model.linkSpeaker(id, to: person.id) }
                                        }
                                    }
                                    Divider()
                                }
                                Button("Merge…", systemImage: "person.2") {
                                    source = id
                                    removing = false
                                    destination = ids.first { $0 != id } ?? ""
                                }.disabled(ids.count < 2)
                                Button("Remove…", systemImage: "minus.circle", role: .destructive) {
                                    source = id
                                    removing = true
                                    destination = ""
                                }
                            } label: {
                                Label("Options for " + session.speakerName(id), systemImage: "ellipsis.circle")
                            }.menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
                                .help("Link, merge, or remove this speaker")
                        }.padding(.vertical, 6)
                    }
                }.listStyle(.inset).frame(height: 220).disabled(model.busy || source != nil)
                    .overlay {
                        if ids.isEmpty { ContentUnavailableView("No Speakers", systemImage: "person.2") }
                    }
                if let source, session.speakerIDs.contains(source) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(removing ? "Remove" : "Merge") \(session.speakerName(source)) (Speaker \((session.speakerIDs.firstIndex(of: source) ?? 0) + 1))")
                            .font(.headline)
                        Picker(removing ? "Move its sections to" : "Same person as", selection: $destination) {
                            if removing { Text("Unassigned").tag("") }
                            ForEach(session.speakerIDs.filter { $0 != source }, id: \.self) { id in
                                Text("\(session.speakerName(id)) (Speaker \((session.speakerIDs.firstIndex(of: id) ?? 0) + 1))").tag(id)
                            }
                        }
                        Text("Wording and audio are kept. This changes labels in this conversation only.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Cancel") { self.source = nil }
                            Button(removing ? "Remove speaker label" : "Merge speakers") {
                                if removing { model.removeSpeaker(source, reassigningTo: destination.isEmpty ? nil : destination) }
                                else { model.mergeSpeaker(source, into: destination) }
                                self.source = nil
                            }.buttonStyle(.borderedProminent).disabled(model.busy || (!removing && destination.isEmpty))
                        }
                    }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            HStack {
                Button("Add Speaker", systemImage: "plus", action: model.addSpeaker)
                    .disabled(model.busy || source != nil)
                if model.canUndoSpeakerMerge {
                    Button("Undo Speaker Change", action: model.undoSpeakerMerge).disabled(model.busy || source != nil)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(source != nil)
            }
        }.padding(22).frame(width: 560)
    }
}
