#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun clang++ -std=c++17 -O2 Tests/DictationAudioChecks.cpp -o .build/dictation-audio-checks
.build/dictation-audio-checks
if [[ " $* " == *" --dictation "* ]]; then bash scripts/build-dictation.sh; fi
if [[ " $* " == *" --cleanup "* ]]; then bash scripts/build-cleanup.sh; fi
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path "$PWD/.build/module-cache" \
    Sources/AudioDevices.swift Sources/AudioImport.swift Sources/WatchLink.swift Sources/WatchReceiver.swift Sources/MicrophoneRelay.swift Sources/Models.swift Sources/MeetingNotes.swift Sources/Projects.swift Sources/Recording.swift Sources/Speakers.swift Sources/SpeakerReview.swift Sources/SpeechPlan.swift Sources/SpeechPolish.swift Sources/Transcription.swift Sources/TranscriptLayout.swift Sources/TranscriptPlayback.swift Sources/DictationText.swift Sources/Dictation.swift Sources/DictationTarget.swift Sources/DictationCleanup.swift Sources/WhisperDictation.swift Sources/AppleDictation.swift Sources/SpeechActivity.swift Sources/DictationShortcut.swift Tests/*.swift -o .build/checks
.build/checks "$@"
