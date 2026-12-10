# Realm design

The `dropproof` realm is the single source of truth for every project,
milestone and payment. It holds escrowed GNOT in its own address and is the
only thing that can move it. Source: `realm/dropproof/`.

Deployed path: `gno.land/r/<deployer address>/dropproof` (the sources use the
placeholder `gno.land/r/tavern/dropproof`; `scripts/deploy.sh` rewrites it).

## State model

| Variable | Type | Holds |
| --- | --- | --- |
| `projects` | `avl.Tree` | zero-padded project ID → `*Project` |
| `byAddress` | `avl.Tree` | address → `[]int` IDs where it is client, freelancer or arbiter |
| `nextID` | `int` | next project ID (IDs start at 1) |
| `totalHeld` | `int64` | ugnot currently in escrow; always equals the realm's balance |
| `totalPaid` | `int64` | ugnot paid out over the realm's lifetime |

`Project`: ID, Title, Description, Client, Freelancer, Arbiter (optional),
ReviewWindow, Status, CreatedAt, AcceptedAt, Milestones, Events.

`Milestone`: Index (0-based), Title, Amount (ugnot), Deadline (time to
deliver once funded), State, FundedAt, DueAt, ReviewEndsAt, Revisions,
Submissions, Dispute, ToFreelancer, ToClient, ClosedAt.

`Submission`: FileName, SHA256 (64 lowercase hex), Size, Reference, Note,
SubmittedAt, Height.

`Event`: Seq, Kind, Actor, Milestone (-1 for project events), Amount, Detail,
Time, Height. The newest 200 events per project are kept.

## Project status

`proposed` → `active` when the freelancer calls `AcceptProject`.
`proposed` → `cancelled` when either side calls `CancelProject`.
`active` → `completed` automatically once every milestone is final.

## Milestone states

```
pending --FundMilestone--> funded --SubmitDeliverable--> submitted --Approve / ClaimAfterReview--> released
                             ^                              |
                             +------- RequestChanges -------+
funded --ReclaimAfterDeadline / RefundClient--> refunded
submitted --RefundClient--> refunded
funded | submitted --OpenDispute--> disputed --AcceptSplit / Resolve--> settled
disputed --RefundClient--> refunded
disputed --WithdrawDispute--> previous state, with fresh timers
```

`released`, `refunded` and `settled` are final.

## Functions

Writes (each takes `cur realm` and is called by a transaction):

| Function | Caller | Requires | Effect |
| --- | --- | --- | --- |
| `CreateProject(title, description, freelancer, milestones, reviewWindow, arbiter) int` | anyone (becomes client) | valid inputs; 3 distinct parties | new `proposed` project |
| `AcceptProject(id)` | freelancer | `proposed` | `active`; terms frozen |
| `CancelProject(id)` | client or freelancer | `proposed` | `cancelled` |
| `FundMilestone(id, i)` | client, direct user call | project `active`, milestone `pending`, sent exactly `Amount` ugnot | `funded`; `DueAt = now + Deadline` |
| `SubmitDeliverable(id, i, fileName, sha256, size, reference, note)` | freelancer | `funded` | `submitted`; `ReviewEndsAt = now + ReviewWindow` |
| `RequestChanges(id, i, reason)` | client | `submitted`, fewer than 3 revisions | `funded`; new `DueAt` |
| `Approve(id, i)` | client | `submitted` | `released`; full amount to freelancer |
| `ClaimAfterReview(id, i)` | freelancer | `submitted`, `now ≥ ReviewEndsAt` | `released` |
| `ReclaimAfterDeadline(id, i)` | client | `funded`, `now ≥ DueAt` | `refunded`; full amount to client |
| `RefundClient(id, i)` | freelancer | `funded`, `submitted` or `disputed` | `refunded` |
| `OpenDispute(id, i, reason)` | client or freelancer | `funded` or `submitted` | `disputed`; timers frozen |
| `WithdrawDispute(id, i)` | whoever opened it | `disputed` | previous state, timers restarted |
| `ProposeSplit(id, i, toFreelancer)` | client or freelancer | `disputed`, 0 ≤ split ≤ amount | offer recorded (replaces any earlier one) |
| `AcceptSplit(id, i, toFreelancer)` | the side that did not propose | `disputed`, offer exists and matches | `settled`; both sides paid |
| `Resolve(id, i, toFreelancer)` | the named arbiter | `disputed` | `settled`; both sides paid |

Milestones are passed to `CreateProject` as one string so a project is
created with a single signature: `title:amount:deadline;...`, up to 10
entries, amounts in ugnot, deadlines like `30m`, `36h`, `7d`. The review
window uses the same duration format. Minimums are 10 minutes so the
timeouts can be shown live on testnet; the app suggests days.

Reads (plain functions; free via `vm/qeval`, importable by other realms):
`ProjectCount()`, `TotalHeld()`, `MilestoneState(id, i)`,
`LatestHash(id, i)`, `GetProjectJSON(id)`, `ListProjectsJSON(addr)`,
`StatsJSON()`, and `Render(path)` for gnoweb (`""` and `p/<id>`).

JSON uses camelCase keys, amounts in ugnot and times in Unix seconds
(0 = not set).

## Payment handling

Coins sent with a transaction's `send` field are credited to the realm's
address before the function runs. `FundMilestone` reads them with
`chain/runtime/unsafe.OriginSend()` and accepts the call only when:

- `cur.Previous().IsUserCall()` is true, so the coins in `OriginSend` were
  really sent by this caller and not by a user further up a call chain;
- exactly one coin was sent, its denom is `ugnot`, and its amount equals the
  milestone amount.

Any failed check panics, which reverts the whole transaction including the
coin transfer. Payouts use `banker.NewBanker(banker.BankerTypeRealmSend, cur)`
from the realm's own address.

## Security considerations

- **Authorization**: every write compares `cur.Previous().Address()` with the
  stored client, freelancer or arbiter. There is no admin, owner or upgrade
  key, and no function that sends funds anywhere but to the two parties.
- **No double payout**: `close()` sets the final state and the payout
  amounts before calling the banker, and every payout function first
  requires a non-final state.
- **Accounting**: payouts always total exactly the milestone amount
  (`toFreelancer + toClient = Amount`); tests assert after every step that
  the realm's balance equals `TotalHeld()`.
- **No re-entrancy surface**: the banker transfers coins without running
  code at the recipient.
- **Frozen terms**: funding is impossible until the freelancer accepts, and
  nothing about the parties or amounts can change afterwards.
- **Distinct parties**: client, freelancer and arbiter must differ.
- **Disputes are explicit**: a dispute freezes both timeouts. Disputed funds
  move only by an accepted split, the agreed arbiter, a freelancer refund,
  or withdrawal by the opener. With none of these, they stay locked; no
  default ever picks a winner.
- **Accepting a split repeats the amount**, so an offer replaced at the last
  moment cannot be accepted by mistake.
- **Input limits**: title 80, description 2000, reason 500, file name 200,
  reference 500, note 1000 bytes; control characters other than newline and
  tab are rejected; hashes must be 64 hex characters; at most 10 milestones,
  3 change requests and 200 retained events per project.
- **Public data**: everything in the realm is public. Titles, descriptions
  and file names should not contain secrets; files never go on chain.
- **Immutability**: a deployed realm cannot be changed. A fix ships under a
  new path (`NAME=dropproof_v2 ./scripts/deploy.sh ...`); projects in the old
  realm finish there.

## What the hash proves

The recorded SHA-256 proves that a file the client holds is byte-for-byte
the file the freelancer submitted, at a known block height and time. It does
not prove the work meets the client's requirements.
