#!/usr/bin/env bash
# Seed a live demo of Regulars + Backroom: one creator with two fast
# 10-minute tiers (so streaming is visible on camera), a VIP booth, and one
# fan who joins and posts.
#
#   ./scripts/demo.sh <deployer-address> <creator-key> <fan-key> [chain-id] [remote]
#
# Both keys need a few testnet GNOT. Each gnokey call asks for that key's
# password.
set -euo pipefail

DEPLOYER="${1:?usage: demo.sh <deployer-address> <creator-key> <fan-key> [chain-id] [remote]}"
CREATOR_KEY="${2:?creator key name}"
FAN_KEY="${3:?fan key name}"
CHAIN_ID="${4:-onyx-1}"
REMOTE="${5:-https://rpc.onyx.testnets.gno.land:443}"
GAS_FEE="${GAS_FEE:-1000000ugnot}"
GAS_WANTED="${GAS_WANTED:-20000000}"

REG="gno.land/r/$DEPLOYER/regulars"
ROOM="gno.land/r/$DEPLOYER/backroom"
HOME_FLAG=(${GNOKEY_HOME:+-home "$GNOKEY_HOME"})
PW_FLAG=(${PASSWORD_STDIN:+-insecure-password-stdin})

addr_of() {
  gnokey list "${HOME_FLAG[@]}" | awk -v k="$1" '$2==k {for(i=1;i<=NF;i++) if ($i=="addr:") {print $(i+1)}}'
}

call() { # key pkg func [send] -- args...
  local key="$1" pkg="$2" fn="$3" send="$4"; shift 4
  local args=()
  for a in "$@"; do args+=(-args "$a"); done
  echo "--- $fn ($key)"
  gnokey maketx call -pkgpath "$pkg" -func "$fn" "${args[@]}" \
    ${send:+-send "$send"} \
    -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" \
    -chainid "$CHAIN_ID" -remote "$REMOTE" -broadcast "${HOME_FLAG[@]}" "${PW_FLAG[@]}" "$key"
}

CREATOR="$(addr_of "$CREATOR_KEY")"
FAN="$(addr_of "$FAN_KEY")"
[[ -n "$CREATOR" && -n "$FAN" ]] || { echo "unknown key (see gnokey list)" >&2; exit 1; }

call "$CREATOR_KEY" "$REG" Register "" "The Gnome Bard" "Tavern songs, written live on gno.land. Regulars hear them first."
call "$CREATOR_KEY" "$REG" AddTier "" "Regular" "Every new song a day early, and a seat in the backroom." 1000000 10m
call "$CREATOR_KEY" "$REG" AddTier "" "Patron" "Everything above, plus the VIP booth where you pick the next song." 3000000 10m
call "$CREATOR_KEY" "$ROOM" OpenBooth "" 2
call "$CREATOR_KEY" "$ROOM" Say "" "$CREATOR" "Welcome to the backroom, regulars. Requests are open."
# Fan prepays 30 minutes of Regular (3 periods of 1 GNOT).
call "$FAN_KEY" "$REG" Subscribe 3000000ugnot "$CREATOR" 1
call "$FAN_KEY" "$ROOM" Say "" "$CREATOR" "First night here. Play the one about the lost hat!"

WEB="https://onyx.testnets.gno.land"
[[ "$CHAIN_ID" == "onyx-1" ]] || WEB="(your gnoweb)"
echo
echo "Demo ready:"
echo "  Creator page: $WEB/r/$DEPLOYER/regulars:c/$CREATOR"
echo "  Fan page:     $WEB/r/$DEPLOYER/regulars:m/$FAN"
echo "  Backroom:     $WEB/r/$DEPLOYER/backroom:$CREATOR"
