# Regulars

**Memberships for gno.land creators, and a one-line membership check for every other realm.**

Fans prepay a creator in GNOT. The deposit streams to the creator second by second. The creator can claim what has streamed at any time. The fan can cancel at any time and get back what has not streamed yet. While the deposit lasts, the fan is a member, and any realm can ask:

```go
import "gno.land/r/<deployer>/regulars"

if !regulars.IsMember(creator, caller) {
	panic("members only")
}
```

Built for the [Gnome Tavern hackathon](https://dorahacks.io/hackathon/gnome-tavern/detail).

- Live on Onyx testnet: `https://onyx.testnets.gno.land/r/<deployer>/regulars` _(link added after deploy)_
- Demo realm that uses it: `https://onyx.testnets.gno.land/r/<deployer>/backroom`
- Demo video: _(link added after recording; script in [docs/DEMO.md](docs/DEMO.md))_

## Why

Patreon-style memberships are how a lot of creators get paid, but on most chains they are either a monthly pull that users have to trust, or an NFT that never expires. Regulars is neither:

- **No pull payments.** Fans prepay. Nothing is ever taken from a wallet later.
- **Fair both ways.** Money streams by the second. A creator is never owed money they cannot claim, and a fan never pays for time they did not get.
- **Composable.** Membership is a plain function call. Boards, blogs, games, DAOs and chats on gno.land can gate features on it without any integration work, which is what the [Backroom](realm/backroom) demo shows.

## How it works

```
 fan ── Subscribe + 30 GNOT ──▶ ┌──────────────┐ ──▶ Claim (any time) ──▶ creator
                                │   Regulars   │
 fan ◀── Cancel: unstreamed ────│  deposit     │
                                │  streaming   │ ◀── IsMember / HasTier ── any realm
                                └──────────────┘
```

1. A creator calls `Register(name, bio)` and publishes tiers with `AddTier(name, description, price, period)`, for example "Supporter, 5 GNOT every 30d".
2. A fan calls `Subscribe(creator, tierID)` and sends at least one period's price. Sending more buys more time: 15 GNOT on a 5 GNOT/30d tier is 90 days.
3. Every second, `price / period` of the deposit becomes the creator's. `Claim()` pays out everything that has streamed across all of a creator's members.
4. `Renew(creator)` adds time, `Cancel(creator)` refunds the unstreamed part at once. Lapsed memberships simply stop counting; the creator still gets the full deposit.
5. Each membership keeps the price it was bought at. Creators reprice by publishing a new tier and retiring the old one (`RetireTier`), so existing members are never surprised.

## API

### For fans and creators (transactions)

| Function | Who | What |
|---|---|---|
| `Register(name, bio)` | creator | Open a creator page |
| `UpdateProfile(name, bio)` | creator | Change name and bio |
| `AddTier(name, description, price, period) int` | creator | Publish a tier. `price` in ugnot, `period` like `10m`, `12h`, `30d` (1 minute to 366 days). Up to 10 tiers |
| `RetireTier(tierID)` | creator | Stop new sign-ups on a tier; current members keep it |
| `Claim() int64` | creator | Withdraw everything streamed so far |
| `Subscribe(creator, tierID)` + ugnot | fan | Join a tier; deposit must cover one period |
| `Renew(creator)` + ugnot | fan | Add time at the membership's original price |
| `Cancel(creator) int64` | fan | Leave now and get the unstreamed part back |

### For other realms (plain reads, no `cross` needed)

| Function | Returns |
|---|---|
| `IsMember(creator, member) bool` | Has any active tier |
| `HasTier(creator, member, tierID) bool` | Has this tier, or any tier that costs at least as much per day ("VIP and up") |
| `GetMembership(creator, member) (Membership, bool)` | Tier, paid-until time, refundable amount |
| `MemberCount(creator) int` | Active members |
| `Claimable(creator) int64` | What the creator could claim now |
| `IsCreator(addr)`, `CreatorName(addr)`, `TierCount(creator)`, `RealmPath()` | Helpers for building UIs |

All errors are exported (`ErrNotMember`, `ErrUnderpaid`, …) so callers can match them.

### Events

`CreatorRegistered`, `TierAdded`, `TierRetired`, `Subscribed`, `Renewed`, `Cancelled`, `Claimed`, for indexers and notifications.

## The Backroom demo

[`realm/backroom`](realm/backroom) gives every Regulars creator a members-only wall. Anyone can read it. Only the creator's active members can post, and the creator can open a VIP booth for one tier and up. The whole access check is:

```go
if caller != creator && !regulars.IsMember(creator, caller) {
	panic(ErrNotRegular)
}
```

When a membership is cancelled or runs out, the door closes on the next call. No hooks, no syncing.

## Payment math and safety

- **Streaming:** `accrued = price × elapsed / period`, capped at the deposit, computed with a 128-bit intermediate (`math/bits`) so it cannot overflow. A membership ends at `start + deposit × period / price`; from that instant the creator is owed the whole deposit.
- **Rebasing on renew:** a renewal settles what has streamed to the creator, then restarts the clock with the unstreamed remainder plus the new payment, so the price never changes mid-way.
- **Books always balance.** The realm holds exactly the sum of unstreamed deposits plus what creators have not claimed. Tests check this after every step of a 300-step random run with six fans, three tiers and odd prices, and check that every ugnot paid in ends up with the creator or back with a fan.
- **No spoofed payments.** Paying functions accept only direct user calls (`cur.Previous().IsUserCall()`), because `OriginSend` only describes coins that reached this realm when the user called it directly. Only `ugnot` is accepted.
- **Bounded input.** Prices and deposits are capped at 1 billion GNOT, names at 64 bytes, bios at 1,000 bytes, and all user text is escaped before it is rendered as Markdown.

## Run the tests

You need the `gno` tool ([install guide](https://docs.gno.land/builders/install)).

```sh
cd realm
gno test ./... -v
```

The unit tests cover the math (`math_test.gno`). The filetests in `realm/regulars/filetests` run the full flows as real user calls: lifecycle, expiry, renewals, repricing, tier checks, every rejection, the 300-step conservation run, and the pages. `realm/backroom/filetests` covers the gating.

## Deploy

Packages deploy under your address namespace (`gno.land/r/<your-address>/...`), which needs no registration. The sources use `gno.land/r/tavern/...` as a placeholder that the script rewrites.

```sh
# Needs gnokey and a key with some testnet GNOT (faucet: https://faucet.gno.land)
./scripts/deploy.sh mykey             # Onyx testnet (onyx-1) by default
```

On Onyx, new packages start inert for a few seconds until the network's approver enables them; the script waits for that. Deploying both packages uses about 63 million gas and locks roughly 8 GNOT of storage deposit, so have 20 GNOT or more on the key.

To fill the live pages for a demo (a creator with two 10-minute tiers, a VIP booth and a fan who has joined and posted):

```sh
./scripts/demo.sh <deployer-address> <creator-key> <fan-key>
```

The deploy and demo scripts were run end to end against a local `gnoland` node on v1.8.1-rc.1, the version Onyx runs.

## Try it on gnoweb

1. Open your creator page: `Register` on the realm's help page.
2. Add a tier, for example `AddTier("Supporter", "Early access", 5000000, "30d")`. For a quick demo use a `10m` period and watch the balance stream.
3. From another account, open your creator page and click **Join**.
4. Post in the Backroom from the member account, then from a non-member account to see it refused.
5. `Claim` as the creator, `Cancel` as the fan, and compare balances.

## Layout

```
realm/
  regulars/      the membership realm (+ math, render, tests)
  backroom/      demo realm gated by regulars.IsMember
scripts/
  deploy.sh      deploy both to a network under your address
  demo.sh        seed a creator, tiers and a fan for a live demo
docs/
  DEMO.md        demo video script
  SUBMISSION.md  hackathon write-up
```

## License

MIT
