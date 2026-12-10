// PKGPATH: gno.land/r/tavern/main

// Disputes: frozen timeouts, split proposals, arbiter decisions, withdrawal, refunds.
package main

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/tavern/dropproof"
)

const gnot int64 = 1_000_000

var (
	hour = time.Hour
	day  = 24 * time.Hour

	selfPkg  = "gno.land/r/tavern/dropproof"
	selfAddr = chain.PackageAddress(selfPkg)

	client     = testutils.TestAddress("client")
	freelancer = testutils.TestAddress("freelancer")
	arbiter    = testutils.TestAddress("arbiter")
	stranger   = testutils.TestAddress("stranger")

	fileHash  = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
	fileHash2 = "60303ae22b998861bce3b28f33eec1be758a213c86c93c076dbe9f558c11c752"
)

// pay simulates the ugnot a user sends with their next call: the coins land
// in the realm and OriginSend reports them.
func pay(amount int64) {
	coins := chain.Coins{chain.NewCoin("ugnot", amount)}
	testing.SetOriginSend(coins)
	testing.IssueCoins(selfAddr, coins)
}

// attempt sets the ugnot a call is about to send without moving coins, for
// calls expected to fail (the chain would revert the transfer anyway).
func attempt(amount int64) {
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", amount)})
}

func noPay() {
	testing.SetOriginSend(nil)
}

func advance(d time.Duration) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(d)
	ctx.Height += int64(d / (5 * time.Second))
	testing.SetContext(ctx)
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

// aborts runs f and returns the panic message, or "" if it did not panic.
func aborts(f func()) string {
	r := revive(f)
	if r == nil {
		return ""
	}
	if e, ok := r.(error); ok {
		return e.Error()
	}
	if s, ok := r.(string); ok {
		return s
	}
	return "panic"
}

func mustAbort(t *T, want error, f func()) {
	got := aborts(f)
	if got == "" {
		t.Fatalf("expected abort %q, got none", want.Error())
	}
	if got != want.Error() {
		t.Fatalf("expected abort %q, got %q", want.Error(), got)
	}
}

func mustState(t *T, pid, i int, want string) {
	if got := dropproof.MilestoneState(pid, i); got != want {
		t.Fatalf("project %d milestone %d: state %q, want %q", pid, i, got, want)
	}
}

// checkBooks asserts the realm holds exactly what is still in escrow.
func checkBooks(t *T) {
	if got := balance(selfAddr); got != dropproof.TotalHeld() {
		t.Fatalf("books do not balance: realm holds %d, escrow says %d", got, dropproof.TotalHeld())
	}
}

// T is a tiny stand-in for testing.T: any failure aborts the filetest.
type T struct{ name string }

func (t *T) Fatal(args ...any)              { panic(t.name + ": " + ufmt.Sprint(args...)) }
func (t *T) Fatalf(format string, a ...any) { panic(t.name + ": " + ufmt.Sprintf(format, a...)) }

func mustContain(t *T, s, sub string) {
	if !strings.Contains(s, sub) {
		t.Fatalf("expected %q in:\n%s", sub, s)
	}
}

func main(cur realm) {
	t := &T{"TestDisputes"}
	testing.SetRealm(testing.NewUserRealm(client))
	noPay()
	pid := dropproof.CreateProject(cross(cur), "Mobile app", "", freelancer,
		"Prototype:10000000:7d;Beta:10000000:7d;Launch:10000000:7d;Docs:4000000:7d", "3d", arbiter.String())
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.AcceptProject(cross(cur), pid)
	testing.SetRealm(testing.NewUserRealm(client))
	for i, amount := range []int64{10 * gnot, 10 * gnot, 10 * gnot, 4 * gnot} {
		pay(amount)
		dropproof.FundMilestone(cross(cur), pid, i)
	}
	noPay()
	checkBooks(t)

	// --- Dispute on a submitted milestone freezes the review-window claim.
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.SubmitDeliverable(cross(cur), pid, 0, "proto.apk", fileHash, 9000, "", "")
	testing.SetRealm(testing.NewUserRealm(stranger))
	mustAbort(t, dropproof.ErrNotParty, func() { dropproof.OpenDispute(cross(cur), pid, 0, "spam") })
	testing.SetRealm(testing.NewUserRealm(client))
	dropproof.OpenDispute(cross(cur), pid, 0, "Crashes on start.")
	mustState(t, pid, 0, "disputed")
	advance(10 * day)
	testing.SetRealm(testing.NewUserRealm(freelancer))
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.ClaimAfterReview(cross(cur), pid, 0) })
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.Approve(cross(cur), pid, 0) })
	// Milestone 2 is past its deadline but cannot be reclaimed once disputed.
	dropproof.OpenDispute(cross(cur), pid, 1, "Nothing delivered.")
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.ReclaimAfterDeadline(cross(cur), pid, 1) })

	// --- Splits: one side proposes, only the other can accept.
	mustAbort(t, dropproof.ErrNoOffer, func() { dropproof.AcceptSplit(cross(cur), pid, 0, 0) })
	mustAbort(t, dropproof.ErrBadSplit, func() { dropproof.ProposeSplit(cross(cur), pid, 0, 10*gnot+1) })
	mustAbort(t, dropproof.ErrBadSplit, func() { dropproof.ProposeSplit(cross(cur), pid, 0, -1) })
	dropproof.ProposeSplit(cross(cur), pid, 0, 4*gnot)
	mustAbort(t, dropproof.ErrOwnOffer, func() { dropproof.AcceptSplit(cross(cur), pid, 0, 4*gnot) })
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.ProposeSplit(cross(cur), pid, 0, 7*gnot) // counter-offer replaces it
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrOfferChanged, func() { dropproof.AcceptSplit(cross(cur), pid, 0, 4*gnot) })
	fBefore, cBefore := balance(freelancer), balance(client)
	dropproof.AcceptSplit(cross(cur), pid, 0, 7*gnot)
	mustState(t, pid, 0, "settled")
	if balance(freelancer)-fBefore != 7*gnot || balance(client)-cBefore != 3*gnot {
		t.Fatalf("split paid %d / %d", balance(freelancer)-fBefore, balance(client)-cBefore)
	}
	checkBooks(t)

	// --- The arbiter decides milestone 2; nobody else can.
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrNotArbiter, func() { dropproof.Resolve(cross(cur), pid, 1, 0) })
	testing.SetRealm(testing.NewUserRealm(arbiter))
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.Resolve(cross(cur), pid, 2, 0) })
	cBefore = balance(client)
	dropproof.Resolve(cross(cur), pid, 1, 0)
	mustState(t, pid, 1, "settled")
	if balance(client)-cBefore != 10*gnot {
		t.Fatal("arbiter refund did not reach the client")
	}
	checkBooks(t)

	// --- Withdrawing a dispute restores the state with fresh timers.
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.SubmitDeliverable(cross(cur), pid, 2, "release.aab", fileHash2, 9100, "", "")
	dropproof.OpenDispute(cross(cur), pid, 2, "Client asked for out-of-scope work.")
	advance(5 * day)
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrNotDisputeOpener, func() { dropproof.WithdrawDispute(cross(cur), pid, 2) })
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.WithdrawDispute(cross(cur), pid, 2)
	mustState(t, pid, 2, "submitted")
	// The review window restarted at withdrawal, so the client still has 3 days.
	mustAbort(t, dropproof.ErrTooEarly, func() { dropproof.ClaimAfterReview(cross(cur), pid, 2) })
	testing.SetRealm(testing.NewUserRealm(client))
	dropproof.Approve(cross(cur), pid, 2)

	// --- The freelancer can still refund a disputed milestone.
	dropproof.OpenDispute(cross(cur), pid, 3, "Cancelled scope.")
	testing.SetRealm(testing.NewUserRealm(freelancer))
	cBefore = balance(client)
	dropproof.RefundClient(cross(cur), pid, 3)
	if balance(client)-cBefore != 4*gnot {
		t.Fatal("refund during dispute failed")
	}
	mustContain(t, dropproof.GetProjectJSON(pid), `"status":"completed"`)
	if dropproof.TotalHeld() != 0 {
		t.Fatalf("still held %d", dropproof.TotalHeld())
	}
	checkBooks(t)

	// --- A project without an arbiter has nobody who can Resolve.
	testing.SetRealm(testing.NewUserRealm(client))
	pid2 := dropproof.CreateProject(cross(cur), "No arbiter", "", freelancer, "Only:1000000:1d", "1d", "")
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.AcceptProject(cross(cur), pid2)
	testing.SetRealm(testing.NewUserRealm(client))
	pay(gnot)
	dropproof.FundMilestone(cross(cur), pid2, 0)
	noPay()
	dropproof.OpenDispute(cross(cur), pid2, 0, "stuck")
	testing.SetRealm(testing.NewUserRealm(arbiter))
	mustAbort(t, dropproof.ErrNotArbiter, func() { dropproof.Resolve(cross(cur), pid2, 0, 0) })
	// The money stays locked, and the books still balance.
	if dropproof.TotalHeld() != gnot {
		t.Fatalf("held %d", dropproof.TotalHeld())
	}
	checkBooks(t)
	println("PASS")
}

// Output:
// PASS
