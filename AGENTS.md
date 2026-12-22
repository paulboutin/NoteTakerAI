# Native app checks

- After quitting NoteTakerAI through computer use, do not request its accessibility tree, screenshot, or other window state. Sending another request to the stopped app can produce the macOS “The application is not open anymore” alert.
- Observe Finder or another live app after the quit action, and confirm process exit with `ps`. When reopening, obtain a fresh app binding after the new process starts.
- Do not replace a running app bundle during a build. Quit it cleanly first so its loaded executable and libraries are not modified underneath it.
- Finish builds before asking the user to grant Accessibility. Rebuilding this ad-hoc signed app can invalidate the previous grant. Check the in-app error before diagnosing dictation routing.
- An enabled Accessibility toggle can retain the previous build's code requirement even after toggling or restarting. If `tccd` logs show `Failed to match existing code requirement` for this bundle, quit the app, run `tccutil reset Accessibility local.paulboutin.NoteTakerAI`, reopen it, and request a fresh approval. Reset only this app's Accessibility permission; do not reset other apps or services. A 2026-11-13 repair confirmed that reset replaces the stale enabled entry with a new off entry.

# Apple dictation continuity

- The local Speech recognizer can end an utterance with positive `speechRecognitionMetadata.speechDuration` while `isFinal` remains false. Preserve `AppleDictationTranscript` boundary handling and task identities; waiting only for `isFinal` caused resumed speech to overwrite prior words. Run the pause/resume, duplicate-callback, and stale-task regression checks when changing this path.
- `kAFAssistantErrorDomain` 1110 is a normal no-speech timeout. Rearm local recognition without stopping the public dictation session. Keep bounded retry audio and Stop/cancel lifecycle regression checks when changing this path.

# Local dictation cleanup

- Cleanup is optional and runs after recognition finishes. Keep local-only inference, the original recovery draft, bounded input/output, process cancellation, and no automatic send.
- Apply cleanup through the original `DictationTarget.update` check. Never recapture a field or overwrite externally changed text while cleanup is running.
- Sleep/Quit skip cleanup. Control–Shift–D skips an active cleanup. Run `scripts/check.sh --cleanup` when changing the model/prompt or cleanup worker; keep Apple pause/silence lifecycle checks passing.
