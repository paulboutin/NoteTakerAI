import AppKit
import SwiftUI

struct TranscriptSplitView: View {
    @ObservedObject var model: AppModel
    let session: Session
    let passage: TranscriptSegment
    @Environment(\.dismiss) private var dismiss
    @State private var offset: Int
    @State private var selectedSpeaker = ""
    @State private var customTime: Double?
    @State private var error: String?

    init(model: AppModel, session: Session, passage: TranscriptSegment) {
        self.model = model; self.session = session; self.passage = passage
        _offset = State(initialValue: TranscriptSplitPlan.wordStarts(in: passage.text).last ?? 0)
    }
    private var plan: TranscriptSplitPlan? {
        try? TranscriptSplitPlan(segment: passage, offset: offset, boundary: customTime, speaker: selectedSpeaker.isEmpty ? nil : selectedSpeaker)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Split section").font(.title2.weight(.semibold))
            Text("Select the first word spoken by the next person. The words from that point onward become a separate section.")
                .font(.callout).foregroundStyle(.secondary)
            SplitWordSelector(text: passage.text, offset: Binding(get: { offset }, set: { model.playback.stop(); offset = $0; customTime = nil }))
                .frame(height: 110).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            Picker("Second part’s speaker", selection: $selectedSpeaker) {
                Text("Unassigned").tag("")
                ForEach(session.speakerIDs, id: \.self) { id in Text(session.speakerName(id)).tag(id) }
            }
            if let plan {
                VStack(alignment: .leading, spacing: 8) {
                    TranscriptClipButton(playback: model.playback, id: session.id.uuidString + ":split-before:" + passage.id.uuidString,
                                         start: plan.left.start, end: plan.left.end) {
                        model.playSection(id: "split-before:" + passage.id.uuidString, start: plan.left.start, end: plan.left.end,
                                          source: passage.source, title: "Before split")
                    }
                    Text("\(passage.speakerID.map(session.speakerName) ?? "Unassigned"): \(plan.left.text)")
                    Divider()
                    TranscriptClipButton(playback: model.playback, id: session.id.uuidString + ":split-after:" + passage.id.uuidString,
                                         start: plan.right.start, end: plan.right.end) {
                        model.playSection(id: "split-after:" + passage.id.uuidString, start: plan.right.start, end: plan.right.end,
                                          source: passage.source, title: "After split")
                    }
                    Text("\(selectedSpeaker.isEmpty ? "Unassigned" : session.speakerName(selectedSpeaker)): \(plan.right.text)")
                }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Text("Split time").font(.caption)
                    Slider(value: Binding(get: { plan.right.start }, set: { customTime = $0; model.playback.stop() }),
                           in: (passage.start + 0.001)...(passage.end - 0.001))
                    Text(String(format: "%.2f s", plan.right.start)).font(.caption.monospacedDigit())
                }
                Text(customTime != nil ? "Using your adjusted audio boundary." : plan.exactTiming ? "Using the selected word’s saved timestamp. Listen to confirm the speaker change." : "This section has no matching word timing. The suggested boundary is approximate; adjust it while listening.")
                    .font(.caption).foregroundStyle(.secondary)
            } else { Text("Choose a word after the beginning of the section.").font(.callout).foregroundStyle(.secondary) }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
            HStack {
                Text("Both parts save automatically. Undo last split is available until your next section edit.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.playback.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Split and assign") {
                    do {
                        try model.splitPassage(sessionID: session.id, original: passage, offset: offset, boundary: customTime,
                                               speaker: selectedSpeaker.isEmpty ? nil : selectedSpeaker)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(plan == nil || model.busy)
            }
        }.padding(22).frame(width: 680)
    }
}

/// Selectable, read-only text: choosing a split cannot accidentally rewrite the transcript.
private struct SplitWordSelector: NSViewRepresentable {
    let text: String
    @Binding var offset: Int
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SplitSelectionScrollView(); scroll.hasVerticalScroller = true; scroll.borderType = .noBorder
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 630, height: 110))
        view.isEditable = false; view.isSelectable = true; view.isRichText = false
        view.font = .systemFont(ofSize: 14); view.textContainerInset = NSSize(width: 8, height: 8)
        view.isHorizontallyResizable = false; view.isVerticallyResizable = true
        view.minSize = NSSize(width: 0, height: 110)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = NSSize(width: 630, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = []; view.textContainer?.widthTracksTextView = false
        view.string = text; view.delegate = context.coordinator
        scroll.documentView = view
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        let end = (text as NSString).rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: NSRange(location: offset, length: (text as NSString).length - offset)).location
        let range = NSRange(location: offset, length: (end == NSNotFound ? (text as NSString).length : end) - offset)
        if view.selectedRange() != range {
            context.coordinator.updating = true; view.setSelectedRange(range); context.coordinator.updating = false
            view.scrollRangeToVisible(range)
        }
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SplitWordSelector
        var updating = false
        init(_ parent: SplitWordSelector) { self.parent = parent }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView else { return }
            let location = view.selectedRange().location
            let starts = TranscriptSplitPlan.wordStarts(in: parent.text)
            let selected = starts.last(where: { $0 <= location }) ?? 0
            if parent.offset != selected { parent.offset = selected }
        }
    }
}

/// Keep the document and layout container bounded to the viewport. NSTextView's
/// automatic sizing otherwise permits a single long line in a SwiftUI sheet.
private final class SplitSelectionScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let text = documentView as? NSTextView, let container = text.textContainer,
              let manager = text.layoutManager, contentSize.width > 0 else { return }
        let width = contentSize.width
        container.containerSize = NSSize(width: max(1, width - text.textContainerInset.width * 2), height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let height = max(contentSize.height, manager.usedRect(for: container).height + text.textContainerInset.height * 2)
        let size = NSSize(width: width, height: height)
        if text.frame.size != size { text.setFrameSize(size) }
        if contentView.bounds.origin.x != 0 { contentView.scroll(to: NSPoint(x: 0, y: contentView.bounds.origin.y)) }
    }
}
