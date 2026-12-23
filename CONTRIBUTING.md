# Contributing to NoteTakerAI

Start with the [user guide](GUIDE.md) for capture, dictation, pairing and storage. [Open an issue](https://github.com/paulboutin/NoteTakerAI/issues/new/choose) with the app version, device, OS, steps, expected behavior and actual result. Reports and CI logs are public. Use fictional meeting snippets. Omit recordings, real names, speaker profiles, pairing codes, signing details and private logs.

## Build from source

Use a Mac with Git, Python 3 and current Xcode command line tools. Use a macOS 26 or newer SDK for Foundation Models. The app targets macOS 15. The first build downloads dependencies, models and notices. If CMake is missing the scripts install a local copy under `.tools` via pip.

```sh
git clone https://github.com/paulboutin/NoteTakerAI.git
cd NoteTakerAI
git switch development
bash scripts/build.sh
open .build/NoteTakerAI.app
```

The default build targets the host architecture. Quit that copy before rebuilding, or pass a separate destination such as `bash scripts/build.sh "$PWD/.build/staging/NoteTakerAI.app"`. Rebuilding changes the ad hoc signature. Check permissions after installing the final build. The app shares its local library across versions, so use a separate macOS user for tests that alter or delete data.

### Where to make changes

| Area | Starting point |
| --- | --- |
| Mac UI and project storage | `Sources/App.swift`, `Library.swift`, `Models.swift`, `Projects.swift` |
| Capture and file import | `AudioDevices.swift`, `Recording.swift`, `AudioImport.swift` |
| Speech, speakers and editing | `SpeechPlan.swift`, `Transcription.swift`, `Speakers.swift`, `TranscriptReview.swift` |
| Notes and export | `MeetingNotes.swift`, `MeetingNotesView.swift`, `SpeechPolish.swift` |
| Dictation | `Dictation.swift`, `DictationTarget.swift`, `AppleDictation.swift`, `WhisperDictation.swift`, `DictationCleanup.swift` |
| Watch and phone | `Companion/`, `Sources/WatchLink.swift`, `WatchReceiver.swift`, `MicrophoneRelay.swift` |
| Native inference helpers | `Native/` and [third-party notices](THIRD_PARTY.md) |

Keep inference local. Preserve original audio and recovery drafts. Never send dictated text automatically or replace a field changed by another application. Keep model refusals, cancellations and genuine failures distinct. For storage changes, test loading an older library and round-tripping a saved recording.

## iPhone and Apple Watch

Use full Xcode with the iOS and watchOS platforms installed. The Xcode project builds the companions. The Mac build uses the shell scripts above.

1. Open `NoteTakerAI.xcodeproj`. Select your development team for **NoteTakerPhone** and **NoteTakerWatch** in Signing & Capabilities. Use automatic signing.
2. Choose unique bundle identifiers, for example `com.example.NoteTakerRelay` and `com.example.NoteTakerRelay.watchkitapp`. Set `WKCompanionAppBundleIdentifier` in `Companion/Watch/Info.plist` to match the phone identifier. Keep personal signing changes local.
3. Select the paired iPhone (iOS 17+) and Watch (watchOS 10+) as run destinations for their respective schemes. Enable Developer Mode on the devices if Xcode requests it. Run the phone target, then the Watch target.
4. Follow [pairing and sync](GUIDE.md#apple-watch). Test a short offline recording, delivery after reconnecting, duplicate delivery, and the live Mac Mic path. A simulator build checks packaging. Real devices are needed to test microphone routing and transfer.

## Tests

Run these from the repository root after the first build.

```sh
bash scripts/check.sh
bash scripts/check.sh --integration --dictation --cleanup
bash scripts/check-deployment.sh
bash scripts/check-companions.sh
```

The basic suite covers persistence, speaker review, playback, recording controls, import, notes and dictation lifecycle. Integration checks exercise the local engine, cancellation and long silent input. The companion check builds an unsigned simulator app and verifies the embedded Watch identifier. Use the following for hardware-specific checks.

| Command | Scope |
| --- | --- |
| `bash scripts/check.sh --meeting-notes` | Real on-device generation on an Apple Intelligence Mac with the model ready |
| `bash scripts/check.sh --audio-devices` | Connected audio formats without starting capture |
| `bash scripts/check.sh --conversation` | Synthetic dialogue and missed speech with installed macOS voices |
| `python3 scripts/benchmark-dictation.py` | Dictation latency and helper memory |

## Pull requests

Create a topic branch from **development** and open the pull request against **development**. Include regression tests for fixes and list the checks you ran. For UI changes, include screenshots with sample data. Update the guide for user-visible changes. Keep generated models, recordings, derived data, credentials and local Xcode settings out of Git.

Both protected branches require a pull request, resolved conversations and three GitHub Actions checks, including for admins. **Branch policy** limits contributions to **main** to promotions from this repository’s **development** branch. **Mac build and tests** runs the local pipeline. **iOS simulator build** checks both companions. Update a stale development PR before merging. Force pushes and deletion are disabled.

## Mac release

1. Update the version and build in `scripts/build.sh`, update the companion versions if appropriate, and write the [changelog](CHANGELOG.md). Merge through development and promote to main.
2. From a clean checkout, run `bash scripts/universal.sh` followed by `bash scripts/package.sh`. Both architectures, bundled helpers, minimum targets and signatures are checked. The disk image and SHA-256 file appear in `.build/release/`.
3. Verify the image, mount it read-only, and test a copy of the app. Check microphone capture, import, playback, dictation and notes on supported hardware. Record which OS versions and architectures were actually tested.
4. Alternatively run **Actions → Release for Mac** with publication off for a downloadable test artifact. To publish, choose the protected **main** branch and enable publication. The workflow checks the checksum, branch tip and unused version tag before publishing a draft as the latest release.
5. Confirm the public links in the README, download both assets and run `shasum -a 256 -c NoteTakerAI.dmg.sha256`. Include the ad hoc signing and notarization status with each release.
