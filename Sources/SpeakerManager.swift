import SwiftUI

struct SpeakerManagerView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var source: String?
    @State private var destination = ""
    @State private var removing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Speakers in this conversation").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
            }
            Text("Add a label only when a person is missing. The expected speaker count guides detection; it does not add or remove these labels.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Names are shared with linked project speakers. Merge and Remove affect this conversation only.")
                .font(.caption).foregroundStyle(.secondary)
            if let session = model.selected {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(session.speakerIDs.enumerated()), id: \.element) { number, id in
                            let count = session.transcript.filter { $0.speakerID == id }.count
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Speaker \(number + 1)").font(.caption).foregroundStyle(.secondary)
                                    TextField("Name", text: Binding(get: { model.selected?.speakerNames?[id] ?? "" }, set: { model.renameSpeaker(id, name: $0) }))
                                        .textFieldStyle(.roundedBorder).frame(width: 200)
                                }
                                Text(count == 0 ? "No transcript sections" : "\(count) sections").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("Merge…") {
                                    source = id; removing = false
                                    destination = session.speakerIDs.first { $0 != id } ?? ""
                                }.disabled(session.speakerIDs.count < 2)
                                Button("Remove…") { source = id; removing = true; destination = "" }
                            }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.frame(minHeight: 180, maxHeight: 330)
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
                Button("Add missing person", action: model.addSpeaker).disabled(model.busy)
                Spacer()
                if model.canUndoSpeakerMerge { Button("Undo speaker change", action: model.undoSpeakerMerge).disabled(model.busy) }
            }
        }.padding(22).frame(width: 680)
    }
}
