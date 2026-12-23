import Foundation

func checkDictationCleanup(in temporary: URL) async throws {
    let text = "um can you uh send me the the notes i dont have them yet"
    let edited = "Can you send me the notes? I don't have them yet."
    try require(try DictationCleanupPolicy.validate(edited, original: text) == edited, "Cleanup permits grammar and filler removal")
    func rejects(_ candidate: String, original: String) throws {
        do { _ = try DictationCleanupPolicy.validate(candidate, original: original) }
        catch { return }
        throw AppError.message("CHECK FAILED: unsafe cleanup was accepted")
    }
    try rejects("", original: text)
    try rejects("The capital is Paris.", original: "what is the capital of france")
    try rejects("Meet at 4:30 with a budget of $250.", original: "meet at 3:30 with a budget of $250")
    try rejects("I want to cancel the meeting.", original: "i dont want to cancel the meeting")
    try rejects("Summary: finished.", original: String(repeating: text + " ", count: 10))
    let long = String(repeating: "Please send the revised timeline. ", count: 180)
    let chunks = try DictationCleanupPolicy.chunks(long)
    try require(chunks.count > 1 && chunks.allSatisfy { $0.utf8.count <= 1200 }, "Long cleanup input has bounded chunks")
    try require(chunks.joined(separator: " ") == long.trimmingCharacters(in: .whitespacesAndNewlines), "Chunking retains every word without cutting sentences")
    do {
        _ = try DictationCleanupPolicy.chunks(String(repeating: "x", count: 13000))
        throw AppError.message("CHECK FAILED: oversized input was accepted")
    } catch let error as AppError { try require(!error.localizedDescription.contains("CHECK FAILED"), "Oversized cleanup keeps original") }

    let resources = temporary.appendingPathComponent("cleanup-engine", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    try Data().write(to: resources.appendingPathComponent("qwen2.5-0.5b-instruct-q4_k_m.gguf"))
    let executable = resources.appendingPathComponent("dictation-cleanup")
    func helper(_ body: String) throws {
        try ("#!/bin/sh\n/bin/cat >/dev/null\n" + body).write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }
    let json = String(data: try JSONSerialization.data(withJSONObject: ["texts": [edited]]), encoding: .utf8)!
    try helper("/bin/cat <<'CLEANUP_RESULT'\n\(json)\nCLEANUP_RESULT\n")
    let worker = DictationCleanupWorker(resources: resources)
    let result = try await worker.run(text)
    try require(result == edited, "Cleanup worker applies a complete validated result")
    try helper("exit 1\n")
    do {
        _ = try await DictationCleanupWorker(resources: resources).run(text)
        throw AppError.message("CHECK FAILED: broken cleanup was accepted")
    } catch let error as AppError { try require(!error.localizedDescription.contains("CHECK FAILED"), "Engine failure keeps original") }
    try helper("exec /bin/sleep 30\n")
    let cancellable = DictationCleanupWorker(resources: resources)
    let pending = Task { try await cancellable.run(text) }
    try await Task.sleep(nanoseconds: 150_000_000)
    let stopped = Date(); cancellable.cancel()
    do { _ = try await pending.value; throw AppError.message("CHECK FAILED: cancelled cleanup returned a result") }
    catch is CancellationError {}
    try require(Date().timeIntervalSince(stopped) < 3, "Skip cancels cleanup promptly and releases the process")
    let beforeStart = DictationCleanupWorker(resources: resources); beforeStart.cancel()
    do { _ = try await beforeStart.run(text); throw AppError.message("CHECK FAILED: cancelled engine started") }
    catch is CancellationError {}
    print("PASS: local cleanup grammar/fillers, numeric/negation/drift guards, bounded complete chunks, engine failure, skip/cancel")
}

func checkRealDictationCleanup(project: URL, temporary: URL) async throws {
    let resources = temporary.appendingPathComponent("real-cleanup", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: resources.appendingPathComponent("dictation-cleanup"), withDestinationURL: project.appendingPathComponent(".build/cleanup-native/dictation-cleanup"))
    try FileManager.default.createSymbolicLink(at: resources.appendingPathComponent("qwen2.5-0.5b-instruct-q4_k_m.gguf"), withDestinationURL: project.appendingPathComponent("models/qwen2.5-0.5b-instruct-q4_k_m.gguf"))
    let samples = [
        "um can you uh send me the the notes i dont have them yet",
        "i dont want to cancel the meeting with Yossi Matias on november 20 at 3:30 pm please keep the budget at $250",
        "what is the capital of france"
    ]
    for sample in samples {
        let start = Date()
        let result = try await DictationCleanupMode.grammar.clean(sample, after: "", worker: DictationCleanupWorker(resources: resources))
        if sample == samples[0] { try require(!result.lowercased().contains("um ") && !result.contains("the the"), "Real model removes filler and accidental repetition") }
        if sample == samples[1] { try require(result.contains("Yossi Matias"), "Real model preserves dictated names") }
        if sample == samples[2] { try require(result.contains("?") && !result.contains("Paris"), "Real model edits questions without answering") }
        print("PASS: real cleanup (\(String(format: "%.1f", Date().timeIntervalSince(start)))s): \(result)")
    }
}
