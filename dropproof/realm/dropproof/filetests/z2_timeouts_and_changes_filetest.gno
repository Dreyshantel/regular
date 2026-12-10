// PKGPATH: gno.land/r/tavern/main

// Changes requested, review-window claim, deadline reclaim, voluntary refund, revision cap.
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
	t := &T{"TestTimeoutsAndChanges"}
	testing.SetRealm(testing.NewUserRealm(client))
	noPay()
	pid := dropproof.CreateProject(cross(cur), "Landing page", "", freelancer,
		"Design:10000000:5d;Build:20000000:10d;Copy:3000000:2d", "2d", "")
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.AcceptProject(cross(cur), pid)

	testing.SetRealm(testing.NewUserRealm(client))
	pay(10 * gnot)
	dropproof.FundMilestone(cross(cur), pid, 0)
	pay(20 * gnot)
	dropproof.FundMilestone(cross(cur), pid, 1)
	pay(3 * gnot)
	dropproof.FundMilestone(cross(cur), pid, 2)
	noPay()
	checkBooks(t)

	// --- Changes requested: back to funded with a fresh deadline.
	advance(4 * day)
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.SubmitDeliverable(cross(cur), pid, 0, "design-v1.fig", fileHash, 100, "", "")
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrBadReason, func() { dropproof.RequestChanges(cross(cur), pid, 0, "  ") })
	dropproof.RequestChanges(cross(cur), pid, 0, "Make the header darker.")
	mustState(t, pid, 0, "funded")
	// The old deadline (day 5) has passed by day 6, but the new one has not.
	advance(2 * day)
	mustAbort(t, dropproof.ErrTooEarly, func() { dropproof.ReclaimAfterDeadline(cross(cur), pid, 0) })
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.SubmitDeliverable(cross(cur), pid, 0, "design-v2.fig", fileHash2, 120, "", "Darker header.")
	if dropproof.LatestHash(pid, 0) != fileHash2 {
		t.Fatal("latest hash should be v2")
	}
	mustContain(t, dropproof.GetProjectJSON(pid), `"revisions":1`)

	// --- Client goes silent: the freelancer can claim after the review window.
	mustAbort(t, dropproof.ErrTooEarly, func() { dropproof.ClaimAfterReview(cross(cur), pid, 0) })
	advance(2*day - time.Second)
	mustAbort(t, dropproof.ErrTooEarly, func() { dropproof.ClaimAfterReview(cross(cur), pid, 0) })
	advance(time.Second)
	// Only the freelancer can claim.
	testing.SetRealm(testing.NewUserRealm(stranger))
	mustAbort(t, dropproof.ErrNotFreelancer, func() { dropproof.ClaimAfterReview(cross(cur), pid, 0) })
	testing.SetRealm(testing.NewUserRealm(freelancer))
	before := balance(freelancer)
	dropproof.ClaimAfterReview(cross(cur), pid, 0)
	mustState(t, pid, 0, "released")
	if balance(freelancer)-before != 10*gnot {
		t.Fatal("freelancer not paid after review window")
	}
	checkBooks(t)

	// --- Freelancer goes silent: the client reclaims after the deadline.
	// Milestone 3 (2d deadline) was funded 8 days ago.
	testing.SetRealm(testing.NewUserRealm(freelancer))
	mustAbort(t, dropproof.ErrNotClient, func() { dropproof.ReclaimAfterDeadline(cross(cur), pid, 2) })
	testing.SetRealm(testing.NewUserRealm(client))
	cBefore := balance(client)
	dropproof.ReclaimAfterDeadline(cross(cur), pid, 2)
	mustState(t, pid, 2, "refunded")
	if balance(client)-cBefore != 3*gnot {
		t.Fatal("client not refunded")
	}
	// A submitted milestone cannot be reclaimed, even late.
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.SubmitDeliverable(cross(cur), pid, 1, "site.zip", fileHash, 5000, "", "")
	advance(30 * day)
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.ReclaimAfterDeadline(cross(cur), pid, 1) })

	// --- The freelancer may refund at any point before payment.
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrNotFreelancer, func() { dropproof.RefundClient(cross(cur), pid, 1) })
	testing.SetRealm(testing.NewUserRealm(freelancer))
	cBefore = balance(client)
	dropproof.RefundClient(cross(cur), pid, 1)
	if balance(client)-cBefore != 20*gnot {
		t.Fatal("refund did not reach the client")
	}
	mustContain(t, dropproof.GetProjectJSON(pid), `"status":"completed"`)
	if dropproof.TotalHeld() != 0 {
		t.Fatalf("still held %d", dropproof.TotalHeld())
	}
	checkBooks(t)

	// --- Revisions are capped at 3 per milestone.
	testing.SetRealm(testing.NewUserRealm(client))
	pid2 := dropproof.CreateProject(cross(cur), "Revisions", "", freelancer, "Only:1000000:1d", "1d", "")
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.AcceptProject(cross(cur), pid2)
	testing.SetRealm(testing.NewUserRealm(client))
	pay(gnot)
	dropproof.FundMilestone(cross(cur), pid2, 0)
	noPay()
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(freelancer))
		dropproof.SubmitDeliverable(cross(cur), pid2, 0, "f.txt", fileHash, 1, "", "")
		testing.SetRealm(testing.NewUserRealm(client))
		dropproof.RequestChanges(cross(cur), pid2, 0, "again")
	}
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.SubmitDeliverable(cross(cur), pid2, 0, "f.txt", fileHash, 1, "", "")
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrTooManyRevisions, func() { dropproof.RequestChanges(cross(cur), pid2, 0, "again") })
	dropproof.Approve(cross(cur), pid2, 0)
	checkBooks(t)
	println("PASS")
}

// Output:
// PASS
