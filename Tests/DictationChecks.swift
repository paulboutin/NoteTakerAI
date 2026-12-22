import Foundation

func checkDictationText() throws {
    try require(DictationContinuation.combine("Earlier corrected words.", with: "New phrase.") == "Earlier corrected words. New phrase.", "Continue appends without replacing the existing document")
    try require(DictationContinuation.combine("Earlier\n", with: "More") == "Earlier\nMore", "Continuation retains existing paragraph formatting")
    try require(DictationContinuation.combine("", with: "Fresh") == "Fresh", "New dictation has no previous document text")
    try require(DictationContinuation.combine("Keep", with: "") == "Keep", "Empty callbacks never erase an existing dictation")
    var speech = DictationTranscript()
    speech.update("I scream", final: false)
    speech.update("Ice cream", final: false)
    try require(speech.text == "Ice cream", "Partial recognition replaces its previous hypothesis")
    speech.update("Ice cream.", final: true)
    speech.update("Another", final: false)
    speech.update("Another sentence.", final: true)
    try require(speech.text == "Ice cream. Another sentence.", "Final utterances survive recognition restarts without duplication")
    speech.update("Last reply", final: false)
    speech.update("", final: true)
    try require(speech.text == "Ice cream. Another sentence. Last reply", "Empty final callbacks keep the last useful partial words")
    speech.update("Next reply.", final: true)
    try require(speech.text.hasSuffix("Last reply Next reply."), "Recognition restart after an empty final does not repeat words")
    try checkApplePauseResume()
    var insertion = try DictationInsertion(text: "Hello 🌎 old ending", selection: NSRange(location: 9, length: 3))
    try require(insertion.composed(for: "new") == "Hello 🌎 new ending", "UTF-16 selection and original suffix survive")
    insertion.accept("new")
    try require(insertion.expected == "Hello 🌎 new ending" && insertion.replacementRange == NSRange(location: 9, length: 3), "Only dictated span is replaced")
    insertion.accept("a longer phrase")
    try require(insertion.expected == "Hello 🌎 a longer phrase ending" && insertion.replacementRange.length == 15, "Partial revisions can grow and shrink")
    insertion.accept("short")
    try require(insertion.expected == "Hello 🌎 short ending", "Shorter revisions remove superseded words")
    let between = try DictationInsertion(text: "BeforeAfter", selection: NSRange(location: 6, length: 0))
    try require(between.composed(for: "new words") == "Before new words After", "Insertion preserves neighboring words with spaces")
    try require(between.composed(for: "123") == "Before 123 After", "Spoken numbers do not join neighboring words")
    let blank = try DictationInsertion(text: "", selection: NSRange(location: 0, length: 0))
    try require(blank.composed(for: "Hello.") == "Hello.", "Empty editor receives plain dictated text")
    do {
        _ = try DictationInsertion(text: "short", selection: NSRange(location: 4, length: 5))
        throw AppError.message("CHECK FAILED: invalid range accepted")
    } catch let error as AppError {
        try require(!error.localizedDescription.contains("CHECK FAILED"), "Invalid selections fail before editing")
    }
    print("PASS: dictation revisions, utterance rollover, Unicode selections, insertion boundaries")
}

private func checkApplePauseResume() throws {
    var speech = AppleDictationTranscript()
    var insertion = try DictationInsertion(text: "Notes: [replace] End.", selection: NSRange(location: 7, length: 9))
    let first = speech.beginTask()
    _ = speech.accept("First thought", task: first, final: false, speechDuration: nil)
    // Local recognition ends an utterance without isFinal. This was the
    // user-reported sequence that let the next hypothesis overwrite it.
    let checkpoint = speech.accept("First thought.", task: first, final: false, speechDuration: 1.8)!
    try require(checkpoint.utteranceEnded, "Apple metadata commits an utterance even when isFinal is false")
    insertion.accept(checkpoint.text)
    try require(insertion.expected == "Notes: First thought. End.", "First phrase reaches the selected span")
    try require(speech.accept("First thought.", task: first, final: true, speechDuration: 1.8) == nil,
                "Repeated endpoint callbacks cannot commit a phrase twice")
    let second = speech.beginTask()
    try require(speech.accept("Old delayed words", task: first, final: false, speechDuration: nil) == nil,
                "Late callbacks from the previous utterance are ignored")
    _ = speech.accept("Second fought", task: second, final: false, speechDuration: nil)
    let revised = speech.accept("Second thought", task: second, final: false, speechDuration: nil)!
    insertion.accept(revised.text)
    try require(insertion.expected == "Notes: First thought. Second thought End.",
                "Resuming appends a new phrase; revisions keep the first phrase and surrounding text")
    let end = speech.accept("Second thought.", task: second, final: false, speechDuration: 1.4)!
    insertion.accept(end.text)
    try require(insertion.expected == "Notes: First thought. Second thought. End.", "Both utterances survive a pause without stopping dictation")
    let third = speech.beginTask()
    _ = speech.accept("Second thought.", task: third, final: true, speechDuration: nil)
    try require(speech.text == "First thought. Second thought. Second thought.", "Intentionally repeated speech remains distinct from duplicate callbacks")
    let fourth = speech.beginTask()
    _ = speech.accept("Last words", task: fourth, final: false, speechDuration: nil)
    _ = speech.accept("", task: fourth, final: true, speechDuration: nil)
    try require(speech.text.hasSuffix("Last words"), "Stop retains a final partial when Apple's final result is empty")
    let fifth = speech.beginTask()
    let ordinary = speech.accept("Still speaking", task: fifth, final: false, speechDuration: 0)!
    try require(!ordinary.utteranceEnded, "Zero-duration metadata does not split a live utterance")
    _ = speech.invalidate()
    try require(speech.accept("Discarded late callback", task: fifth, final: true, speechDuration: 1) == nil,
                "Stopped sessions cannot deliver stale results")
    print("PASS: Apple pause/resume without isFinal, stable earlier text, partial corrections, duplicate/stale callbacks, repeated phrases, Stop flush")
}
