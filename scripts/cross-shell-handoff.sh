#!/usr/bin/env bash
# Cross-shell encrypted handoff round-trip — issue #1, "Agent Bus".
#
#   scripts/cross-shell-handoff.sh
#
# Seals a peer_handoff packet with bridge/whisper-agent-bus.mjs, then opens the
# SAME envelope from a second shell (Windows PowerShell) and, when docker is
# available, from a Linux container. Asserts the payload survives both, and that
# a tampered envelope is refused before any plaintext is released.
#
# Works from git-bash on Windows and from any POSIX shell on Linux/macOS. The
# PowerShell leg is skipped when neither powershell.exe nor pwsh.exe exists, and
# the Linux leg when docker is absent — the script says which legs ran.
#
# Env: LINUX_IMAGE (default node:22-bookworm-slim), WORK (default: mktemp -d).

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# node and git reject an MSYS /c/... path; PowerShell wants a Windows one.
REPO_M="$(cygpath -m "$REPO" 2>/dev/null || echo "$REPO")"
REPO_W="$(cygpath -w "$REPO" 2>/dev/null || echo "$REPO")"
WORK="${WORK:-$(mktemp -d)}"
WORK_M="$(cygpath -m "$WORK" 2>/dev/null || echo "$WORK")"
WORK_W="$(cygpath -w "$WORK" 2>/dev/null || echo "$WORK")"
LINUX_IMAGE="${LINUX_IMAGE:-node:22-bookworm-slim}"
BUS="$REPO_M/bridge/whisper-agent-bus.mjs"

command -v node >/dev/null 2>&1 || { echo "node is required" >&2; exit 1; }
[ -f "$BUS" ] || { echo "run this from an arobi-whisper checkout" >&2; exit 1; }

PACKET="$WORK/packet.json"
ENVELOPE="$WORK/envelope.json"
TAMPERED="$WORK/envelope-tampered.json"

echo "work dir: $WORK"
echo
echo "== recipient keypair =="
node "$BUS" keygen > "$WORK/keys.json"
PUB="$(grep -o '"encPubHex": "[0-9a-f]*"' "$WORK/keys.json" | grep -o '[0-9a-f]\{64\}')"
PRIV="$(grep -o '"encPrivHex": "[0-9a-f]*"' "$WORK/keys.json" | grep -o '[0-9a-f]\{64\}')"
[ -n "$PUB" ] && [ -n "$PRIV" ] || { echo "keygen output not understood" >&2; exit 1; }
echo "  pub ${PUB:0:16}..."

echo
echo "== packet =="
cat > "$PACKET" <<'JSON'
{
  "kind": "peer_handoff",
  "fromHarness": "gnosh.ai",
  "fromAgentId": "gnosh-ops-agent",
  "toHarness": "ullumii",
  "toAgentId": "ullumii-coordinator",
  "todoPath": "audit/alpha",
  "planDigestHex": "b9bb8e2f0b2a4c1e9f7d3a5c6e8f0a2b4c6d8e0f1a3b5c7d9e1f3a5b7c9d1e3f",
  "evidenceRootHex": "ced587a8c4d78b1d4bf00d36ba4f7a98076643f487489b233b78ddee2abb9eb6",
  "payload": { "action": "rebalance", "target": "pool:gnot-usdc", "budgetUgnot": 500 }
}
JSON
echo "  $PACKET"

echo
echo "== seal (bash) =="
node "$BUS" seal "$PUB" "$WORK_M/packet.json" > "$ENVELOPE"
echo "  envelope: $(wc -c < "$ENVELOPE") bytes"

LEGS=()

# --- second shell: Windows PowerShell -------------------------------------
if command -v pwsh >/dev/null 2>&1; then
  PS=pwsh
elif command -v powershell >/dev/null 2>&1; then
  PS=powershell
else
  PS=""
fi

if [ -n "$PS" ]; then
  echo
  echo "== open ($PS) =="
  "$PS" -NoProfile -ExecutionPolicy Bypass \
    -File "$REPO_W/scripts/cross-shell-handoff-open.ps1" \
    -Repo "$REPO_W" -Priv "$PRIV" -Envelope "$WORK_W/envelope.json" \
    -Out "$WORK_W/opened-pwsh.json"
  LEGS+=("powershell")
else
  echo
  echo "== open (powershell) == skipped: neither powershell nor pwsh on PATH"
fi

# --- second OS: Linux container -------------------------------------------
if command -v docker >/dev/null 2>&1; then
  echo
  echo "== open (linux: $LINUX_IMAGE) =="
  docker run --rm \
    -v "$REPO_M:/src" -v "$WORK_M:/work" -w /src "$LINUX_IMAGE" \
    node bridge/whisper-agent-bus.mjs open "$PRIV" /work/envelope.json \
    > "$WORK/opened-linux.json"
  LEGS+=("linux")
else
  echo
  echo "== open (linux) == skipped: docker not found"
fi

# --- tamper must be refused ------------------------------------------------
echo
echo "== tamper rejection =="
node -e '
const fs = require("fs");
const [src, dst] = process.argv.slice(1);
const env = JSON.parse(fs.readFileSync(src, "utf8"));
const c = env.ciphertextB64;
const i = Math.floor(c.length / 2);
env.ciphertextB64 = c.slice(0, i) + (c[i] === "A" ? "B" : "A") + c.slice(i + 1);
fs.writeFileSync(dst, JSON.stringify(env));
' "$WORK_M/envelope.json" "$WORK_M/envelope-tampered.json"

if node "$BUS" open "$PRIV" "$WORK_M/envelope-tampered.json" > /dev/null 2> "$WORK/tamper.err"; then
  echo "  FAIL: a tampered envelope opened" >&2
  exit 1
fi
grep -q "commitment mismatch" "$WORK/tamper.err" || {
  echo "  FAIL: refused for an unexpected reason" >&2
  cat "$WORK/tamper.err" >&2
  exit 1
}
echo "  refused before decryption: $(grep -o 'commitment mismatch.*' "$WORK/tamper.err" | head -1)"

# --- payload must survive every leg ----------------------------------------
echo
echo "== payload equality =="
node -e '
const fs = require("fs");
const work = process.argv[1];
const pkt = JSON.parse(fs.readFileSync(work + "/packet.json", "utf8"));
const expected = JSON.stringify(pkt.payload);
let checked = 0;
for (const f of ["opened-pwsh.json", "opened-linux.json"]) {
  if (!fs.existsSync(work + "/" + f)) continue;
  const opened = JSON.parse(fs.readFileSync(work + "/" + f, "utf8"));
  const got = JSON.stringify(opened.payload);
  if (got !== expected) {
    console.log("  DIFF  " + f + "  " + got);
    process.exit(1);
  }
  console.log("  MATCH " + f + "  " + got);
  checked++;
}
if (checked === 0) {
  console.log("  no second-shell leg ran; nothing to compare");
  process.exit(1);
}
' "$WORK_M"

echo
echo "round-trip OK — legs: bash (seal) -> ${LEGS[*]}"
echo "artifacts: $WORK"
