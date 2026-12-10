# DropProof realm

`dropproof/` is the Gno realm: milestone escrow with SHA-256 delivery proofs.
See `../docs/realm-design.md` for the state model, functions and security model.

## Run the tests

The tests need gno v1.8.1 (the version Onyx runs) and the `gno.land/p/nt`
packages the realm imports. `gno test` downloads those from rpc.gno.land the
first time; if that host is unreachable, copy `examples/gno.land/p/nt` from
the gno repo next to this folder (anywhere under the directory holding
`gnowork.toml`).

```sh
# In WSL / Linux / macOS, from this folder:
gno test -v ./dropproof
```

`util_test.gno` covers parsing and encoding. The `filetests/` run whole user
journeys: each sets the calling user with `testing.SetRealm`, simulates the
coins sent with a call with `testing.SetOriginSend` + `testing.IssueCoins`,
and checks real balances moved by the realm's banker.
