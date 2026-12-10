#!/usr/bin/env bash
# Run one real DropProof journey against a deployed realm with two keys:
# create -> accept -> fund -> submit -> verify -> approve.
#
#   ./scripts/smoke.sh <realm-path> <client-key> <freelancer-key> [file]
#
# Both keys need testnet GNOT (faucet.gno.land). The client key pays
# 1 GNOT into escrow, which the freelancer key receives at the end.
# Every step is a real transaction; nothing is simulated. Each gnokey call
# asks for that key's password.
set -euo pipefail

PKG="${1:?usage: smoke.sh <realm-path> <client-key> <freelancer-key> [file]}"
CLIENT_KEY="${2:?client key name}"
FREELANCER_KEY="${3:?freelancer key name}"
FILE="${4:-$0}"
CHAIN_ID="${CHAIN_ID:-onyx-1}"
REMOTE="${REMOTE:-https://rpc.onyx.testnets.gno.land:443}"
GAS_FEE="${GAS_FEE:-2000000ugnot}"
GAS_WANTED="${GAS_WANTED:-50000000}"
AMOUNT=1000000 # 1 GNOT

addr_of() {
  gnokey list ${GNOKEY_HOME:+-home "$GNOKEY_HOME"} | awk -v k="$1" '$2==k {for(i=1;i<=NF;i++) if ($i=="addr:") {print $(i+1)}}'
}

call() { # call <key> <func> [--send amount] args...
  local key="$1" fn="$2"; shift 2
  local send=()
  if [[ "${1:-}" == "--send" ]]; then send=(-send "$2"); shift 2; fi
  local args=()
  for a in "$@"; do args+=(-args "$a"); done
  echo "--- $fn (as $key)"
  gnokey maketx call -pkgpath "$PKG" -func "$fn" "${args[@]}" "${send[@]}" \
    -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" \
    -chainid "$CHAIN_ID" -remote "$REMOTE" -broadcast \
    ${GNOKEY_HOME:+-home "$GNOKEY_HOME"} "$key"
}

qeval() {
  gnokey query vm/qeval -remote "$REMOTE" -data "$PKG.$1" </dev/null
}

FREELANCER="$(addr_of "$FREELANCER_KEY")"
[[ "$FREELANCER" =~ ^g1 ]] || { echo "unknown key $FREELANCER_KEY" >&2; exit 1; }

# sha256sum (Linux, Git Bash) or shasum (macOS).
if command -v sha256sum >/dev/null; then
  HASH="$(sha256sum "$FILE" | cut -d' ' -f1)"
else
  HASH="$(shasum -a 256 "$FILE" | cut -d' ' -f1)"
fi
SIZE="$(wc -c < "$FILE" | tr -d ' ')"
NAME="$(basename "$FILE")"

call "$CLIENT_KEY" CreateProject "Smoke test $(date -u +%Y-%m-%dT%H:%MZ)" "Created by scripts/smoke.sh" \
  "$FREELANCER" "Smoke milestone:$AMOUNT:1d" "1d" ""
ID="$(qeval 'ProjectCount()' | grep -o '([0-9]* int)' | grep -o '[0-9]*')"
echo "    project id: $ID"

call "$FREELANCER_KEY" AcceptProject "$ID"
call "$CLIENT_KEY" FundMilestone --send "${AMOUNT}ugnot" "$ID" 0
call "$FREELANCER_KEY" SubmitDeliverable "$ID" 0 "$NAME" "$HASH" "$SIZE" "" "smoke test"

ONCHAIN="$(qeval "LatestHash($ID,0)" | grep -o '[0-9a-f]\{64\}' || true)"
if [[ "$ONCHAIN" == "$HASH" ]]; then
  echo "    verify: local file matches the on-chain hash $HASH"
else
  echo "    verify FAILED: local $HASH, on chain '$ONCHAIN'" >&2
  exit 1
fi

call "$CLIENT_KEY" Approve "$ID" 0
STATE="$(qeval "MilestoneState($ID,0)")"
echo "    milestone state: $STATE"
[[ "$STATE" == *released* ]] || { echo "expected released" >&2; exit 1; }
echo
echo "Smoke test passed. Project $ID: https://onyx.testnets.gno.land${PKG#gno.land}:p/$ID"
