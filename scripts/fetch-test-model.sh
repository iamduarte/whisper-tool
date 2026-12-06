#!/usr/bin/env bash
# Downloads the tiny multilingual Whisper model (78 MB) used by the
# integration tests into ./models (gitignored).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT/models/ggml-tiny.bin"
SHA256="be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21"

if [[ -f "$DEST" ]]; then
  echo "Already present: $DEST"
  exit 0
fi
mkdir -p "$ROOT/models"
curl -fL --progress-bar -o "$DEST.part" \
  "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin"

if command -v sha256sum >/dev/null; then
  ACTUAL="$(sha256sum "$DEST.part" | cut -d' ' -f1)"
else
  ACTUAL="$(shasum -a 256 "$DEST.part" | cut -d' ' -f1)"
fi
if [[ "$ACTUAL" != "$SHA256" ]]; then
  rm -f "$DEST.part"
  echo "Checksum mismatch for ggml-tiny.bin" >&2
  exit 1
fi
mv "$DEST.part" "$DEST"
echo "Saved $DEST"
