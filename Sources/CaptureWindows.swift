import SwiftUI

struct RecordingCaptureView: View {
    @ObservedObject var model: AppModel
    let openRecording: () -> Void
    let newRecording: () -> Void

    private var capture: Session? { model.sessions.first { $0.id == model.captureSessionID } }
    private var status: String {
        if model.isPreparing { return model.isRecording ? "Saving…" : "Starting…" }
        if model.isRecording { return "Recording" }
        return capture == nil ? "Ready to Record" : "Recording Saved"
    }

    var body: some View {
        VStack(spacing: 16) {
            Label(model.projects.first { $0.id == (capture?.projectID ?? model.selectedProjectID) }?.name ?? "On My Mac",
                  systemImage: "folder").foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                Label(status, systemImage: model.isRecording ? "record.circle.fill" : capture == nil ? "waveform" : "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(model.isRecording ? Color.red : .secondary)
                Text(Session.timestamp(model.isRecording ? model.elapsed : capture?.duration ?? 0))
                    .font(.system(size: 52, weight: .light, design: .rounded)).monospacedDigit()
            }
            if model.isPreparing {
                ProgressView().controlSize(.small)
            } else if model.isRecording {
                Text(model.mode.rawValue).foregroundStyle(.secondary)
                Button("Stop Recording", systemImage: "stop.fill", action: model.toggleRecording)
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(.red)
            } else if let capture {
                Text(capture.title).lineLimit(1)
                HStack {
                    Button("New Recording", action: newRecording)
                    Button("Open Recording", action: openRecording).buttonStyle(.borderedProminent)
                }.disabled(model.busy).controlSize(.large)
            } else {
                RecordingSources(model: model, devices: model.devices, watch: model.watch)
            }
            Spacer(minLength: 0)
            if let error = model.error {
                ScrollView { Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }.frame(height: 60)
            } else {
                Text(hint).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(24).frame(width: 500, height: 470)
    }

    private var hint: String {
        if model.isRecording { return "Closing this window keeps recording. Press ⌃⇧R to stop." }
        if capture != nil { return "Open the recording to listen or create a transcript." }
        return !model.mode.includesMac ? "Audio stays on this Mac."
            : "Includes Mac audio · Use headphones to prevent echo. Notifications can also be recorded."
    }
}

private struct RecordingSources: View {
    @ObservedObject var model: AppModel
    @ObservedObject var devices: AudioDevices
    @ObservedObject var watch: WatchReceiver
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if watch.pair != nil || model.mode.usesWatch {
                Picker("Input", selection: Binding(get: { model.mode.usesWatch }, set: { useWatch in
                    model.mode = useWatch ? (model.mode.includesMac ? .watchAndSystem : .watch)
                        : (model.mode.includesMac ? .microphoneAndSystem : .microphone)
                })) {
                    Text("Mac").tag(false)
                    Text("Apple Watch").tag(true)
                }.pickerStyle(.segmented)
            }
            if model.mode.usesWatch {
                Label(watch.micAvailable ? "Watch microphone connected" : "Open the iPhone app and tap Mac Mic on your Watch.",
                      systemImage: "applewatch").font(.callout)
            } else {
                AudioDevicePicker(devices: devices, direction: .input)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Toggle(isOn: Binding(get: { model.mode.includesMac },
                                 set: { include in
                model.mode = model.mode.usesWatch ? (include ? .watchAndSystem : .watch) : (include ? .microphoneAndSystem : .microphone)
            })) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Include Mac Audio", systemImage: "speaker.wave.2")
                        .font(.headline)
                    Text("For calls, record the other participants on a separate track alongside your microphone.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
        }.padding(16).background(.background, in: RoundedRectangle(cornerRadius: 12))
            .disabled(model.busy)
        Button(!model.mode.includesMac ? "Start Recording" : "Record Both Tracks",
               systemImage: "record.circle", action: model.toggleRecording)
            .buttonStyle(.borderedProminent).controlSize(.large).tint(.red)
            .disabled(model.busy || (model.mode.usesWatch ? !watch.micAvailable : devices.input.device == nil))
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
    private var status: String {
        if controller.isCleaning { return "Cleaning up…" }
        if controller.isStopping { return "Finishing…" }
        if controller.isStarting { return "Starting…" }
        if controller.isDictating { return "Listening" }
        return controller.text.isEmpty ? "Ready to Dictate" : "Draft"
    }
    private var external: Bool { !controller.targetName.isEmpty && controller.targetName != "This dictation window" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Label(status, systemImage: controller.isActive ? "waveform" : "doc.text")
                    .font(.headline).foregroundStyle(controller.isActive ? Color.accentColor : .primary)
                Spacer()
                Button("New Dictation", systemImage: "square.and.pencil", action: newDocument)
                    .labelStyle(.iconOnly).help("New Dictation (⌘N)")
                Button("Copy Text", systemImage: "doc.on.doc", action: controller.copyText)
                    .disabled(controller.text.isEmpty)
                Menu("More", systemImage: "ellipsis.circle") {
                    if !controller.originalText.isEmpty { Button("Copy Original", action: controller.copyOriginal) }
                    Button("Show Drafts in Finder") { NSWorkspace.shared.open(controller.draftsDirectory) }
                }.menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize().help("Draft Options")
            }.buttonStyle(.borderless).padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            TextEditor(text: Binding(get: { controller.text }, set: controller.updateDraft))
                .font(.system(size: 16)).lineSpacing(5).disabled(controller.isActive)
                .scrollContentBackground(.hidden).padding(18).frame(minHeight: 160)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(alignment: .topLeading) {
                    if controller.text.isEmpty {
                        Text(controller.isDictating ? "Listening…" : "Start dictation or type here…")
                            .font(.system(size: 16)).foregroundStyle(.tertiary)
                            .padding(.leading, 24).padding(.top, 19).allowsHitTesting(false)
                    }
                }.accessibilityLabel("Dictation document")
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let message = controller.message { Text(message).font(.callout).foregroundStyle(.orange) }
                if let summary = controller.cleanupSummary { Text(summary).font(.callout).foregroundStyle(.secondary) }
                if external {
                    Label("Dictation also goes to the original field in \(controller.targetName).", systemImage: "arrow.up.right.square")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        AudioDevicePicker(devices: model.devices, direction: .input)
                            .disabled(anotherCapture)
                        Picker("Speech Recognition", selection: Binding(get: { controller.selectedEngine }, set: controller.selectEngine)) {
                            ForEach(DictationEngineChoice.allCases) { Text($0.name).tag($0) }
                        }.labelsHidden().fixedSize()
                        DictationCleanupPicker().disabled(anotherCapture)
                    }.disabled(controller.isActive)
                    Spacer()
                    Group {
                        if controller.isCleaning {
                            Button("Skip Cleanup", action: controller.skipCleanup)
                        } else if controller.isActive {
                            Button("Stop Dictation", systemImage: "stop.fill") { Task { await controller.stop() } }
                                .tint(.red).disabled(controller.isStopping)
                        } else {
                            Button(controller.text.isEmpty ? "Start Dictation" : "Continue Dictation", systemImage: "mic.fill", action: resume)
                                .disabled(anotherCapture)
                        }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }.padding(.horizontal, 22).padding(.vertical, 16)
        }.frame(minWidth: 540, minHeight: 440)
    }
}
