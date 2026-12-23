import AVFoundation
import CoreMedia
import CoreAudio

func checkSystemAudioWriting(in directory: URL) throws {
    let url = directory.appendingPathComponent("synthetic-system.caf")
    let writer = SystemAudioWriter(url: url, startTime: CMTime(seconds: 100, preferredTimescale: 16000))
    let first = try audioSample(at: 100.5)
    let second = try audioSample(at: 101.0)
    writer.queue.sync {
        writer.append(first)
        writer.append(second)
    }
    let result = writer.finish()
    try require(result.hasAudio && result.failure == nil, "System sample buffers are written successfully")
    try require(abs(result.offset - 0.5) < 0.001, "System clock offset retained")
    let file = try AVAudioFile(forReading: url)
    try require(abs(file.length - 9600) <= 1, "Silent gaps preserve time alignment")
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 9600)!
    try file.read(into: buffer)
    let samples = buffer.floatChannelData![0]
    try require(abs(samples[0] - 0.1) < 0.001 && abs(samples[8000] - 0.1) < 0.001, "Both audio blocks survive writing")
    try require(samples[4000] == 0, "Clock gap contains silence")
    print("PASS: system audio buffer conversion, disk writing, clock offset, silent gap preservation")
}

private func audioSample(at seconds: Double) throws -> CMSampleBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
    pcm.frameLength = 1600
    for index in 0..<1600 { pcm.floatChannelData![0][index] = 0.1 }
    var description: CMAudioFormatDescription?
    try require(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: format.streamDescription,
        layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
        formatDescriptionOut: &description) == noErr, "Create test audio format")
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 16000),
                                   presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 16000),
                                   decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    try require(CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
        makeDataReadyCallback: nil, refcon: nil, formatDescription: description, sampleCount: 1600,
        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
        sampleSizeArray: nil, sampleBufferOut: &sample) == noErr, "Create test sample buffer")
    try require(CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: kCFAllocatorDefault,
        blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList) == noErr, "Populate test audio samples")
    try require(CMSampleBufferSetDataReady(sample!) == noErr, "Mark test sample ready")
    return sample!
}

@MainActor
func checkAudioDevices(in directory: URL) async throws {
    let builtIn = AudioDevice(id: "mic", hardwareID: 1, name: "Internal")
    let monitor = AudioDevice(id: "display", hardwareID: 2, name: "Display Audio")
    var input = AudioRoute(direction: .input, choices: [builtIn, monitor], defaultID: monitor.id,
                           preference: "", savedName: monitor.name)
    try require(try input.resolve() == monitor, "System default chooses the display")
    input.defaultID = builtIn.id
    try require(try input.resolve() == builtIn, "System default follows a device change")
    input.preference = monitor.id
    try require(try input.resolve() == monitor, "A chosen microphone overrides the system")
    input.choices = [builtIn]
    try require((try? input.resolve()) == nil && input.label.contains("disconnected"), "Never silently use a different microphone")
    input.choices.append(AudioDevice(id: monitor.id, hardwareID: 99, name: monitor.name))
    try require(try input.resolve().hardwareID == 99, "Reconnect resolves the current hardware ID by UID")

    let suite = "NoteTakerAI-audio-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let devices = AudioDevices(defaults: defaults)
    try require(devices.input.preference.isEmpty && devices.output.preference.isEmpty, "Both routes default to macOS")
    if let mic = devices.input.choices.first {
        devices.select(mic.id, for: .input)
        let restored = AudioDevices(defaults: defaults)
        try require(restored.input.device == mic && restored.output.preference.isEmpty, "App input is independent and persistent")
        restored.select("", for: .input)
        try require(AudioDevices(defaults: defaults).input.preference.isEmpty, "Return to system default persists")
    }
    // Inspect the hardware format without starting the engine or capturing sound.
    if CommandLine.arguments.contains("--audio-devices") {
        for device in devices.input.choices {
            let input = try MicrophoneInput(device: device)
            let hardware = AudioHardwareDevice(id: device.hardwareID)
            let channels = try hardware.inputStreamConfiguration.reduce(0) { $0 + $1.mNumberChannels }
            try require(input.format.channelCount == channels && input.format.sampleRate == hardware.nominalSampleRate,
                        "Microphone format matches the selected hardware for " + device.name)
        }
        print("PASS: configured \(devices.input.choices.count) Core Audio inputs without starting capture")
    }
    print("PASS: independent system and pinned audio choices, disconnect, reconnect, preference restore")

    // Simulate a 48 kHz display input and a Mac audio stream on the same timeline.
    let micURL = directory.appendingPathComponent("display-mic.caf")
    let macURL = directory.appendingPathComponent("call-audio.caf")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let mic = try MicrophoneRelay(format: format, url: micURL) { _ in }
    let mac = SystemAudioWriter(url: macURL, startTime: CMTime(seconds: 10, preferredTimescale: 16000))
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
    buffer.frameLength = 4800
    buffer.floatChannelData![0].update(repeating: 0.25, count: 4800)
    for i in 0..<10 {
        mic.append(buffer)
        let sample = try audioSample(at: 10 + Double(i) / 10)
        mac.queue.sync { mac.append(sample) }
    }
    let failure = await mic.finishRecording()
    let result = mac.finish()
    try require(failure == nil && result.hasAudio && result.failure == nil, "Both tracks finish without errors")
    for (url, amplitude) in [(micURL, Float(0.25)), (macURL, Float(0.1))] {
        let file = try AVAudioFile(forReading: url)
        try require(file.processingFormat.sampleRate == 16000 && file.processingFormat.channelCount == 1 && abs(file.length - 16000) <= 1,
                    "Each recorded second has 16,000 mono samples after Stop")
        let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16000)!
        try file.read(into: audio)
        try require(abs(audio.floatChannelData![0][8000] - amplitude) < 0.001, "The two sources are saved independently")
    }
    print("PASS: concurrent microphone and Mac audio, 48 kHz conversion, separate 16 kHz CAF tracks, final flush")
}
