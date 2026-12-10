#!/usr/bin/env bash
# Deploy the DropProof realm to a gno.land network.
#
#   ./scripts/deploy.sh <gnokey-key-name> [chain-id] [remote]
#
# The realm goes under the deployer's address namespace,
# gno.land/r/<g1 address>/dropproof, which needs no name registration on
# Onyx. The sources use gno.land/r/tavern/dropproof as a placeholder; this
# script rewrites it in a temporary copy and never edits your files.
#
# Optional environment variables:
#   NAME=dropproof_v2   deploy under another package name (realms are
#                       immutable, so a fix ships under a new path)
#   GNOKEY_HOME=<dir>   use a non-default gnokey keybase
#   GAS_FEE, GAS_WANTED override the defaults below
set -euo pipefail

KEY="${1:?usage: deploy.sh <key-name> [chain-id] [remote]}"
CHAIN_ID="${2:-onyx-1}"
REMOTE="${3:-https://rpc.onyx.testnets.gno.land:443}"
NAME="${NAME:-dropproof}"
GAS_FEE="${GAS_FEE:-10000000ugnot}"
GAS_WANTED="${GAS_WANTED:-200000000}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ADDR="$(gnokey list ${GNOKEY_HOME:+-home "$GNOKEY_HOME"} | awk -v k="$KEY" '$2==k {for(i=1;i<=NF;i++) if ($i=="addr:") {print $(i+1)}}')"
if [[ ! "$ADDR" =~ ^g1[0-9a-z]{38}$ ]]; then
  echo "could not find the address of key '$KEY' (see: gnokey list)" >&2
  exit 1
fi
PKG="gno.land/r/$ADDR/$NAME"
echo "Deploying $PKG on $CHAIN_ID ($REMOTE)"

BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
cp -r "$ROOT/realm/dropproof" "$BUILD/pkg"
# Tests are not needed on chain.
rm -rf "$BUILD/pkg/filetests" "$BUILD/pkg"/*_test.gno
# Rewrite the placeholder module path.
grep -rl "gno.land/r/tavern/dropproof" "$BUILD/pkg" | xargs sed -i.bak "s#gno.land/r/tavern/dropproof#$PKG#g"
find "$BUILD/pkg" -name '*.bak' -delete

gnokey maketx addpkg \
  -pkgpath "$PKG" \
  -pkgdir "$BUILD/pkg" \
  -gas-fee "$GAS_FEE" \
  -gas-wanted "$GAS_WANTED" \
  -chainid "$CHAIN_ID" \
  -remote "$REMOTE" \
  -broadcast \
  ${GNOKEY_HOME:+-home "$GNOKEY_HOME"} \
  "$KEY"

# New packages on Onyx start "inert" until the approvals oracle enables them.
for i in $(seq 1 30); do
  status="$(gnokey query vm/qpkgmeta_json -data "$PKG" -remote "$REMOTE" </dev/null 2>/dev/null | grep -o '"status":"[a-z]*"' || true)"
  echo "    $status"
  [[ "$status" == *live* ]] && break
  sleep 4
done

echo
echo "Done."
echo "  Realm path: $PKG"
echo "  Page:       https://onyx.testnets.gno.land/r/$ADDR/$NAME"
echo "  Set NEXT_PUBLIC_REALM_PATH=$PKG in web/.env.local"
