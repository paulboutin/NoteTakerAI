import AVFoundation
import Foundation

@MainActor
func checkCaptureControls() throws {
    try require(CaptureShortcut.resolve(signature: CaptureShortcut.signature, id: 1) == .dictation, "Dictation hotkey routes only to Dictate")
    try require(CaptureShortcut.resolve(signature: CaptureShortcut.signature, id: 2) == .recording, "Recording hotkey routes only to Record")
    try require(CaptureShortcut.resolve(signature: 0, id: 1) == nil && CaptureShortcut.resolve(signature: CaptureShortcut.signature, id: 99) == nil,
                "Other applications' hotkeys cannot toggle capture")
    let shortcuts = CaptureShortcuts()
    var actions: [CaptureShortcut] = []
    shortcuts.action = { actions.append($0) }
    shortcuts.handle(.dictation, pressed: true)
    shortcuts.handle(.dictation, pressed: true)
    shortcuts.handle(.recording, pressed: true)
    shortcuts.handle(.dictation, pressed: false)
    shortcuts.handle(.dictation, pressed: true)
    try require(actions == [.dictation, .recording, .dictation], "Held keys do not repeatedly start and stop capture; keys remain independent")

    let suite = "NoteTakerAI.WindowTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    try require(DictationWindowPreference.shouldShow(hasExternalTarget: true, defaults: defaults), "Show the window on first use")
    defaults.set(true, forKey: DictationWindowPreference.backgroundKey)
    try require(!DictationWindowPreference.shouldShow(hasExternalTarget: true, defaults: UserDefaults(suiteName: suite)!),
                "Background dictation remembers the choice and suppresses the external window")
    try require(DictationWindowPreference.shouldShow(hasExternalTarget: false, defaults: defaults), "Internal dictation always has a visible editor")
    defaults.set(false, forKey: DictationWindowPreference.backgroundKey)
    try require(DictationWindowPreference.shouldShow(hasExternalTarget: true, defaults: defaults), "Window can be restored for external dictation")
    print("PASS: background dictation, external-only suppression, preference persistence and opt-out")

    let activity = SpeechActivity()
    try require(!activity.isRecent(at: 10), "Silence starts with the default icon")
    activity.observe(level: 0.03, at: 10)
    activity.observe(level: 0, at: 10.1)
    try require(activity.isRecent(at: 10.2) && !activity.isRecent(at: 10.3), "Voice flashes briefly and quiet returns to default")
    activity.reset()
    activity.observe(level: .nan, at: 11)
    try require(!activity.isRecent(at: 11), "Stopped capture and invalid samples cannot leave a stuck activity indicator")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
    buffer.frameLength = 1024
    for index in 0..<1024 { buffer.floatChannelData![0][index] = 0; buffer.floatChannelData![1][index] = 0.02 }
    activity.observe(buffer)
    try require(activity.isRecent(at: ProcessInfo.processInfo.systemUptime), "Microphone activity is detected on either input channel")
    activity.reset()
    let interleavedFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: true)!
    let interleaved = AVAudioPCMBuffer(pcmFormat: interleavedFormat, frameCapacity: 1024)!
    interleaved.frameLength = 1024
    interleaved.floatChannelData![0].update(repeating: 0, count: 2048)
    for frame in 768..<1024 { interleaved.floatChannelData![1][frame * interleaved.stride] = 0.02 }
    activity.observe(interleaved)
    try require(activity.isRecent(at: ProcessInfo.processInfo.systemUptime), "Interleaved microphones include late speech on the second channel")
    print("PASS: global capture shortcut routing, key repeat protection, microphone activity, silence/stop reset")
}
