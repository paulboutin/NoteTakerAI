import AVFoundation
import CoreMedia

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
