#!/usr/bin/env bash
# Builds whisper.cpp (if needed) and runs the test suite.
# Integration tests run only when models/ggml-tiny.bin exists
# (scripts/fetch-test-model.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT/scripts/build-whisper.sh" >/dev/null
cd "$ROOT"
swift test "$@"
