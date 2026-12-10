# DoraHacks submission text

**Project name:** Regulars

**One-liner:** Memberships for gno.land creators that stream payments by the second, plus a one-line `IsMember` check any realm can import.

**Description**

Regulars is an on-chain membership layer for gno.land. Creators publish tiers ("Patron: 3 GNOT every 30 days"). Fans prepay any amount. The deposit streams to the creator every second: the creator can claim what has streamed at any time, and the fan can cancel at any time to get back what has not streamed yet. Nobody's wallet is ever pulled from, and nobody pays for time they did not get.

The key piece is composability. Any realm can gate features with one import:

```go
if !regulars.IsMember(creator, caller) { panic("members only") }
```

`HasTier` handles "VIP and above", and `GetMembership` gives the paid-until time. To show it, we built **Backroom**, a members-only wall for every creator: anyone can read it, only active members can post, and a VIP booth is open only to higher tiers. When a membership lapses or is cancelled, the door closes on the next call.

**Technical highlights**
- Streaming payout math with a 128-bit intermediate (`math/bits`) so it can never overflow; memberships keep the price they were bought at.
- The realm always holds exactly what it owes. A 300-step randomized test with six fans and odd prices checks that invariant after every step, and that every ugnot paid in reaches the creator or goes back to a fan.
- Payments only from direct user calls (`IsUserCall`), ugnot only, bounded inputs, escaped user text in Markdown.
- Events for every action (`Subscribed`, `Claimed`, `Cancelled`, …) for indexers.
- gnoweb pages for creators, members and the Backroom, with one-click transaction links.

**Links**
- GitHub: https://github.com/Dreyshantel/regular
- Live on Onyx: https://onyx.testnets.gno.land/r/<D>/regulars
- Demo realm: https://onyx.testnets.gno.land/r/<D>/backroom
- Demo video: <link>

**Why it matters for the ecosystem:** Regulars is a building block. Every project that imports it gets paying supporters and member-only features for free, which is exactly the kind of reuse the retention prize rewards.
