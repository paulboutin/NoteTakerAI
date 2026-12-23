import AVFoundation
import Network

@MainActor
func checkWatchAudio(in directory: URL) async throws {
    let clip = WatchClip()
    try require(WatchClip(clip.filename) == clip && WatchClip("../" + clip.filename) == nil && WatchClip("bogus.m4a") == nil,
                "Only canonical recording names can enter the Watch inbox")
    let root = directory.appending(path: "Watch Inbox")
    let inbox = WatchInbox(root: root)
    let project = UUID()
    let header = WatchTransfer(filename: clip.filename, bytes: 5)
    try inbox.begin(header, project: project)
    try inbox.append(Data([1]))
    do { _ = try inbox.finish(); throw AppError.message("CHECK FAILED: incomplete Watch file accepted") }
    catch let error as AppError { try require(!error.localizedDescription.contains("CHECK FAILED"), "Short transfer rejected") }
    inbox.abort()
    try require(WatchClip.list(root.appending(path: project.uuidString)).isEmpty, "Interrupted file is invisible")
    try inbox.begin(header, project: project)
    try inbox.append(Data([1,2]))
    try inbox.append(Data([3,4,5]))
    let (_, saved) = try inbox.finish()
    try require(try Data(contentsOf: saved!) == Data([1,2,3,4,5]), "Ordered file receipt before acknowledgement")
    try inbox.complete(saved!)
    let reopened = WatchInbox(root: root)
    try reopened.begin(header, project: project)
    try reopened.append(Data([1,2,3,4,5]))
    try require(try reopened.finish().1 == nil, "Watch retransmission after a lost reply does not restore a deleted recording")

    let receiver = WatchReceiver(root: root)
    let recorder = Recorder()
    let devices = AudioDevices()
    let destination = directory.appending(path: "Mic")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let frames = Data(repeating: 35, count: 6400)
    receiver.receiveMic(frames)
    var lostLink = false
    recorder.onFailure = { _, fatal in lostLink = fatal }
    try await recorder.start(in: destination, mode: .watch, devices: devices, watch: receiver)
    for _ in 0..<5 { receiver.receiveMic(frames) }
    receiver.stopMic()
    let result = await recorder.stop()
    let audio = try AVAudioFile(forReading: destination.appending(path: result.tracks[0].filename))
    try require(lostLink && result.notice != nil && result.tracks[0].label == "Apple Watch" && audio.length == 16000,
                "Watch audio becomes a separate mono track and disconnect stops capture")
    try require(!receiver.micAvailable && receiver.microphone == nil, "Microphone unsubscribed after stop")
    print("PASS: Watch inbox validation, interruption, duplicate suppression, live microphone audio, disconnect handling")
}
