#!/usr/bin/env bash
# Builds the vendored whisper.cpp as static libraries into
# .whisper/<platform>/lib, where Package.swift expects them.
#
#   macOS (Apple Silicon): Metal backend with the shader library embedded,
#                          plus Accelerate BLAS.
#   Linux:                 CPU backend only. Used for development and tests.
#
# Re-running is cheap: CMake only rebuilds what changed. Pass --clean to
# start over.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/vendor/whisper.cpp"

case "$(uname -s)" in
  Darwin) PLATFORM=macos ;;
  Linux)  PLATFORM=linux ;;
  *) echo "Unsupported platform: $(uname -s)" >&2; exit 1 ;;
esac

OUT="$ROOT/.whisper/$PLATFORM"
BUILD="$OUT/build"

if [[ "${1:-}" == "--clean" ]]; then
  rm -rf "$OUT"
fi

if [[ ! -f "$SRC/CMakeLists.txt" ]]; then
  echo "vendor/whisper.cpp is empty; fetching submodule..."
  git -C "$ROOT" submodule update --init --recursive vendor/whisper.cpp
fi

command -v cmake >/dev/null || {
  echo "cmake not found. On macOS: 'brew install cmake'. On Debian/Ubuntu: 'sudo apt install cmake'." >&2
  exit 1
}

CMAKE_ARGS=(
  -S "$SRC" -B "$BUILD"
  -DCMAKE_BUILD_TYPE=Release
  -DBUILD_SHARED_LIBS=OFF
  -DWHISPER_BUILD_TESTS=OFF
  -DWHISPER_BUILD_EXAMPLES=OFF
  -DWHISPER_BUILD_SERVER=OFF
  -DWHISPER_CURL=OFF
  -DWHISPER_SDL2=OFF
  # No OpenMP: Apple clang doesn't ship it, and ggml's own threadpool is fine.
  -DGGML_OPENMP=OFF
)

if [[ "$PLATFORM" == "macos" ]]; then
  CMAKE_ARGS+=(
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
    # Portable binaries: the .app is built on one Mac and run on others
    # (M1..M4), so don't tune for the build machine's exact CPU.
    -DGGML_NATIVE=OFF
    -DGGML_METAL=ON
    -DGGML_METAL_EMBED_LIBRARY=ON
    -DGGML_BLAS=ON
    -DGGML_ACCELERATE=ON
  )
else
  CMAKE_ARGS+=(
    # Linux builds only run the tests on the machine that built them. With
    # NATIVE=OFF ggml assumes AVX2/FMA on x86, which crashes (SIGILL) on
    # older CPUs, so target whatever this CPU actually supports.
    -DGGML_NATIVE=ON
    -DGGML_METAL=OFF
    -DGGML_BLAS=OFF
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON
  )
fi

JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"

cmake "${CMAKE_ARGS[@]}"
cmake --build "$BUILD" --config Release -j "$JOBS" --target whisper

# Collect every static archive the whisper target produced into one flat
# directory, so Package.swift needs a single -L path.
mkdir -p "$OUT/lib"
rm -f "$OUT/lib"/*.a
find "$BUILD" -name '*.a' -exec cp {} "$OUT/lib/" \;

echo
echo "whisper.cpp static libraries ($PLATFORM):"
ls -1 "$OUT/lib"
