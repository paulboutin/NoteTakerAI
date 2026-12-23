#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - "${1:-.build/NoteTakerAI.app}/Contents" <<'PY'
from pathlib import Path
import plistlib, re, subprocess, sys
root = Path(sys.argv[1])
minimum = plistlib.loads((root / "Info.plist").read_bytes())["LSMinimumSystemVersion"]
if minimum != "15.0":
    sys.exit("Expected a macOS 15.0 deployment target")
dependencies = subprocess.check_output(["xcrun", "otool", "-L", str(root / "MacOS/NoteTakerAI")], text=True)
for dependency in dependencies.splitlines():
    if "/FoundationModels.framework/" in dependency and "weak" not in dependency:
        sys.exit("FoundationModels must be weak-linked for macOS 15")
failed = False
for file in [root / "MacOS/NoteTakerAI", *(root / "Resources" / name for name in
        ["dictation-engine", "dictation-cleanup", "speaker-detector", "whisper-cli"]),
        *(root / "Frameworks").glob("*.dylib")]:
    result = subprocess.check_output(["xcrun", "vtool", "-show-build", str(file)], text=True)
    versions = re.findall(r"\bminos\s+([\d.]+)", result)
    print(file.name, ", ".join(versions) or "unknown")
    if not versions or any(tuple(map(int, v.split("."))) > (15, 0, 0) for v in versions):
        failed = True
if failed:
    sys.exit("A packaged executable does not meet the macOS 15.0 deployment target")
PY
