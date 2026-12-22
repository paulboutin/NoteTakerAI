import SwiftUI

struct RecordingCaptureView: View {
    @ObservedObject var model: AppModel
    let openRecording: () -> Void
    let newRecording: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(model.isPreparing ? (model.isRecording ? "Saving recording…" : "Starting recording…") : model.isRecording ? "Recording" : model.captureSessionID == nil ? "New recording" : "Recording saved", systemImage: "mic.fill")
                .font(.title2.weight(.semibold)).foregroundStyle(model.isRecording ? .red : .primary)
            Text(model.currentProject?.name ?? "Local project").foregroundStyle(.secondary)
            Text(Session.timestamp(model.isRecording ? model.elapsed : model.sessions.first(where: { $0.id == model.captureSessionID })?.duration ?? 0))
                .font(.system(size: 42, weight: .light, design: .monospaced))
            Picker("Audio", selection: $model.mode) {
                ForEach(CaptureMode.allCases) { Text($0.rawValue).tag($0) }
            }.disabled(model.isRecording || model.isPreparing)
            if model.isRecording {
                Button("Stop recording", action: model.toggleRecording).buttonStyle(.borderedProminent).tint(.red).disabled(model.isPreparing)
            } else if !model.isPreparing {
                if model.captureSessionID != nil {
                    HStack { Button("Open recording", action: openRecording).buttonStyle(.borderedProminent); Button("New recording", action: newRecording) }
                }
                else { Button("Start recording", action: model.toggleRecording).buttonStyle(.borderedProminent).disabled(model.busy) }
            }
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.orange) }
            Spacer(minLength: 0)
            Text("Audio is saved on this Mac. Closing this window keeps an active recording running; Control–Shift–R stops it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(24).frame(width: 470, height: 390)
    }
}

struct DictationDocumentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var controller: DictationController
    let resume: () -> Void
    let newDocument: () -> Void
    private var anotherCapture: Bool {
        model.isRecording || model.isPreparing || model.isProcessing || model.isReservingDictation || (model.dictation !== controller && model.dictation.isActive)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Dictation").font(.title2.weight(.semibold))
                Spacer()
                Button("New dictation", action: newDocument)
            }
            Text(controller.isCleaning ? "Cleaning up…" : controller.isStopping ? "Finishing…" : controller.isStarting ? "Starting dictation…" : controller.isDictating ? "Listening → \(controller.targetName)" : "Ready to dictate")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                if controller.isCleaning {
                    Button("Skip cleanup", action: controller.skipCleanup)
                } else if controller.isActive {
                    Button("Stop dictation") { Task { await controller.stop() } }
                        .buttonStyle(.borderedProminent).disabled(controller.isStopping)
                } else {
                    Button(controller.text.isEmpty ? "Start dictation" : "Continue dictation", action: resume)
                        .buttonStyle(.borderedProminent).disabled(anotherCapture)
                }
                Spacer()
                Button("Copy text", action: controller.copyText).disabled(controller.text.isEmpty)
                if !controller.originalText.isEmpty { Button("Copy original", action: controller.copyOriginal) }
            }
            TextEditor(text: Binding(get: { controller.text }, set: controller.updateDraft))
                .font(.body).disabled(controller.isActive).frame(minHeight: 180)
                .accessibilityLabel("Dictation document")
            if let message = controller.message { Text(message).font(.caption).foregroundStyle(.orange) }
            if let summary = controller.cleanupSummary { Text(summary).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Picker("Engine", selection: Binding(get: { controller.selectedEngine }, set: controller.selectEngine)) {
                    ForEach(DictationEngineChoice.allCases) { Text($0.name).tag($0) }
                }.frame(maxWidth: 340).disabled(controller.isActive)
                Spacer()
                Button("Show drafts") { NSWorkspace.shared.open(controller.draftsDirectory) }
            }
            Toggle("Clean up after stopping", isOn: Binding(get: { controller.cleanupEnabled }, set: controller.setCleanupEnabled))
                .disabled(controller.isActive)
            Text(controller.targetName.isEmpty || controller.targetName == "This dictation window"
                 ? "Continue adds to this document. Copy text to paste into another app."
                 : "Continue adds to this document and its original field in \(controller.targetName).")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(minWidth: 540, minHeight: 480)
    }
}
