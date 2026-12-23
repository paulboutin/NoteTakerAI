<p align="center"><img src="Assets/AppIcon.png" width="112" alt="NoteTakerAI waveform icon"></p>
<h1 align="center">NoteTakerAI</h1>
<p align="center">Record a conversation, find the words, and play back the moment they were said.</p>

<p align="center">
  <strong><a href="https://github.com/paulboutin/NoteTakerAI/releases/latest/download/NoteTakerAI.dmg">Download NoteTakerAI for Mac</a></strong> ·
  <a href="#install-on-mac">Install</a> ·
  <a href="GUIDE.md">User guide</a> ·
  <a href="https://github.com/paulboutin/NoteTakerAI/releases/latest">Release notes</a> ·
  <a href="https://github.com/paulboutin/NoteTakerAI/issues/new/choose">Report an issue</a>
</p>

NoteTakerAI is a native Mac app for English transcription, dictation, and meeting notes. Record a microphone and Mac audio together, import existing files, or bring in voice notes from Apple Watch. Audio and transcription stay on your devices. The Mac download includes the speech and cleanup models. No account or API key is required.

![Sample design review showing two speakers, editable transcript passages and playback timestamps](Screenshots/Mac.png)

## Install on Mac

**macOS 15 Sequoia or later · Apple silicon and Intel · [Download the disk image](https://github.com/paulboutin/NoteTakerAI/releases/latest/download/NoteTakerAI.dmg)**

1. Open **NoteTakerAI.dmg**. Drag **NoteTakerAI** into **Applications**. To update, quit the running app before replacing it.
2. Eject the disk image and open NoteTakerAI from Applications. This build is ad hoc signed and has not been notarized by Apple. macOS may block the first launch. Read [Apple’s guidance](https://support.apple.com/en-us/102445) before deciding whether to open it, or [build from source](CONTRIBUTING.md#build-from-source).
3. Choose **New Recording**, confirm the microphone, and record a short test. Choose **Stop Recording → Transcribe**. Click a timestamp to check the wording against the audio.

<details>
<summary>Verify the download</summary>

Save [NoteTakerAI.dmg.sha256](https://github.com/paulboutin/NoteTakerAI/releases/latest/download/NoteTakerAI.dmg.sha256) next to the disk image. In Terminal, run the following from your Downloads folder.

```sh
cd ~/Downloads
shasum -a 256 -c NoteTakerAI.dmg.sha256
```

Look for `NoteTakerAI.dmg: OK`. If verification fails, discard the file and download both assets from the same release.

</details>

## What you can do

| Task | Where to start |
| --- | --- |
| Record a meeting or call | **New Recording**. Enable **Include Mac Audio** for the other side of a call. Mic and Mac audio are separate tracks. [Choose devices](GUIDE.md#audio-devices). |
| Transcribe a file | Drag audio or video onto the library or press **⌘I**. [Import formats and recording folders](GUIDE.md#import-audio-or-recordings). |
| Review speakers | Name voices within a project, split a passage, merge labels, or correct a word. [Review a conversation](GUIDE.md#review-a-long-conversation). |
| Dictate at the cursor | Press **⌃⇧D** in an editable field. Press it again to stop. Enable background dictation or optional speech and grammar cleanup in Settings. [Dictation guide](GUIDE.md#dictate-into-another-app). |
| Start or stop recording | Press **⌃⇧R**. The app stays in the menu bar when you close the library. |
| Share selected text | **Share** offers plain text, a polished copy, meeting notes, or the full recording. [Export options](GUIDE.md#open-or-share-the-current-transcript). |

## Meeting notes

Choose **Meeting Notes → Generate Meeting Notes** after transcription. Get a summary, key takeaways and follow-ups. Expand a source or play the timestamp to check what someone actually said. Review important names, assignments and deadlines before sharing.

![Example meeting notes with source timestamps and a quoted Friday commitment](Screenshots/MeetingNotes.png)

Generating notes requires **macOS 26 Tahoe or later** with Apple Intelligence available. When Apple declines a section, the app keeps the other summaries and selects key sentences directly from the affected passages. Recording, transcription and dictation work without Apple Intelligence. [How meeting notes work](GUIDE.md#meeting-notes).

## Apple Watch and iPhone

Record on the Watch away from your Mac. When the phone and Mac are nearby, the iPhone relay transfers the recording for automatic transcription. **Mac Mic** can also stream Watch audio into a NoteTakerAI recording while the relay is open.

The DMG contains the Mac app. The optional **iOS 17+** relay and **watchOS 10+** recorder are [source builds requiring Xcode and Apple development signing](CONTRIBUTING.md#iphone-and-apple-watch). See the [pairing and sync guide](GUIDE.md#apple-watch).

## Privacy and storage

Get permission from participants before recording. Grant only the permissions needed for the features you use. Microphone captures input, Screen & System Audio Recording enables Mac audio, and Accessibility allows dictation into other apps. Apple Dictation also needs Speech Recognition. Watch sync uses the local network. Its pairing code is private.

Recordings and transcripts live under `~/Library/Application Support/NoteTakerAI/`. **Save Recording** includes sensitive audio, edits and speaker data. Only share that folder if you intend to share all of it. [Storage details and troubleshooting](GUIDE.md#storage-and-resource-behavior).

## Get involved

[Report a bug or suggest a feature](https://github.com/paulboutin/NoteTakerAI/issues/new/choose) using fictional examples. Start contributions from **development** and target **development** with your pull request. Maintainers promote tested changes to **main**. See [Contributing](CONTRIBUTING.md) and the [release history](CHANGELOG.md).

## License

Original NoteTakerAI code and assets are available under the [MIT license](LICENSE). Bundled third-party models and libraries retain their [own licenses and attribution](THIRD_PARTY.md).
