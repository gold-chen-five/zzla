#!/usr/bin/env bash
# zzla build script
#   ./build.sh            release build  -> build/zzla
#   ./build.sh debug      debug build    -> build/zzla
#   ./build.sh test       run unit tests
#   ./build.sh install    release build + link ~/.local/bin/zzla
set -euo pipefail
cd "$(dirname "$0")"

ODIN="${ODIN:-$HOME/.local/bin/odin}"
if ! "$ODIN" version >/dev/null 2>&1; then ODIN=odin; fi
ODIN_ROOT="$("$ODIN" root 2>/dev/null || dirname "$(readlink -f "$(command -v "$ODIN")")")"

# miniaudio's Linux static library is not shipped prebuilt; build it once.
if [ ! -f "$ODIN_ROOT/vendor/miniaudio/lib/miniaudio.a" ]; then
  echo "building vendor miniaudio ..."
  (cd "$ODIN_ROOT/vendor/miniaudio/src" && sh build_miniaudio.sh)
fi

mkdir -p build
mode="${1:-release}"
case "$mode" in
  release) "$ODIN" build zzla -out:build/zzla -o:speed ;;
  debug)   "$ODIN" build zzla -out:build/zzla -debug -o:none ;;
  test)    "$ODIN" test zzla -out:build/zzla-test -o:minimal -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true ;;
  install)
    "$ODIN" build zzla -out:build/zzla -o:speed
    mkdir -p "$HOME/.local/bin"
    ln -sf "$PWD/build/zzla" "$HOME/.local/bin/zzla"
    echo "installed: $HOME/.local/bin/zzla -> $PWD/build/zzla" ;;
  *) echo "usage: $0 [release|debug|test|install]"; exit 2 ;;
esac
