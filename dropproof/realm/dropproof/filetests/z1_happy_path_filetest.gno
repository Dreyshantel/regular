// PKGPATH: gno.land/r/tavern/main

// Full journey: propose, accept, fund, submit, approve, complete.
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
	t := &T{"TestHappyPath"}

	// The client proposes a two-milestone project.
	testing.SetRealm(testing.NewUserRealm(client))
	noPay()
	pid := dropproof.CreateProject(cross(cur), "Brand refresh", "Logo and brand guide for a coffee shop.",
		freelancer, "Logo concepts:5000000:7d;Brand guide:15000000:14d", "3d", "")
	if pid != 1 || dropproof.ProjectCount() != 1 {
		t.Fatalf("project id %d, count %d", pid, dropproof.ProjectCount())
	}
	mustState(t, pid, 0, "pending")
	mustContain(t, dropproof.GetProjectJSON(pid), `"status":"proposed"`)

	// Funding before the freelancer accepts is refused.
	attempt(5 * gnot)
	mustAbort(t, dropproof.ErrNotActive, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	noPay()

	// The freelancer accepts the terms.
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.AcceptProject(cross(cur), pid)
	mustContain(t, dropproof.GetProjectJSON(pid), `"status":"active"`)

	// The client funds milestone 1 with exactly 5 GNOT.
	pay(5 * gnot)
	testing.SetRealm(testing.NewUserRealm(client))
	dropproof.FundMilestone(cross(cur), pid, 0)
	noPay()
	mustState(t, pid, 0, "funded")
	if dropproof.TotalHeld() != 5*gnot {
		t.Fatalf("held %d", dropproof.TotalHeld())
	}
	checkBooks(t)

	// The freelancer submits the file's hash (upper case is accepted).
	advance(2 * day)
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.SubmitDeliverable(cross(cur), pid, 0, "logo-concepts.pdf", strings.ToUpper(fileHash), 48213,
		"https://example.com/share/abc", "Three directions, as discussed.")
	mustState(t, pid, 0, "submitted")
	if dropproof.LatestHash(pid, 0) != fileHash {
		t.Fatalf("hash %q", dropproof.LatestHash(pid, 0))
	}

	// The client approves; the freelancer is paid in the same call.
	before := balance(freelancer)
	testing.SetRealm(testing.NewUserRealm(client))
	dropproof.Approve(cross(cur), pid, 0)
	mustState(t, pid, 0, "released")
	if balance(freelancer)-before != 5*gnot {
		t.Fatalf("freelancer got %d", balance(freelancer)-before)
	}
	checkBooks(t)

	// A second approval of the same milestone fails: no double payment.
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.Approve(cross(cur), pid, 0) })

	// Milestone 2 runs the same way; the project completes.
	pay(15 * gnot)
	dropproof.FundMilestone(cross(cur), pid, 1)
	noPay()
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.SubmitDeliverable(cross(cur), pid, 1, "brand-guide.pdf", fileHash2, 1200000, "", "")
	testing.SetRealm(testing.NewUserRealm(client))
	dropproof.Approve(cross(cur), pid, 1)
	if balance(freelancer)-before != 20*gnot {
		t.Fatalf("freelancer total %d", balance(freelancer)-before)
	}
	if dropproof.TotalHeld() != 0 {
		t.Fatalf("still held %d", dropproof.TotalHeld())
	}
	checkBooks(t)

	js := dropproof.GetProjectJSON(pid)
	mustContain(t, js, `"status":"completed"`)
	mustContain(t, js, `"sha256":"`+fileHash+`"`)
	mustContain(t, js, `"fileName":"brand-guide.pdf"`)
	mustContain(t, js, `"toFreelancer":15000000`)
	for _, kind := range []string{"created", "accepted", "funded", "submitted", "approved", "completed"} {
		mustContain(t, js, `"kind":"`+kind+`"`)
	}

	// Both parties see the project in their list; a stranger does not.
	mustContain(t, dropproof.ListProjectsJSON(client), `"id":1,`)
	mustContain(t, dropproof.ListProjectsJSON(freelancer), `"id":1,`)
	if got := dropproof.ListProjectsJSON(stranger); got != "[]" {
		t.Fatalf("stranger list %s", got)
	}
	mustContain(t, dropproof.StatsJSON(), `"paidOut":20000000`)
	println("PASS")
}

// Output:
// PASS
