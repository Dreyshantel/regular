#!/usr/bin/env bash
# Deploy Regulars and the Backroom demo to a gno.land network.
#
#   ./scripts/deploy.sh <gnokey-key-name> [chain-id] [remote]
#
# Packages go under the deployer's address namespace, e.g.
# gno.land/r/g1abc.../regulars, which needs no registration. The sources use
# gno.land/r/tavern/... as a placeholder; this script rewrites it.
set -euo pipefail

KEY="${1:?usage: deploy.sh <key-name> [chain-id] [remote]}"
CHAIN_ID="${2:-onyx-1}"
REMOTE="${3:-https://rpc.onyx.testnets.gno.land:443}"
GAS_FEE="${GAS_FEE:-5000000ugnot}"
GAS_WANTED="${GAS_WANTED:-100000000}"
# Optional: GNOKEY_HOME=<dir> for a non-default keybase, PASSWORD_STDIN=1 to
# read the key password from stdin (for CI; interactive use prompts instead).

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ADDR="$(gnokey list ${GNOKEY_HOME:+-home "$GNOKEY_HOME"} | awk -v k="$KEY" '$2==k {for(i=1;i<=NF;i++) if ($i=="addr:") {print $(i+1)}}')"
if [[ ! "$ADDR" =~ ^g1[0-9a-z]{38}$ ]]; then
  echo "could not find the address of key '$KEY' (see: gnokey list)" >&2
  exit 1
fi
NS="gno.land/r/$ADDR"
echo "Deploying to $NS on $CHAIN_ID ($REMOTE)"

BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
cp -r "$ROOT/realm/regulars" "$ROOT/realm/backroom" "$BUILD/"
# Rewrite the placeholder namespace in module paths, imports and filetests.
grep -rl "gno.land/r/tavern/" "$BUILD" | xargs sed -i.bak "s#gno.land/r/tavern/#$NS/#g"
find "$BUILD" -name '*.bak' -delete
# Filetests are not needed on chain.
rm -rf "$BUILD/regulars/filetests" "$BUILD/backroom/filetests"

for pkg in ${PKGS:-regulars backroom}; do
  echo "--- addpkg $NS/$pkg"
  gnokey maketx addpkg \
    -pkgpath "$NS/$pkg" \
    -pkgdir "$BUILD/$pkg" \
    -gas-fee "$GAS_FEE" \
    -gas-wanted "$GAS_WANTED" \
    -chainid "$CHAIN_ID" \
    -remote "$REMOTE" \
    -broadcast \
    ${GNOKEY_HOME:+-home "$GNOKEY_HOME"} \
    ${PASSWORD_STDIN:+-insecure-password-stdin} \
    "$KEY"
  # New packages on onyx start "inert" until the approvals oracle enables them.
  for i in $(seq 1 30); do
    status="$(gnokey query vm/qpkgmeta_json -data "$NS/$pkg" -remote "$REMOTE" </dev/null 2>/dev/null | grep -o '"status":"[a-z]*"' || true)"
    echo "    $status"
    [[ "$status" == *live* ]] && break
    sleep 4
  done
done

echo
echo "Done. Pages:"
echo "  https://onyx.testnets.gno.land/r/$ADDR/regulars"
echo "  https://onyx.testnets.gno.land/r/$ADDR/backroom"
