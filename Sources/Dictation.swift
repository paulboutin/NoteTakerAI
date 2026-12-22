import AppKit
import AVFoundation
import Combine

@MainActor
final class DictationController: ObservableObject {
    @Published private(set) var isStarting = false
    @Published private(set) var isDictating = false
    @Published private(set) var isStopping = false
    @Published private(set) var isCleaning = false
    @Published private(set) var cleanupEnabled: Bool
    @Published private(set) var originalText = ""
    @Published private(set) var cleanupSummary: String?
    @Published private(set) var targetName = ""
    @Published private(set) var text = ""
    @Published private(set) var message: String?
    @Published private(set) var lastPhraseDelay: Double?
    @Published private(set) var selectedEngine: DictationEngineChoice
    @Published private(set) var lastUsedEngine: DictationEngineChoice
    let speechActivity = SpeechActivity()
    var isActive: Bool { isStarting || isDictating || isStopping }
    private let engine = AVAudioEngine()
    private var relay: DictationMicrophoneRelay?
    private var worker: WhisperDictationWorker?
    private var apple: AppleDictationSession?
    private var target: DictationTarget?
    private var transcript = DictationTranscript()
    private var generation = UUID()
    private var tapInstalled = false
    private var stopTask: Task<Void, Never>?
    private var pendingSave: DispatchWorkItem?
    private var draftURL: URL?
    private var cleanupWorker: DictationCleanupWorker?
    private var cleanupAllowed = true
    private var cleanupSkipped = false
    private var continuationPrefix = ""
    var canContinue: Bool { !isActive && !text.isEmpty }
    private let drafts: URL
    var draftsDirectory: URL {
        try? FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        return drafts
    }

    init(restoreLatest: Bool = true, draftsDirectory: URL? = nil) {
        cleanupEnabled = UserDefaults.standard.bool(forKey: "dictationCleanupEnabled")
        selectedEngine = UserDefaults.standard.string(forKey: "dictationEngine").flatMap(DictationEngineChoice.init(rawValue:)) ?? .whisper
        lastUsedEngine = UserDefaults.standard.string(forKey: "lastDictationEngine").flatMap(DictationEngineChoice.init(rawValue:)) ?? .whisper
        drafts = draftsDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NoteTakerAI/DictationDrafts", isDirectory: true)
        if restoreLatest, let files = try? FileManager.default.contentsOfDirectory(at: drafts, includingPropertiesForKeys: [.contentModificationDateKey]),
           let latest = files.filter({ $0.pathExtension == "txt" }).sorted(by: {
               ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
               ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
           }).first {
            text = (try? String(contentsOf: latest, encoding: .utf8)) ?? ""
            draftURL = latest
            originalText = (try? String(contentsOf: drafts.appendingPathComponent("Originals").appendingPathComponent(latest.lastPathComponent), encoding: .utf8)) ?? ""
        }
    }
    func showMessage(_ message: String) { self.message = message }
    func setCleanupEnabled(_ enabled: Bool) {
        guard !isActive else { return }
        cleanupEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "dictationCleanupEnabled")
    }
    func skipCleanup() {
        guard isCleaning else { return }
        cleanupSkipped = true; cleanupWorker?.cancel()
    }
    func selectEngine(_ choice: DictationEngineChoice) {
        guard !isActive else { return }
        selectedEngine = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "dictationEngine")
        message = nil
    }
    var progressLabel: String {
        if lastUsedEngine == .apple { return "Apple Dictation · Live text may revise as you speak · On-device only" }
        return lastPhraseDelay.map { String(format: "Whisper Base · Last phrase processed in %.1f seconds", $0) }
            ?? "Whisper Base · Text appears after a short pause"
    }

    func start(target: DictationTarget? = nil, continuing: Bool = false) async {
        guard !isActive else { return }
        isStarting = true; message = nil; lastPhraseDelay = nil
        originalText = ""; cleanupSummary = nil; cleanupAllowed = false; cleanupSkipped = false
        continuationPrefix = continuing ? text : ""
        if !continuing { draftURL = nil; self.target = target; text = "" }
        speechActivity.reset()
        lastUsedEngine = selectedEngine
        targetName = self.target?.name ?? "This dictation window"
        let token = UUID(); generation = token
        do {
            let microphone = await AVCaptureDevice.requestAccess(for: .audio)
            guard generation == token, !isStopping else { return }
            guard microphone else { throw AppError.message("Enable NoteTakerAI microphone access in System Settings → Privacy & Security → Microphone.") }
            try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
            transcript = DictationTranscript()
            if draftURL == nil { draftURL = drafts.appendingPathComponent(UUID().uuidString + ".txt") }
            cleanupAllowed = true
            if selectedEngine == .apple {
                let apple = AppleDictationSession(result: { [weak self] text in
                    guard let self, self.generation == token, self.isActive else { return }
                    self.deliverText(text)
                }, failure: { [weak self] message in
                    guard let self, self.generation == token, self.isActive else { return }
                    self.fail(message)
                })
                self.apple = apple
                try await apple.start()
                guard generation == token, !isStopping else { apple.cancel(); return }
                let input = engine.inputNode, format = engine.inputNode.outputFormat(forBus: 0)
                guard format.sampleRate > 0 && format.channelCount > 0 else { throw AppError.message("No microphone input is available.") }
                let router = apple.router
                let activity = speechActivity
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                    activity.observe(buffer); router.append(buffer)
                }
                tapInstalled = true
                engine.prepare(); try engine.start()
                isDictating = true; isStarting = false
                return
            }
            let worker = WhisperDictationWorker(log: drafts.appendingPathComponent("whisper-dictation.log"))
            self.worker = worker
            try await worker.start { [weak self] event in
                await self?.receive(event, token: token)
            }
            guard generation == token, !isStopping else { worker.cancel(); return }
            let input = engine.inputNode, format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 && format.channelCount > 0 else { throw AppError.message("No microphone input is available.") }
            let relay = try DictationMicrophoneRelay(format: format, worker: worker) { [weak self] message in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.fail(message)
                }
            }
            self.relay = relay
            let activity = speechActivity
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                activity.observe(buffer); relay.append(buffer)
            }
            tapInstalled = true
            engine.prepare(); try engine.start()
            isDictating = true; isStarting = false
        } catch {
            if generation == token, !isStopping { fail(error.localizedDescription) }
        }
    }

    private func receive(_ event: WhisperDictationEvent, token: UUID) {
        guard generation == token, isActive else { return }
        switch event.type {
        case "result":
            let phrase = (event.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty else { return }
            transcript.update(phrase, final: true)
            lastPhraseDelay = event.delivery_ms.map { $0 / 1000 }
            deliverText(transcript.text)
        case "overload":
            message = event.message
            Task { await stop() }
        case "error": fail(event.message ?? "The local Whisper dictation engine stopped.")
        case "exited":
            if !isStopping, !isStarting { fail("Whisper stopped unexpectedly. \(text.isEmpty ? "No text was captured." : "Your received text was kept.")") }
        default: break
        }
    }

    private func deliverText(_ latest: String) {
        guard !latest.isEmpty else { return }
        let combined = DictationContinuation.combine(continuationPrefix, with: latest)
        guard combined != text else { return }
        text = combined; scheduleSave()
        do { try target?.update(text) }
        catch { target = nil; fail(error.localizedDescription) }
    }

    func stop(cleanup: Bool = true) async {
        if !cleanup { cleanupAllowed = false; skipCleanup() }
        if let stopTask { await stopTask.value; return }
        guard isActive else { return }
        isStopping = true; isStarting = false
        stopMicrophone()
        if let apple {
            let stopping = Task { @MainActor in
                await apple.finish()
                apple.cancel()
                await self.cleanUpIfEnabled()
                self.finish(); self.stopTask = nil
            }
            stopTask = stopping
            await stopping.value
            return
        }
        let worker = self.worker
        if let relay { relay.finish() } else { worker?.cancel() }
        let stopping = Task { @MainActor in
            let timeout = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 45_000_000_000) }
                catch { return }
                self.message = "Whisper took too long to finish. Received text was kept."
                worker?.cancel()
            }
            await worker?.wait()
            timeout.cancel()
            await self.cleanUpIfEnabled()
            self.finish()
            self.stopTask = nil
        }
        stopTask = stopping
        await stopping.value
    }

    private func cleanUpIfEnabled() async {
        guard cleanupEnabled, cleanupAllowed, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        save()
        let raw = text, token = generation
        do {
            guard let draftURL else { return }
            let originals = drafts.appendingPathComponent("Originals", isDirectory: true)
            try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
            try raw.write(to: originals.appendingPathComponent(draftURL.lastPathComponent), atomically: true, encoding: .utf8)
            originalText = raw
            let worker = DictationCleanupWorker(); cleanupWorker = worker; isCleaning = true
            let started = Date()
            defer { cleanupWorker = nil; isCleaning = false }
            let cleaned = try await worker.run(raw)
            guard generation == token, cleanupAllowed, !cleanupSkipped else { return }
            text = cleaned; save()
            cleanupSummary = String(format: "Cleaned locally in %.1f seconds · Original draft kept", Date().timeIntervalSince(started))
            do { try target?.update(cleaned) }
            catch { detachDestination(); message = "Cleanup is saved in NoteTakerAI. The destination could not be updated: \(error.localizedDescription)" }
        } catch is CancellationError {
            message = cleanupSkipped ? "Cleanup skipped. Original text kept." : "Cleanup took too long. Original text kept."
        } catch {
            message = "Cleanup unavailable: \(error.localizedDescription)"
        }
    }

    private func stopMicrophone() {
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        speechActivity.reset()
    }
    private func fail(_ message: String) {
        self.message = message
        cleanupAllowed = false; cleanupWorker?.cancel()
        generation = UUID()
        stopMicrophone(); relay?.cancel(); worker?.cancel(); apple?.cancel(); save()
        guard stopTask == nil else { return }
        isStopping = true; isStarting = false
        let worker = self.worker
        stopTask = Task { @MainActor in
            await worker?.wait()
            self.finish(); self.stopTask = nil
        }
    }
    private func finish() {
        generation = UUID()
        stopMicrophone(); relay?.cancel(); relay = nil
        worker?.cancel(); worker = nil
        apple?.cancel(); apple = nil
        cleanupWorker?.cancel(); cleanupWorker = nil; isCleaning = false
        save()
        isStarting = false; isDictating = false; isStopping = false
    }
    private func scheduleSave() {
        // Throttle instead of postponing indefinitely during continuous speech.
        guard pendingSave == nil else { return }
        let item = DispatchWorkItem { [weak self] in self?.save() }
        pendingSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }
    private func save() {
        pendingSave?.cancel(); pendingSave = nil
        guard !text.isEmpty, let draftURL else { return }
        do {
            try text.write(to: draftURL, atomically: true, encoding: .utf8)
            UserDefaults.standard.set(lastUsedEngine.rawValue, forKey: "lastDictationEngine")
        }
        catch { message = "Could not save the recovery draft: \(error.localizedDescription)" }
    }
    func copyText() {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    func copyOriginal() {
        guard !originalText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(originalText, forType: .string)
    }
    func detachDestination() { target = nil; targetName = "This dictation window" }
    func updateDraft(_ value: String) {
        guard !isActive else { return }
        text = value
        do { try target?.update(value) }
        catch { detachDestination(); message = "Draft edited here. The external field changed, so further dictation will stay in this window." }
        if draftURL == nil { draftURL = drafts.appendingPathComponent(UUID().uuidString + ".txt") }
        try? FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        save()
    }
}
