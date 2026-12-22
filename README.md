# NoteTakerAI

A native macOS proof of concept for recording conversations and turning them into text locally. Target: this Intel MacBook Air, macOS 15+, English. No account, API key, subscription, or cloud transcription. Setup downloads the free engine and model once; recording and transcription then work offline.

## Run

```sh
bash scripts/run.sh
```

The app bundle is `.build/NoteTakerAI.app`. It stays ready in the menu bar when you close the window. Closing the window does **not** stop an active recording; the menu bar waveform turns orange with a pulsing red corner dot while recording. Quit stops recording safely and saves the audio. No automatic launch at login is configured.

The menu bar stays icon-only at a fixed width. Idle, stopped, and error states use the normal system icon color. Recording uses an orange waveform with a pulsing red corner dot. Dictation blinks orange on microphone voice activity and returns to the default color during quiet pauses. This feedback is independent of recognition delay and can also respond to background noise. Hover for a status tooltip or open the menu for controls and errors. Animation runs only during capture.

The Dock/Finder icon uses the menu bar's waveform on a contrasting blue-to-indigo background. The bundled icon is `Assets/AppIcon.icns`; regenerate its sizes and preview with `bash scripts/generate-icon.sh`.

Rename a conversation by clicking its title above the transcript; the change saves automatically. Rename the current project with the pencil beside the project selector. Renaming keeps its identity, recordings, and remembered voices. **Default Project** is only a starter name: renaming it does not create an empty replacement. A starter is created only when no projects exist. New recordings belong to the currently selected project.

The reading view and text exports join consecutive speech from the same person into one paragraph, with one timestamp at the start. A speaker change or a pause of at least five seconds starts a new block. Recognizer/processing boundaries and short pauses do not create extra paragraphs. Original segment and word timings remain stored; **Edit transcript** shows the finer passages for precise corrections. Older recordings without word timing can only detect pauses exposed by their segment timestamps.

1. Select a local **Project** in the sidebar, or create one with the folder-plus button. Existing recordings are in **Default Project**. Each project owns its own recordings and remembered speakers. Choose **Microphone** for speakerphone or a call playing on another nearby device. This uses the default input from macOS Sound settings. The other side must be audible to that microphone.
2. Choose **Microphone + Mac audio** for calls running on this Mac. Your mic and this Mac’s audio are saved as separate tracks. This captures audio through macOS, without joining or integrating with the meeting app. Other system audio, including notifications, can also be captured. Use headphones to avoid the remote voices being captured a second time through the mic.
3. Press **Record**, or use global **Control–Shift–R** to start/stop recording from any app without bringing the recorder forward. **⌘⇧R** opens the recording window while the library is active. Allow microphone access when macOS asks. Mac audio mode also needs macOS screen/system audio recording permission. No screen images or video are saved. If macOS asks to restart after granting permission, relaunch the app.
4. Press **Stop recording**. Audio is already saved locally. Set the known speaker count (two by default, or estimate automatically), then press **Transcribe**. It creates the text and automatically assigns voices in two sequential local steps. No model runs during recording.
5. Known project voices receive their names automatically; other voices receive generic labels. Enter a name above the transcript to rename that voice throughout the recording and remember its voice sample in this project. **Use project speaker** links a detected voice to an existing person. Changing a linked name updates other recordings using that project speaker too. Learning a project voice also checks saved embeddings in earlier unnamed recordings, so those can pick up the name without reprocessing their audio. Existing manual person links are preserved.
6. The normal view shows names and readable text. Choose **Edit transcript** to correct wording or an individual speaker assignment; those dropdowns are correction tools. **Manage speakers… → Add missing person** adds a label when someone is missing. An older transcript with no automatic assignments has a prominent **Identify voices** action. Refreshing voices preserves names, corrected text, and manually corrected passage labels. Edits save automatically.
7. **Export text…** saves a `.txt` file with current corrections and names. **Save recording…** copies the complete session folder, including original audio and transcript data, to your chosen location. Exporting does not remove the local original.
8. The track buttons play the original audio inside NoteTakerAI. **Show files** opens the session folder. **Delete** removes the local audio and transcript after confirmation.

## Recording and dictation windows

The **Recordings** library contains your projects, saved conversations, and transcript review. It has no dictation engine picker, dictation draft, or dictation start/stop controls. **New recording** opens a clean Recording window with its own source picker, timer, and Start/Stop controls. Global Control–Shift–R starts a fresh recording and opens that window immediately; press it again to stop. Closing a recording window keeps an active recording running in the background, as shown by the menu icon.

**New dictation window** (Command–N while NoteTakerAI is active) opens a blank document. **Start dictation** writes into that document; **Continue dictation** adds to its existing text. Each window owns its own draft and can be found in the Window menu. Stopped text is editable. New documents never load text from another window. Global Control–Shift–D from another app starts a fresh dictation document pinned to that app’s selected field; Stop keeps the document and Continue inside that window retains the original destination. If the external field is changed or unavailable, the app preserves those edits and the draft. Recovered documents continue locally and can be copied into another app. Closing a dictation window stops capture, skips cleanup, and retains the recovery draft. Only one recording or dictation capture can run at once.

**Manage speakers…** is visible in both conversation view and transcript review. It lists each label with explicit **Merge…** and **Remove…** buttons. Merge chooses another label for the same person. Remove lets you choose a replacement or leave its passages **Unassigned**; words/audio and other conversations are retained. **Undo speaker change** reverses the latest operation. Adding a missing person creates a label, while the expected speaker count separately guides the next detection run. No speaker detection was rerun automatically for this UX update.

## Open or share the current transcript

**Open transcript** opens a `.txt` copy of the current transcript in your default text editor. **Copy transcript** copies the same current wording, speaker names, and timestamps so you can paste it into an email or document. Both are available while reviewing in the editor and in the normal conversation view. **Export text…** saves a copy to a location you choose.

You can share the current edits before finishing review. Opened copies are stored under the conversation’s `Transcript copies/` folder; each Open creates a new copy. Edits in an external text editor do not sync back into NoteTakerAI, and later app edits do not overwrite those copies. Open again or Copy again to use the latest app corrections. Nothing sends an email automatically.

## Review a long conversation

**Edit transcript** opens a dedicated review pane that uses the available window height for editable text. The recorder and last-dictation cards are hidden while reviewing. Text fields grow with their contents, and **Done editing** returns to the reading view. Edits continue to save automatically.

Each passage has a **Play start–end** control. It seeks to the passage’s original audio source and stops at its end timestamp. The bottom player provides pause/resume, Stop, and seeking within that section. The reading view has the same section playback, and the track buttons play the whole track in-app. Playback streams local audio through AVPlayer, respects each track’s capture offset, and stops when changing conversations, starting capture/processing, sleeping, or quitting. Zero-duration recognizer fragments in the editor use the next timestamp so they can still be auditioned.

If a section contains two people, choose **Split section…** on that row. Select the first word spoken by the second person, choose **Second part’s speaker**, and review the two previews. Saved word timings supply the boundary when available; otherwise the suggested time is approximate. Use **Split time** and the two Play controls to check the cut. **Split and assign** creates two independently editable sections with their own speakers and playback ranges. No audio is changed and no voice model is retrained. **Undo last split** is available until the next section edit, speaker merge, refresh, or conversation change; the original transcript backup is retained.

Expand **Speakers and names** to rename or link voices, set the expected speaker count, or refresh voice detection. The count guides the next detection pass; changing it alone does not relabel existing text. **Refresh voices** preserves text and explicitly corrected speaker assignments. If one person has two labels, open **Manage speakers…**, choose **Merge…** on the duplicate, select the other label, and choose **Merge speakers**. This reassigns the label throughout this conversation without rerunning AI. Only merge when both labels are the same person. **Remove…** can remove an unused label or move a used label’s sections to another speaker or Unassigned. **Undo speaker change** restores the labels while keeping newer wording edits; undo is available during this review until switching conversations, refreshing voices, or making another individual speaker correction. Merging never retrains a project voice or changes other recordings.

## Dictate into another app

Click the destination text field, then press **Control–Shift–D**, or choose **Dictate** from the waveform menu bar. Press the shortcut again or choose **Stop dictation** to finish. Dictation leaves text as an **unsent draft**; it never presses Enter or Send. A send-on-stop option is deferred.

Both engines need **Accessibility** permission for NoteTakerAI in System Settings → Privacy & Security, plus microphone access. Accessibility lets this app change the selected text field in another app. After granting it, return to the intended field and start again. Apple mode additionally needs Speech Recognition permission and may require Dictation enabled in System Settings → Keyboard; Siri itself does not need to be enabled. Whisper Base has no dependency on those Apple speech settings.

Choose **Whisper Base** or **Apple Dictation (on-device)** using the Dictation engine picker in the app, or the menu bar submenu. The choice is remembered and can change only while idle. Both modes use Control–Shift–D, the same microphone, the same pinned destination, and unsent draft recovery. The initial default is Whisper Base; recorded conversation transcription always uses Base.

Whisper mode uses the same **Whisper base.en Q5_1** model as conversation transcription. A native helper loads the model once when dictation starts, runs one low-priority CPU inference thread with GPU disabled, and exits on Stop. No server, account, API key, or AI fee is involved. No speech model runs while the app is sitting ready.

In Whisper mode, text arrives phrase by phrase. A 600 ms pause usually triggers transcription; after five seconds of speech, a 160 ms gap can trigger it sooner. Continuous speech is split at eight seconds to keep audio memory and latency bounded. This first pass uses an energy threshold rather than a separate voice detection model, so very quiet speech may be missed and background noise may trigger processing. Forced boundaries can cut words, and short phrases can lose context. Speak a phrase, pause briefly, and compare responsiveness and accuracy before relying on this for long dictation.

For lower latency, the helper uses a shorter encoder context sized to each phrase with at least two seconds of spare context. Conversation transcription keeps its existing full context settings. The underlying model is Base in both modes; phrase segmentation and decoding context can affect their accuracy. The app shows the last phrase's processing/queue delay, which excludes the pause used to detect the phrase end. Apple mode instead streams partial results, replacing its earlier hypothesis as recognition changes words or punctuation. Completed utterances are committed before a new native task starts, so pausing and resuming appends speech instead of replacing earlier words. Only the current utterance is revised; duplicate or delayed callbacks from previous tasks are ignored. The microphone stays running between utterances. Stop allows up to three seconds for a final result. Its delay is not directly equivalent to Whisper’s phrase processing measurement; compare perceived responsiveness and wording with the same spoken sentence.

Apple mode checks `supportsOnDeviceRecognition` and sets `requiresOnDeviceRecognition = true` for every request. It refuses unsupported local recognition and never changes to server recognition or another engine automatically. This reuses Apple’s speech recognizer, while NoteTakerAI still manages the microphone, start/stop, background text delivery, and drafts. Apple’s “No speech detected” timeout automatically rearms recognition, preserving earlier words, the microphone, and the original destination. Repeated immediate timeouts back off up to two seconds to avoid busy retries; resumed speech is copied into a bounded five-second/4 MB buffer during that delay. Stop drains pending audio and cancels scheduled retries. If the retry buffer fills, dictation stops with an error and retains received text. If macOS says “Siri and Dictation are disabled,” enable Keyboard → Dictation before trying Apple mode again; approving the app’s microphone and Speech Recognition prompts alone does not enable that system service. Missing local language assets or other native service errors are surfaced, and Whisper remains available.

Optional dictation cleanup is in **NoteTakerAI → Settings…** (Command–comma). Enable **Clean up dictation after stopping** to fix grammar, spelling, punctuation, and paragraph breaks and remove filler words and accidental repetition. It works with either recognition engine. Live text still arrives normally; after Stop, a local AI pass replaces only this run’s dictated span in the original field. It never sends the message. If that field was edited in the meantime, the app preserves those edits and keeps the cleaned draft in NoteTakerAI for copying instead.

Cleanup uses [Qwen2.5-0.5B-Instruct Q4_K_M](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF), an Apache-2.0 model, with a pinned [llama.cpp](https://github.com/ggml-org/llama.cpp/tree/ec7f3ac9ab33e46b136eb5ab6a76c4d81f57c7f1) CPU helper. The model download is approximately 491 MB. There is no account, AI fee, or network request during cleanup. It loads only after Stop, uses one low-priority CPU thread with GPU/BLAS/OpenMP disabled, and exits to release its model memory. **Skip cleanup** or Control–Shift–D cancels the pass. Sleep and Quit skip cleanup. Very long input (over 12 KB), stalled processing (90-second limit), engine errors, or obvious output drift keep the original text. Processing uses bounded chunks and rejects incomplete output or altered numeric/negation counts; these checks do not guarantee that every edit preserves meaning. Review the result before sending, especially names and technical terms.

The primary recovery draft contains the cleaned version only after a successful pass. The original is kept separately in `DictationDrafts/Originals/` under the same filename, and **Copy original** restores it to the clipboard. Cleanup is off by default on a fresh installation; its setting persists. `bash scripts/check.sh --cleanup` runs real local-model checks as well as failure, cancellation, chunking, and output-validation checks.

The destination app and exact text field are captured once at the start. Completed Whisper phrases extend the dictated span; Apple partials revise that span. Both retain the original surrounding text. Switching to another app does not redirect dictation. No synthetic typing, clipboard pasting, automatic app activation, or meeting-app integration is used to insert text. **Copy text** is an explicit recovery action that uses the clipboard.

Compatibility depends on the destination exposing writable macOS Accessibility text attributes. Password fields and unsupported editors are rejected. If the original field disappears, the app closes, or its text changes outside dictation, capture stops and the dictated text is retained. The app will not fall back to typing into whichever window happens to be active. Some rich text or browser editors may reject background changes; test your intended editor before relying on it. Text formatting may change in editors that require replacing the whole field value.

Dictation is separate from project recordings: it streams microphone audio to the local recognizer without saving audio or assigning speakers. Recovery `.txt` drafts are saved in `~/Library/Application Support/NoteTakerAI/DictationDrafts/`; **Show drafts** opens that folder. Each run has its own file, and **Copy last dictation** remains available after restart. The drafts stay until you remove their files. Recording and conversation processing are disabled during dictation. Stop closes the microphone immediately and drains captured speech, including a final phrase without a following pause. Sleep and Quit use the same finishing path. If inference falls behind, the app stops the microphone and finishes queued speech rather than growing an unlimited backlog. The helper has at most roughly 32 seconds of queued phrase audio plus the current phrase and inference; microphone conversion queues at most two seconds of raw input. A 45-second stop watchdog cancels a stuck helper and keeps text already received. Temporary PCM lives in memory, not in saved audio files. `whisper-dictation.log` in the drafts folder contains engine diagnostics.

## Storage and resource behavior

Recordings live in:

```text
~/Library/Application Support/NoteTakerAI/Sessions/<session UUID>/
    session.json               metadata, timed words, speaker turns/names, corrected passages and original transcript
    microphone.caf             16 kHz mono PCM microphone recording
    computer.caf               optional, separately captured Mac audio
    transcript.txt             current transcript, including your edits
    partial-transcript.json    completed sections from the most recent transcription attempt
    transcription.log          diagnostic output for the most recent section
    speakers.log               speaker-model diagnostics for the most recent section
```

Audio stays on disk until you explicitly delete the conversation. Saving/exporting keeps both copies. Files are not uploaded by the app. Storage is not encrypted by this app; normal macOS file permissions and any FileVault configuration apply.

Local project files live in `~/Library/Application Support/NoteTakerAI/Projects/<project UUID>.json`. They contain project names and named speaker voice embeddings, not raw speaker enrollment audio. Session manifests contain project membership, detected voice embeddings, aliases to project speakers, and manual corrections. This is local storage only; no cloud/device sync is implemented. A recording export includes that recording's data, not the complete project library.

- Idle: no audio capture, model process, polling loop, or recording timer.
- Dictating with Whisper: the bundled Base helper runs only while dictating/finishing, one CPU thread, GPU off, bounded audio queues. Apple mode runs the native on-device recognizer instead; its internal CPU/GPU scheduling is controlled by macOS. Both release the active recognition session on stop and do not save audio. Resource usage during a real call still needs measurement.
- Recording: streams audio to disk; no speech model is running. A timer updates the recording duration once per second; the small menu bar dot animates only during capture. There is no fixed session-length cutoff. Sleep stops recording and keeps the audio captured so far.
- Transcribing: one low-priority CPU inference thread, GPU disabled. Two-minute sections keep audio working memory independent of meeting length. Sources are processed sequentially. Recording is disabled until processing finishes or you cancel it.
- Identifying speakers: a separate one-thread, CPU-only process using two-minute audio sections. Voice embeddings link speaker numbers across sections and compare with this project's learned voices. Naming or explicitly linking a voice enrolls it in the project's speaker list. Automatic guesses do not train project profiles on themselves. Uncertain or unmatched voices keep generic labels. The speech and speaker engines never run concurrently. The speaker helper rejects audio sections longer than 125 seconds.
- One 16-bit mono microphone track is about **115 MB/hour**. Mac audio may be stored as 32-bit float, about **230 MB/hour**. Two-track recording can therefore use roughly **345 MB/hour**. Exports need additional disk space.
- An interrupted operation is marked for review at next launch. Existing audio is retained; playback should be checked after crashes or forced shutdown. Disk-full errors are surfaced; previously written data is retained where possible.

## What the POC does and does not do

Implemented: local projects and remembered project speakers, local microphone capture, optional Mac audio capture, persistent session library, recording timer, local English transcription with Whisper Base, word timing, automatic voice assignment after transcription, shared names, manual text and speaker corrections, text/recording export, explicit deletion, cancellation, and interruption recovery notices.

**Microphone** and **Mac audio** identify audio sources. **Speaker 1**, **Speaker 2**, etc. identify estimated voices; you supply names. Detection and remembered-voice recognition can make mistakes, especially on overlapping speech, short replies, speakerphone noise, changed microphones, and section boundaries. Correct a voice's project association or an individual passage in edit mode. Recognition is limited to the selected project and is a convenience for reviewing conversations, not authentication. Dictate provides live text insertion into compatible Mac editors. There is no live meeting captioning, performance coaching, iPhone app, or project sync yet.

Whisper **base.en Q5_1** is the default; model selection is not exposed yet. Expect errors on names, accents, background noise, overlapping voices, and poor speakerphone audio. Whisper may omit fillers and repetitions or generate text from noise; this POC is not a guaranteed verbatim record. Two-minute boundaries may split words or context. Review important passages against the audio.

New transcriptions retain approximate word times, so passages can split at detected speaker changes. Earlier transcripts without word times get passage-level labels; transcribe again for finer boundaries. Editing words invalidates that passage’s old word timing, so a later speaker pass preserves the corrected wording and labels the whole passage. Existing manual labels anchor the identity mapping when detection is refreshed. Running transcription again intentionally replaces wording after confirmation, while names are matched to the new detection using prior voice associations and corrected labels.

Previous full-text edits from v0.1 are migrated into editable passages. The exact prior text is retained in `legacyEditedTextBackup`, and original timed passages in `originalTranscript` inside `session.json`. Unstructured custom text remains one passage. Existing exports are not changed.

CPU and memory settings reduce contention; they do not guarantee call performance on this two-core, 8 GB Mac. Live transcription and speaker processing should be benchmarked separately before enabling either during calls. Keep the Mac awake during a recording; the app does not override sleep or record while the lid is closed.

## Development

Requires Apple Command Line Tools (`xcrun swiftc`, Clang), Git, Python 3, and initial network access. No Xcode project, Homebrew, Electron, Python service, or web server is required at runtime.

```sh
bash scripts/setup-engine.sh  # pinned whisper.cpp, local CMake if needed, verified model
bash scripts/setup-speakers.sh # pinned sherpa runtime + verified local speaker models
bash scripts/build.sh         # compile Swift, bundle local engine/model, ad-hoc sign
bash scripts/check.sh         # persistence, speaker review, native CAF section playback, dictation regressions
bash scripts/check.sh --integration  # real engine, multiple chunks, cancellation, 2-hour silent file
bash scripts/check.sh --sample # Base + speaker detection on a project sample; originals are unchanged
bash scripts/check.sh --dictation # actual helper, 48 kHz stereo conversion, Stop flush, cancellation
python3 scripts/benchmark-dictation.py # paced speech replay, phrase timing and helper peak memory
```

`scripts/build.sh /absolute/path/to/staging/NoteTakerAI.app` builds separately without registering the staging copy. The script refuses to replace a running target bundle. Quit the installed app before replacing it with a verified candidate, then refresh its Accessibility approval if the signature changed.

The app bundle is signed locally for development, not notarized or distributed. Engine builds target the build machine’s CPU. Rebuild the engine on another Mac rather than assuming the Intel binary works on all hardware. Rebuilding the ad-hoc app may require granting microphone/audio or Accessibility permission again. Finish the build before granting access. An enabled Accessibility switch can still refer to an earlier build's signature; toggling or restarting may not repair it. If macOS logs confirm a code requirement mismatch, quit NoteTakerAI, run `tccutil reset Accessibility local.paulboutin.NoteTakerAI`, reopen the app, choose Dictate, and enable its fresh Accessibility entry. This resets only this app's Accessibility approval. A stable development signing identity is needed to retain approval across changing builds.

The UI, session storage, capture, and transcription are separate source files. An iPhone version could reuse the session representation and engine strategy, but would need its own audio capture, permissions, lifecycle, and UI work; capturing another app’s call audio must be assessed separately for iOS.

Dependencies:

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp), MIT, pinned v1.9.5 / `d1be6fde11ac6e0407606b4e42fe72d34add8037`.
- [Whisper base.en Q5_1](https://huggingface.co/ggerganov/whisper.cpp), approximately 57 MB; SHA-256 verified by setup script.
- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) v2.0.1, Apache-2.0, with ONNX Runtime (MIT).
- [pyannote segmentation 3.0](https://k2-fsa.github.io/sherpa/onnx/speaker-diarization/models.html), INT8, MIT, approximately 1.5 MB.
- [WeSpeaker VoxCeleb ResNet34-LM](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM), CC BY 4.0, approximately 25 MB. Attribution/model card and license are bundled.
- Apple AppKit, SwiftUI, AVFoundation, CoreMedia, ScreenCaptureKit, Speech, Accessibility, and Carbon hotkeys.

Dependency licenses and the speaker-model attribution are included in the app’s Resources folder. No modifications are made to upstream engines; `Native/SpeakerDetector.cpp` is this app’s small process wrapper around the sherpa C API.
