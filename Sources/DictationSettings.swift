import SwiftUI
import CoreImage.CIFilterBuiltins

struct AudioDevicePicker: View {
    @ObservedObject var devices: AudioDevices
    let direction: AudioDirection
    var body: some View {
        let route = direction == .input ? devices.input : devices.output
        Picker(selection: Binding(get: { route.preference }, set: { devices.select($0, for: direction) })) {
            Text("System Default · " + (route.systemDefault?.name ?? "Unavailable")).tag("")
            Divider()
            ForEach(route.choices) { device in Text(device.name).tag(device.id) }
            if !route.preference.isEmpty && route.device == nil {
                Text(route.label).tag(route.preference).disabled(true)
            }
        } label: {
            Label(direction.rawValue, systemImage: direction == .input ? "mic" : "speaker.wave.2")
        }.help(direction.rawValue + " · " + route.label)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        TabView {
            Form {
                Section {
                    AudioDevicePicker(devices: model.devices, direction: .input)
                        .disabled(model.isPreparing || model.isRecording || model.isReservingDictation || model.dictation.isActive)
                    AudioDevicePicker(devices: model.devices, direction: .output)
                } header: {
                    Text("Audio")
                } footer: {
                    Text("The microphone is used for recording and dictation. Speakers control playback in NoteTakerAI only. System Default follows macOS Sound settings.")
                }
                DictationSettingsView(dictation: model.dictation)
            }.formStyle(.grouped)
                .tabItem { Label("Audio & Dictation", systemImage: "waveform") }
            WatchSettings(model: model, watch: model.watch)
                .tabItem { Label("Apple Watch", systemImage: "applewatch") }
        }.frame(width: 540, height: 560)
    }
}

struct DictationCleanupPicker: View {
    @AppStorage(DictationCleanupMode.key) private var mode = DictationCleanupMode.preference()

    var body: some View {
        Picker("After Stop", selection: $mode) {
            ForEach(DictationCleanupMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }.help("Polish Speech removes fillers, pauses and accidental repeats. Grammar adds a local AI edit.")
    }
}

private struct DictationSettingsView: View {
    @ObservedObject var dictation: DictationController
    @AppStorage(DictationWindowPreference.backgroundKey) private var background = false
    var body: some View {
        Section {
            Picker("Speech Recognition", selection: Binding(get: { dictation.selectedEngine }, set: dictation.selectEngine)) {
                ForEach(DictationEngineChoice.allCases) { Text($0.name).tag($0) }
            }.disabled(dictation.isActive)
            DictationCleanupPicker().disabled(dictation.isActive)
            Text("Polish Speech removes pause marks, repeated words and fillers like “um” and “uh.” Grammar also corrects spelling and punctuation.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Dictate in the background", isOn: $background)
                .toggleStyle(.switch)
        } header: {
            Text("Dictation")
        } footer: {
            Text("In other apps, ⌃⇧D starts and stops dictation at the cursor. Background dictation keeps the window closed. Choose Open Last Dictation in the menu bar to see your draft.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WatchSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var watch: WatchReceiver
    @State private var showCode = false
    @State private var unpair = false
    @State private var destination: UUID?
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Watch Sync", value: watch.status)
                if let key = watch.pair {
                    LabeledContent("Save to", value: model.projects.first { $0.id == watch.projectID }?.name ?? "Unavailable")
                    HStack {
                        Button(showCode ? "Hide Code" : "Pair iPhone…") { showCode.toggle(); copied = false }
                        Spacer()
                        Button("Disconnect…") { unpair = true }.disabled(model.busy)
                    }
                    if showCode {
                        HStack(spacing: 16) {
                            if let image = qr(key.code) {
                                Image(nsImage: image).interpolation(.none).resizable().frame(width: 122, height: 122)
                                    .padding(10).background(.white).accessibilityLabel("Private pairing code")
                            }
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Scan this private code with NoteTakerAI on your iPhone. Keep both devices on the same Wi-Fi.")
                                Button(copied ? "Code Copied" : "Copy Pairing Code") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(key.code, forType: .string)
                                    copied = true
                                }
                            }
                        }
                    }
                    if let problem = watch.problem {
                        Text(problem).foregroundStyle(.orange)
                        Button("Retry") { watch.retry() }.disabled(model.busy)
                    }
                    if !watch.pending.isEmpty { Text("\(watch.pending.count) recording(s) waiting to import") }
                } else {
                    Picker("Save to", selection: $destination) {
                        ForEach(model.projects) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button("Enable Watch Sync") {
                        if let destination { watch.enable(project: destination); showCode = watch.pair != nil }
                    }.disabled(model.busy || destination == nil)
                    if let problem = watch.problem { Text(problem).foregroundStyle(.orange) }
                }
            } header: {
                Text("Apple Watch")
            } footer: {
                Text("Record on your Watch even when away from your phone. Open the companion app on your iPhone to sync. This Mac saves and transcribes recordings in the chosen project.")
            }
            Section {
                Label(watch.micAvailable ? "Watch microphone connected" : "Use as a microphone", systemImage: "mic")
                Text("Keep the iPhone app open. Tap Mac Mic on your Watch, then choose Apple Watch in New Recording. Stop Mac Mic on your wrist when finished.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { destination = model.selectedProjectID }
        .onChange(of: watch.status) { if watch.status == "iPhone connected" { showCode = false } }
        .confirmationDialog("Disconnect this Mac and revoke the pairing code?", isPresented: $unpair) {
            Button("Disconnect", role: .destructive) { watch.disable(); showCode = false }
        } message: { Text("Saved recordings stay in your projects. Pair again to resume syncing.") }
    }

    private func qr(_ code: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: image.extent.size)
    }
}
