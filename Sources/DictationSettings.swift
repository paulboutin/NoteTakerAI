import SwiftUI

struct DictationSettingsHost: View {
    @ObservedObject var model: AppModel
    var body: some View { DictationSettingsView(dictation: model.dictation) }
}

struct DictationSettingsView: View {
    @ObservedObject var dictation: DictationController
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Dictation").font(.title2.weight(.semibold))
            Picker("Speech recognition", selection: Binding(get: { dictation.selectedEngine }, set: dictation.selectEngine)) {
                ForEach(DictationEngineChoice.allCases) { Text($0.name).tag($0) }
            }.disabled(dictation.isActive)
            Toggle("Clean up dictation after stopping", isOn: Binding(get: { dictation.cleanupEnabled }, set: dictation.setCleanupEnabled))
                .disabled(dictation.isActive)
            Text("Fix grammar, spelling, punctuation, and paragraph breaks. Remove filler words and accidental repetition while preserving your meaning.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Local AI loads only for cleanup and adds a short delay after Stop. Review the result before sending. The original draft is kept, and you can skip cleanup with Control–Shift–D.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(24).frame(width: 500, height: 310)
    }
}
