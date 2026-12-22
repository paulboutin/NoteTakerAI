#!/usr/bin/env python3
"""Replay the bundled speech fixture through the actual helper at microphone speed."""
import argparse
import json
import os
from pathlib import Path
import resource
import struct
import subprocess
import threading
import time
import wave

root = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser()
parser.add_argument("--burst", action="store_true", help="Feed immediately instead of in real time")
parser.add_argument("--full-context", action="store_true", help="Compare thirty-second encoder padding")
args = parser.parse_args()
with wave.open(str(root / "vendor/whisper.cpp/samples/jfk.wav"), "rb") as source:
    assert source.getframerate() == 16000 and source.getnchannels() == 1 and source.getsampwidth() == 2
    raw = source.readframes(source.getnframes())
samples = struct.unpack("<" + "h" * (len(raw) // 2), raw)
environment = os.environ.copy()
environment["VECLIB_MAXIMUM_THREADS"] = environment["OMP_NUM_THREADS"] = "1"
if args.full_context:
    environment["NOTETAKER_DICTATION_FULL_CONTEXT"] = "1"
logs = root / ".build/dictation-benchmark"
logs.mkdir(exist_ok=True)
with (logs / "replay.log").open("wb") as log:
    child = subprocess.Popen(["/usr/bin/nice", "-n", "15", str(root / ".build/dictation-engine"),
                              str(root / "models/ggml-base.en-q5_1.bin")],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log, env=environment)
    startup = time.monotonic()
    ready = json.loads(child.stdout.readline())
    if ready["type"] != "ready":
        raise RuntimeError(ready)
    print(f"Model loaded in {time.monotonic() - startup:.2f}s", flush=True)
    began = time.monotonic()

    def feed():
        try:
            for offset in range(0, len(samples), 1600):
                if not args.burst:
                    deadline = began + offset / 16000
                    time.sleep(max(0, deadline - time.monotonic()))
                part = samples[offset:offset + 1600]
                child.stdin.write(struct.pack("<I", len(part)))
                child.stdin.write(struct.pack("<" + "f" * len(part), *(value / 32768 for value in part)))
                child.stdin.flush()
            child.stdin.write(bytes(4)); child.stdin.close()
        except BrokenPipeError:
            pass

    writer = threading.Thread(target=feed)
    writer.start()
    events = []
    for line in child.stdout:
        event = json.loads(line)
        event["received_at_seconds"] = round(time.monotonic() - began, 3)
        events.append(event)
        print(json.dumps(event), flush=True)
    writer.join(); status = child.wait(timeout=45)
    assert status == 0 and not any(event["type"] == "error" for event in events)
    maximum_mb = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / 1024 / 1024
    print(f"Helper peak memory: {maximum_mb:.1f} MB (macOS RSS)", flush=True)
    (logs / "replay-results.json").write_text(json.dumps({"realtime": not args.burst, "events": events,
                                                        "helper_peak_mb": maximum_mb}, indent=2))
