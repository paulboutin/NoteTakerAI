#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [ ! -d .build/NoteTakerAI.app ]; then bash scripts/build.sh; fi
open .build/NoteTakerAI.app

