#!/usr/bin/env bash
# Type-checks p/whisper and r/whisper exactly as scripts/deploy-onyx-k50.sh stages them (test files removed, import
# paths rewritten to <namespace>/whisper/<version> and the SDK's assurance at <assurance version>) with the gno version
# gno.land mainnet runs, before anything is sent. The SDK's signals and assurance are staged beside them the same way
# and linted too: the realm cannot enable unless what it imports passes the same check.
#
# Why: gnoland-1 moved to gno v1.9.0 on 2026-12-15. Its type checker reserves `cur` for the first parameter of a
# crossing function; the SDK's p/assurance/v2 was refused at enable for that (2026-12-17), which also blocked this
# realm. The chain checks the staged files, so this check does too.
#
# Usage:
#   GNO_SRC=<gno checkout at the mainnet tag, built> ASSURANCE_REPO=<immaculate-sdk-agent-builder checkout> \
#     bash scripts/check-mainnet-gno.sh [namespace] [version] [assurance version]
#   Defaults: namespace g1example..., version v3, assurance version v2.
set -euo pipefail
export GOWORK=off
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAMESPACE="${1:-g1example0000000000000000000000000000000}"
PKG_VERSION="${2:-v3}"
ASSURANCE_VERSION="${3:-v2}"
ASSURANCE_REPO="${ASSURANCE_REPO:-$REPO/../immaculate-sdk-agent-builder}"
[ -d "$ASSURANCE_REPO/gno.land/p/arobi/assurance" ] || { echo "ERROR: set ASSURANCE_REPO to an immaculate-sdk-agent-builder checkout" >&2; exit 2; }
GNO_SRC="${GNO_SRC:-/tmp/gno-v1.9.0}"
if [ -z "${GNO_BIN:-}" ]; then
  if [ -x "$GNO_SRC/build/gno" ]; then GNO_BIN="$GNO_SRC/build/gno"
  elif [ -x "$GNO_SRC/build/gno.exe" ]; then GNO_BIN="$GNO_SRC/build/gno.exe"
  else echo "ERROR: no gno build at $GNO_SRC; set GNO_SRC to a built checkout of the mainnet tag, or GNO_BIN." >&2; exit 2
  fi
fi
if [ -z "${GNOROOT:-}" ] && [ -d "$GNO_SRC" ]; then
  if command -v cygpath >/dev/null 2>&1; then export GNOROOT="$(cygpath -m "$GNO_SRC")"; else export GNOROOT="$GNO_SRC"; fi
fi
STAGE="$(mktemp -d)"
trap 'case "$STAGE" in "${TMPDIR:-/tmp}"/tmp.*) rm -rf -- "$STAGE" ;; esac' EXIT
: > "$STAGE/gnowork.toml"
stage() { # source dir, destination dir
  mkdir -p "$2"
  cp "$1"/*.gno "$1"/gnomod.toml "$2/"
  rm -f "$2"/*_test.gno
  for f in "$2"/*.gno "$2"/gnomod.toml; do
    sed -i.bak \
      -e "s|gno.land/p/arobi/assurance|gno.land/p/${NAMESPACE}/assurance/${ASSURANCE_VERSION}|g" \
      -e "s|gno.land/p/arobi/signals|gno.land/p/${NAMESPACE}/signals/${ASSURANCE_VERSION}|g" \
      -e "s|gno.land/p/arobi/whisper|gno.land/p/${NAMESPACE}/whisper/${PKG_VERSION}|g" \
      -e "s|gno.land/r/arobi/whisper|gno.land/r/${NAMESPACE}/whisper/${PKG_VERSION}|g" \
      -e "s|/r/arobi/whisper|/r/${NAMESPACE}/whisper/${PKG_VERSION}|g" \
      "$f"
    rm -f "$f.bak"
  done
}
stage "$ASSURANCE_REPO/gno.land/p/arobi/signals" "$STAGE/p/signals"
stage "$ASSURANCE_REPO/gno.land/p/arobi/assurance" "$STAGE/p/assurance"
stage "$REPO/gno.land/p/arobi/whisper" "$STAGE/p/whisper"
stage "$REPO/gno.land/r/arobi/whisper" "$STAGE/r/whisper"
echo "=== gno lint, staged as deployed ($NAMESPACE, whisper $PKG_VERSION, assurance $ASSURANCE_VERSION), with $("$GNO_BIN" version 2>&1 | head -n 1) ==="
(cd "$STAGE" && "$GNO_BIN" lint ./p/signals ./p/assurance ./p/whisper ./r/whisper)
echo "=== MAINNET TYPE CHECK PASSED ==="
