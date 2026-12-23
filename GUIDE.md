# NoteTakerAI user guide

[Installation and downloads](README.md#install-on-mac) · [Meeting notes](#meeting-notes) · [Apple Watch](#apple-watch) · [Import](#import-audio-or-recordings) · [Audio settings](#audio-devices) · [Dictation](#dictate-into-another-app) · [Storage](#storage-and-resource-behavior) · [Troubleshooting](#troubleshooting)

## Your first recording

Install the [Mac app](README.md#install-on-mac) or [build from source](CONTRIBUTING.md#build-from-source). Open NoteTakerAI and choose **New Recording**. For a first test, record one sentence with the microphone, stop and choose **Transcribe**. Click a timestamp to compare the result with the audio.

NoteTakerAI stays ready in the menu bar when you close the window. Closing the window does **not** stop an active recording; the menu bar waveform turns orange with a pulsing red corner dot while recording. Quit stops recording safely and saves the audio. No automatic launch at login is configured.

The menu bar stays icon-only at a fixed width. Idle, stopped, and error states use the normal system icon color. Recording uses an orange waveform with a pulsing red corner dot. Dictation blinks orange on microphone voice activity and returns to the default color during quiet pauses. This feedback is independent of recognition delay and can also respond to background noise. Hover for a status tooltip or open the menu for controls and errors. Animation runs only during capture.

The Dock/Finder icon uses the menu bar's waveform on a contrasting blue-to-indigo background. The bundled icon is `Assets/AppIcon.icns`; regenerate its sizes and preview with `bash scripts/generate-icon.sh`.

Rename a conversation by clicking its title above the transcript; the change saves automatically. Choose **Rename Project…** from the project menu in the sidebar. Use the search field to filter this project by title, speaker name, or transcript text. Renaming keeps its identity, recordings, and remembered voices. **Default Project** is only a starter name: renaming it does not create an empty replacement. A starter is created only when no projects exist. New recordings belong to the currently selected project.

The reading view and text exports join consecutive speech from the same person into one paragraph, with one timestamp at the start. A speaker change or a pause of at least five seconds starts a new block. Recognizer/processing boundaries and short pauses do not create extra paragraphs. Original segment and word timings remain stored; **Edit** shows the finer passages for precise corrections. Older recordings without word timing can only detect pauses exposed by their segment timestamps.

1. Select a project in the sidebar or create one with the folder-plus button. Choose **New Recording** (⇧⌘R).
2. Check the **Microphone** menu. **System Default** shows the current macOS input. For an in-person conversation, leave **Include Mac Audio** off and choose **Start Recording**.
3. For a call on this Mac, turn on **Include Mac Audio** and choose **Record Both Tracks**. The microphone and the Mac’s audio are saved separately. Headphones help prevent echo. Other sounds, including notifications, can also be captured. Allow microphone access and, for Mac audio, screen/system audio recording access when prompted. No screen images or video are saved. Relaunch if macOS asks.
4. Press **Stop recording**. Audio is already saved locally. Leave **Expected Speakers** on **Detect Automatically** or specify the count, then choose **Transcribe**. The app first finds voices and pauses, then transcribes the audio and assigns the words to speakers. No model runs during recording.
5. Known project voices receive their names automatically; other voices receive generic labels. Choose **Speakers** in the toolbar and enter a name to rename that voice throughout the recording and remember its voice sample in this project. The **…** menu beside a name has **Use Project Speaker**, which links a detected voice to an existing person. Changing a linked name updates other recordings using that project speaker too. Learning a project voice also checks saved embeddings in earlier unnamed recordings, so those can pick up the name without reprocessing their audio. Existing manual person links are preserved.
6. The normal view shows names and readable text. Choose **Edit** to correct wording or an individual speaker assignment; those dropdowns are correction tools. **Speakers → Add Speaker** adds a label when someone is missing. An older transcript with no automatic assignments has a prominent **Identify voices** action. Refreshing voices preserves names, corrected text, and manually corrected passage labels. Edits save automatically.
7. In the **Share** toolbar menu, **Export Text…** saves a `.txt` file with current corrections and names. **Save recording…** copies the complete session folder, including original audio and transcript data, to your chosen location. Exporting does not remove the local original.
8. The track buttons play the original audio inside NoteTakerAI. Open the **More** menu and choose **Show in Finder** to open the session folder. **Delete Recording…** removes the local audio and transcript after confirmation.

## Meeting Notes

Open a transcribed recording and choose **Meeting Notes → Generate Meeting Notes**. This is optional and runs on the Mac using [Apple’s on-device language model](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel). Generation requires macOS 26 Tahoe or later on a Mac with Apple Intelligence enabled and its model ready. The rest of the Mac app targets macOS 15 Sequoia or later, including viewing and exporting notes saved with a recording.

The summary and key takeaways are AI drafts. Follow-ups quote selected passages with the speaker label from the transcript. A speaker may be describing someone else’s task. Expand the disclosure arrow to read the source, or click its timestamp to play that part of the recording. Check important details, especially assignments, deadlines and changes of plan. Long meetings are processed in sections, so the model may miss a task or include one that was later withdrawn.

If Apple declines a section, the app keeps the sections it could summarize. For the affected passages it builds a short summary from the original sentences, prioritizing decisions, unresolved issues and recurring topics. It lists explicit commitments separately, with speaker and timestamp. If Apple declines the final consolidation, you can read the individual summaries. The footer explains the method. No refused passage goes back to the model. Choose **Regenerate** on older highlights to apply this behavior. An existing AI draft stays intact if regeneration is declined. On a Mac without the on-device model, you can still transcribe, edit, play audio, and read notes that were previously saved.

**Copy Notes** and **Share → Export Meeting Notes…** use the saved notes. They leave the transcript and standard transcript exports unchanged. Editing the transcript or speaker names can make notes outdated. The notes view then offers to regenerate them. Cancelling a new pass keeps the previous result. No tasks or messages are sent to other apps automatically.

## Apple Watch

**Setup**. The iPhone app relays audio between a paired Watch and this Mac. In **NoteTakerAI → Settings → Apple Watch**, pick a destination project and choose **Enable Watch Sync**. Allow Local Network access on both devices. Open NoteTakerAI on the iPhone and scan the private pairing code shown on the Mac, or use **Copy Pairing Code** and paste it in the phone app. Treat this code like a password. The Mac and phone must be on a network that allows local discovery and connections. Keep the phone app open for the Mac transfer. Use **Disconnect** on Mac to revoke the pairing key. Pairing again creates a new key.

**Record anywhere**. Tap **Record** on the Watch and grant microphone access. Tap **Stop** to save an M4A on the Watch. The recording can wait for the paired iPhone. Watch Connectivity schedules delivery when possible. Open the iPhone app near the running Mac to finish sync. Use **Sync** on the Watch to retry unconfirmed files. The phone releases its temporary copy after the Mac has saved the file. A Watch confirmation means receipt on the Mac, which can precede transcription. The Watch retains its recording.

The Mac queues audio in Application Support while busy, imports the original M4A and a playback copy, then detects speakers and transcribes locally in the configured project. Repeated deliveries use the same recording identifier. Choose **Retry** in Apple Watch settings after an import problem. A cancelled transcription keeps its audio for a manual retry. Files and live audio use an encrypted local connection. No cloud transcription service is involved.

**Live microphone**. Keep the iPhone app open and connected. Tap **Mac Mic** on the Watch. The iPhone shows **Watch mic live** and keeps its display awake while receiving audio. Locking it manually or switching apps interrupts the stream. In **New Recording** on the Mac, select **Apple Watch**, optionally enable **Include Mac Audio**, and start recording. Stop recording on the Mac and tap **Stop** on the Watch to end the stream. Mac Mic sends live audio only while active and does not keep a Watch copy. A disconnect stops a live Mac recording. For important or long conversations, use **Record** on the Watch so a dropped network connection will not interrupt capture. Live mode is an input for NoteTakerAI recordings, separate from macOS Sound and cursor dictation.

**Development builds**. The DMG contains the Mac app only. See the [companion setup instructions](CONTRIBUTING.md#iphone-and-apple-watch). Open `NoteTakerAI.xcodeproj` for the iOS 17+ relay and watchOS 10+ app. Run the NoteTakerPhone scheme on the paired iPhone and the NoteTakerWatch scheme on the Watch with the same development team and Developer Mode enabled. The existing Mac app still builds with `scripts/build.sh`. Use physical devices to verify Watch Connectivity and wrist-down recording. The Mac checks exercise offline ingestion, deduplication and live PCM routing with test data.

If Developer Mode is missing on the Watch, confirm it’s the active watch under **Watch → All Watches** on iPhone. Connect the unlocked iPhone to your Mac by USB and select the Watch in [Xcode’s Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub/). Check both devices for trust prompts. Once Xcode connects, check **Settings → Privacy & Security → Developer Mode** on the Watch. Confirm the change after restarting.

## Import audio or recordings

Choose a project, then **File → Import Audio…** (⌘I), use the toolbar button, or drop files onto the library. Select one or more files and choose **Import and Transcribe**. NoteTakerAI processes each item in order on this Mac. It detects speakers and creates a searchable transcript with the same playback, editing and export options as a live recording.

- Import formats that macOS can decode, including M4A voice memos, MP3, WAV, AIFF, AAC, FLAC, CAF, and audio from MOV and MP4 recordings. Files need a readable audio track.
- Each item becomes a new recording. The project keeps a 16 kHz mono audio copy for playback and transcription. The source file stays where it is, unchanged. Keep the original if you need full-quality audio or video.
- For a folder made with **Save Recording…**, select the folder itself. This keeps microphone and Mac audio tracks separate with their original timing. The new project gets a fresh transcript and uses its own remembered voices.
- **Cancel** stops the current task and the remaining queue. Completed imports stay in the project. If conversion finished, the saved audio is available to transcribe again. An unreadable file is skipped and reported after the batch.

## Audio devices

Open **NoteTakerAI → Settings…** (⌘,) to choose a microphone and playback speakers. Both start on **System Default**. NoteTakerAI uses the system input when starting a recording or dictation. Playback follows the system output. You can override either choice for NoteTakerAI without changing macOS or your call app.

The microphone menu is also in New Recording and dictation windows. The playback bar has a speaker menu. Explicit choices persist across launches. If a chosen device disconnects, reconnect it or choose another device. Select **System Default** to follow macOS again.

**Include Mac Audio** adds the sound from apps on this Mac alongside the microphone. The speaker menu only controls playback of saved audio. Control–Shift–R starts immediately using the current recording mode, which starts as microphone only on app launch.

## Recording and dictation windows

The **Recordings** library contains your projects, saved conversations, and transcript review. It has no dictation engine picker, dictation draft, or dictation start/stop controls. **New recording** opens a clean Recording window with its own source picker, timer, and Start/Stop controls. Global Control–Shift–R starts a fresh recording and opens that window immediately; press it again to stop. Closing a recording window keeps an active recording running in the background, as shown by the menu icon.

**New dictation window** (Command–N while NoteTakerAI is active) opens a blank document. **Start dictation** writes into that document; **Continue dictation** adds to its existing text. Each window owns its own draft and can be found in the Window menu. Stopped text is editable. New documents never load text from another window. Global Control–Shift–D from another app starts a fresh dictation document pinned to that app’s selected field; Stop keeps the document and Continue inside that window retains the original destination. If the external field is changed or unavailable, the app preserves those edits and the draft. Recovered documents continue locally and can be copied into another app. Closing a dictation window stops capture, skips cleanup, and retains the recovery draft. Only one recording or dictation capture can run at once.

Choose **Speakers** in the toolbar to name voices or add a missing person. The **…** menu beside each name lets you merge or remove labels in this recording. When the project has saved speakers, you can also link a voice to one of them.

## Open or share the current transcript

Choose **Share → Open Transcript Copy** to open a `.txt` copy of the current transcript in your default text editor. **Copy transcript** copies the same current wording, speaker names, and timestamps so you can paste it into an email or document. Both are available while reviewing in the editor and in the normal conversation view. **Export Text…** saves a copy to a location you choose.

**Share → Export Polished Text…** previews a separate text copy with speech cleanup applied to each speaker’s passage. It skips filler-only passages, keeps the remaining timestamps and speaker labels, and suggests a filename ending in ` - Polished.txt`. Review the preview before saving, especially intentional repetitions. This option leaves the recording, saved transcript, regular exports, and clipboard commands unchanged. It runs locally without loading the grammar model.

You can share the current edits before finishing review. Opened copies are stored under the conversation’s `Transcript copies/` folder; each Open creates a new copy. Edits in an external text editor do not sync back into NoteTakerAI, and later app edits do not overwrite those copies. Open again or Copy again to use the latest app corrections. Nothing sends an email automatically.

## How speaker detection and transcription work

After you stop recording, **Transcribe** analyzes each saved track for voices before recognizing words. It looks for pauses near the end of each two-minute window to reduce cuts through speech. Whisper still receives the entire recording, even when voice detection misses a quiet passage or fails.

If a detected turn of 0.55–12 seconds has no transcript, the app can listen to it again with a wider search. It retries at most three isolated turns per window. It skips overlapping voices and rejects low-confidence results and copies of adjacent wording. This can recover short replies, but missing words inside a transcribed passage may still need manual correction.

Speaker labels primarily follow voice timing. When word timing is ambiguous, the app checks nearby voices, sentence endings and connecting words. Clear interruptions and manual corrections take precedence. The context check only changes labels. It does not generate or rewrite dialogue.

For existing recordings, **More → Refresh Voices…** updates labels while preserving edits. **More → Transcribe Again…** also retries missed audio and replaces the wording on success. Export any edits you want to keep before transcribing again.

## Review a long conversation

**Edit** shows editable passages with individual speaker menus. Text fields grow with their contents. Choose **Done** to return to the reading view. Edits continue to save automatically.

Each passage has a **Play start–end** control. It seeks to the passage’s original audio source and stops at its end timestamp. The bottom player provides pause/resume, Stop, and seeking within that section. The reading view has the same section playback, and the track buttons play the whole track in-app. Playback streams local audio through AVPlayer, respects each track’s capture offset, and stops when changing conversations, starting capture/processing, sleeping, or quitting. Zero-duration recognizer fragments in the editor use the next timestamp so they can still be auditioned.

If a section contains two people, choose **Split…** on that row. Select the first word spoken by the second person, choose **Second part’s speaker**, and review the two previews. Saved word timings supply the boundary when available; otherwise the suggested time is approximate. Use **Split time** and the two Play controls to check the cut. **Split and assign** creates two independently editable sections with their own speakers and playback ranges. No audio is changed and no voice model is retrained. **Undo Split** is available until the next section edit, speaker merge, refresh, or conversation change; the original transcript backup is retained.

Open **More** in the toolbar to set **Expected Speakers**, refresh voice detection or transcribe again. The count guides the next detection pass; changing it alone does not relabel existing text. **Refresh voices** preserves text and explicitly corrected speaker assignments. If one person has two labels, open **Speakers**, choose **… → Merge…** on the duplicate, select the other label, and choose **Merge speakers**. This reassigns the label throughout this conversation without rerunning AI. Only merge when both labels are the same person. **Remove…** can remove an unused label or move a used label’s sections to another speaker or Unassigned. **Undo speaker change** restores the labels while keeping newer wording edits; undo is available during this review until switching conversations, refreshing voices, or making another individual speaker correction. Merging never retrains a project voice or changes other recordings.

## Dictate into another app

Click the destination text field, then press **Control–Shift–D**, or choose **Dictate** from the waveform menu bar. Press the shortcut again or choose **Stop dictation** to finish. Dictation leaves text as an **unsent draft**; it never presses Enter or Send.

To keep the window closed, enable **NoteTakerAI → Settings… → Dictation → Dictate in the background**. The setting is remembered. When you start dictation in an editable field in another app, the menu bar waveform changes to a microphone while listening, including during pauses. Choose **Open last dictation** from that menu to see the current or most recent draft. Internal dictation still opens an editor. If the app needs permission or cannot use the selected field, it opens a window explaining the problem.

Both engines need **Accessibility** permission for NoteTakerAI in System Settings → Privacy & Security, plus microphone access. Accessibility lets this app change the selected text field in another app. After granting it, return to the intended field and start again. Apple mode additionally needs Speech Recognition permission and may require Dictation enabled in System Settings → Keyboard; Siri itself does not need to be enabled. Whisper Base has no dependency on those Apple speech settings.

Choose **Whisper Base** or **Apple Dictation (on-device)** using the Dictation engine picker in the app, or the menu bar submenu. The choice is remembered and can change only while idle. Both modes use Control–Shift–D, the same microphone, the same pinned destination, and unsent draft recovery. The initial default is Whisper Base; recorded conversation transcription always uses Base.

Whisper mode uses the same **Whisper base.en Q5_1** model as conversation transcription. A native helper loads the model once when dictation starts, runs one low-priority CPU inference thread with GPU disabled, and exits on Stop. No server, account, API key, or AI fee is involved. No speech model runs while the app is sitting ready.

In Whisper mode, text arrives phrase by phrase. A 600 ms pause usually triggers transcription; after five seconds of speech, a 160 ms gap can trigger it sooner. Continuous speech is split at eight seconds to keep audio memory and latency bounded. This first pass uses an energy threshold rather than a separate voice detection model, so very quiet speech may be missed and background noise may trigger processing. Forced boundaries can cut words, and short phrases can lose context. Speak a phrase, pause briefly, and compare responsiveness and accuracy before relying on this for long dictation.

For lower latency, the helper uses a shorter encoder context sized to each phrase with at least two seconds of spare context. Conversation transcription keeps its existing full context settings. The underlying model is Base in both modes; phrase segmentation and decoding context can affect their accuracy. The app shows the last phrase's processing/queue delay, which excludes the pause used to detect the phrase end. Apple mode instead streams partial results, replacing its earlier hypothesis as recognition changes words or punctuation. Completed utterances are committed before a new native task starts, so pausing and resuming appends speech instead of replacing earlier words. Only the current utterance is revised; duplicate or delayed callbacks from previous tasks are ignored. The microphone stays running between utterances. Stop allows up to three seconds for a final result. Its delay is not directly equivalent to Whisper’s phrase processing measurement; compare perceived responsiveness and wording with the same spoken sentence.

Apple mode checks `supportsOnDeviceRecognition` and sets `requiresOnDeviceRecognition = true` for every request. It refuses unsupported local recognition and never changes to server recognition or another engine automatically. This reuses Apple’s speech recognizer, while NoteTakerAI still manages the microphone, start/stop, background text delivery, and drafts. Apple’s “No speech detected” timeout automatically rearms recognition, preserving earlier words, the microphone, and the original destination. Repeated immediate timeouts back off up to two seconds to avoid busy retries; resumed speech is copied into a bounded five-second/4 MB buffer during that delay. Stop drains pending audio and cancels scheduled retries. If the retry buffer fills, dictation stops with an error and retains received text. If macOS says “Siri and Dictation are disabled,” enable Keyboard → Dictation before trying Apple mode again; approving the app’s microphone and Speech Recognition prompts alone does not enable that system service. Missing local language assets or other native service errors are surfaced, and Whisper remains available.

Choose **After Stop** in a dictation window or **NoteTakerAI → Settings… → Dictation** (Command–comma). The choice persists across windows and applies to either recognition engine.

- **Keep Original** leaves the recognized words as they are. This is the default for new installations.
- **Polish Speech** removes common English hesitations such as “umm” and “uh,” mid-sentence pause marks, repeated words and short restarts. For example, “Um, we should, we should… send the the notes” becomes “We should send the notes.” This quick pass runs without a language model.
- **Polish Speech + Grammar** also uses local AI for grammar, spelling, punctuation and paragraph breaks. Existing users who enabled cleanup keep this behavior.

Live text arrives normally. After Stop, the app cleans only the new speech, leaving earlier writing intact when you continue a draft. It never sends a message. If the original field changed in the meantime, the app preserves those edits and keeps the cleaned draft in NoteTakerAI for copying.

The grammar pass uses [Qwen2.5-0.5B-Instruct Q4_K_M](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF), an Apache-2.0 model, with a pinned [llama.cpp](https://github.com/ggml-org/llama.cpp/tree/ec7f3ac9ab33e46b136eb5ab6a76c4d81f57c7f1) CPU helper. The model download is approximately 491 MB. There is no account, AI fee, or network request during cleanup. It loads only after Stop, uses one low-priority CPU thread with GPU/BLAS/OpenMP disabled, and exits to release its model memory. **Skip cleanup** or Control–Shift–D cancels the pass. Sleep and Quit skip cleanup. Very long input (over 12 KB), stalled processing (90-second limit), engine errors, or obvious output drift keep the original text. Processing uses bounded chunks and rejects incomplete output or altered numeric/negation counts; these checks do not guarantee that every edit preserves meaning. Review the result before sending, especially names and technical terms.

The primary recovery draft contains the cleaned version only after a successful pass. The original is kept separately in `DictationDrafts/Originals/` under the same filename, and **More → Copy Original** restores it to the clipboard. `bash scripts/check.sh --cleanup` runs real local-model checks as well as failure, cancellation, chunking, and output-validation checks.

The destination app and exact text field are captured once at the start. Completed Whisper phrases extend the dictated span; Apple partials revise that span. Both retain the original surrounding text. Switching to another app does not redirect dictation. No synthetic typing, clipboard pasting, automatic app activation, or meeting-app integration is used to insert text. **Copy text** is an explicit recovery action that uses the clipboard.

Compatibility depends on the destination exposing writable macOS Accessibility text attributes. Password fields and unsupported editors are rejected. If the original field disappears, the app closes, or its text changes outside dictation, capture stops and the dictated text is retained. The app will not fall back to typing into whichever window happens to be active. Some rich text or browser editors may reject background changes; test your intended editor before relying on it. Text formatting may change in editors that require replacing the whole field value.

Dictation is separate from project recordings: it streams microphone audio to the local recognizer without saving audio or assigning speakers. Recovery `.txt` drafts are saved in `~/Library/Application Support/NoteTakerAI/DictationDrafts/`; **More → Show Drafts in Finder** opens that folder. Each run has its own file, and **Copy last dictation** remains available after restart. The drafts stay until you remove their files. Recording and conversation processing are disabled during dictation. Stop closes the microphone immediately and drains captured speech, including a final phrase without a following pause. Sleep and Quit use the same finishing path. If inference falls behind, the app stops the microphone and finishes queued speech rather than growing an unlimited backlog. The helper has at most roughly 32 seconds of queued phrase audio plus the current phrase and inference; microphone conversion queues at most two seconds of raw input. A 45-second stop watchdog cancels a stuck helper and keeps text already received. Temporary PCM lives in memory, not in saved audio files. `whisper-dictation.log` in the drafts folder contains engine diagnostics.

## Storage and resource behavior

Recordings live in:

```text
~/Library/Application Support/NoteTakerAI/Sessions/<session UUID>/
    session.json               metadata, timed words, speaker turns/names, corrected passages and original transcript and optional meeting notes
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

## Accuracy and limitations

Implemented: local projects and remembered project speakers, local microphone capture, optional Mac audio capture, persistent session library, recording timer, local English transcription with Whisper Base, word timing, voice detection before transcription and contextual speaker assignment, shared names, manual text and speaker corrections, text/recording export, explicit deletion, cancellation, and interruption recovery notices.

**Microphone** and **Mac audio** identify audio sources. **Speaker 1**, **Speaker 2**, etc. identify estimated voices; you supply names. Detection and remembered-voice recognition can make mistakes, especially on overlapping speech, short replies, speakerphone noise, changed microphones, and section boundaries. Correct a voice's project association or an individual passage in edit mode. Recognition is limited to the selected project and is a convenience for reviewing conversations, not authentication. Dictate provides live text insertion into compatible Mac editors. The iPhone companion relays Watch audio. Meeting captions, performance coaching and full project sync are unavailable.

Whisper **base.en Q5_1** is the default; model selection is not exposed yet. Expect errors on names, accents, background noise, overlapping voices, and poor speakerphone audio. Whisper may omit fillers and repetitions or generate text from noise; the resulting transcript may differ from the recording. Two-minute boundaries may split words or context. Review important passages against the audio.

New transcriptions retain approximate word times, so passages can split at detected speaker changes. Earlier transcripts without word times get passage-level labels; transcribe again for finer boundaries. Editing words invalidates that passage’s old word timing, so a later speaker pass preserves the corrected wording and labels the whole passage. Existing manual labels anchor the identity mapping when detection is refreshed. Running transcription again intentionally replaces wording after confirmation, while names are matched to the new detection using prior voice associations and corrected labels.

Previous full-text edits from v0.1 are migrated into editable passages. The exact prior text is retained in `legacyEditedTextBackup`, and original timed passages in `originalTranscript` inside `session.json`. Unstructured custom text remains one passage. Existing exports are not changed.

Performance varies with hardware, call software and the length of the recording. Keep the Mac awake during a recording; the app does not override sleep or record while the lid is closed.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| The Mac blocks first launch | Verify the [download](README.md#install-on-mac) and review the linked Apple guidance. You can also build the project yourself. |
| No sound from a closed laptop | In **Settings**, choose the external microphone and speakers, or change your system defaults. Check Microphone permission and play a short test. |
| The other side of a call is silent | Enable **Include Mac Audio** before recording and grant Screen & System Audio Recording access if prompted. Check each saved track separately. |
| Dictation stays in the draft window | Check Accessibility permission, then focus an editable field and retry. Use **Copy Text** to recover the draft. Some apps and password fields reject insertion. |
| Meeting Notes is unavailable | Check the macOS version, Apple Intelligence settings and model readiness. Wait for model setup to finish. If Apple declines a section, check the notes footer for how the summary was prepared. |
| Watch recordings are waiting | Select the correct Watch in the iPhone Watch app. Open the relay on iPhone and NoteTakerAI on Mac. Check Local Network permissions, the selected project, and Wi-Fi. Use **Sync** on the Watch or **Retry** on the Mac if shown. Keep the original until you can play it on the Mac. |
| A shortcut does nothing | Quit other copies, check for shortcut conflicts, and use the waveform menu until the conflict is resolved. |

For a [public bug report](https://github.com/paulboutin/NoteTakerAI/issues/new/choose), use invented examples. Never include recordings, real transcripts, pairing codes, project folders, or diagnostic files with private details.
