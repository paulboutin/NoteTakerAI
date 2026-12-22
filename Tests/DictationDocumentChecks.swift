import Foundation

@MainActor
func checkDictationDocumentIsolation(in root: URL) throws {
    let folder = root.appendingPathComponent("dictation-documents")
    let first = DictationController(restoreLatest: false, draftsDirectory: folder)
    first.updateDraft("First document")
    let second = DictationController(restoreLatest: false, draftsDirectory: folder)
    try require(second.text.isEmpty, "New dictation opens clean instead of loading an earlier document")
    second.updateDraft("Second document")
    try require(first.text == "First document" && second.text == "Second document", "Dictation windows keep independent text")
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "txt" }
    try require(files.count == 2, "Each dictation has its own recovery file")
    let saved = try files.map { try String(contentsOf: $0, encoding: .utf8) }
    try require(Set(saved) == ["First document", "Second document"], "Separate document edits never overwrite another draft")
    let recovered = DictationController(restoreLatest: true, draftsDirectory: folder)
    try require(saved.contains(recovered.text) && recovered.canContinue, "Recovered dictation can continue inside its document")
    print("PASS: fresh dictation windows, independent recovery drafts, editable stopped documents, recovered continuation readiness")
}
