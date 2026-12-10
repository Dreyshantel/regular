// PKGPATH: gno.land/r/tavern/main

// Authorization, input validation, payment checks and safe rendering.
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
	t := &T{"TestRejections"}
	testing.SetRealm(testing.NewUserRealm(client))
	noPay()

	// --- Bad project inputs.
	mustAbort(t, dropproof.ErrSameParty, func() {
		dropproof.CreateProject(cross(cur), "x", "", client, "a:1:1d", "1d", "")
	})
	mustAbort(t, dropproof.ErrSameParty, func() {
		dropproof.CreateProject(cross(cur), "x", "", freelancer, "a:1:1d", "1d", freelancer.String())
	})
	mustAbort(t, dropproof.ErrBadFreelancer, func() {
		dropproof.CreateProject(cross(cur), "x", "", address("g1notanaddress"), "a:1:1d", "1d", "")
	})
	mustAbort(t, dropproof.ErrBadArbiter, func() {
		dropproof.CreateProject(cross(cur), "x", "", freelancer, "a:1:1d", "1d", "nope")
	})
	mustAbort(t, dropproof.ErrBadTitle, func() {
		dropproof.CreateProject(cross(cur), "   ", "", freelancer, "a:1:1d", "1d", "")
	})
	mustAbort(t, dropproof.ErrBadTitle, func() {
		dropproof.CreateProject(cross(cur), strings.Repeat("x", 81), "", freelancer, "a:1:1d", "1d", "")
	})
	mustAbort(t, dropproof.ErrBadDescription, func() {
		dropproof.CreateProject(cross(cur), "x", strings.Repeat("x", 2001), freelancer, "a:1:1d", "1d", "")
	})
	mustAbort(t, dropproof.ErrBadReviewWindow, func() {
		dropproof.CreateProject(cross(cur), "x", "", freelancer, "a:1:1d", "1m", "")
	})
	mustAbort(t, dropproof.ErrBadMilestones, func() {
		dropproof.CreateProject(cross(cur), "x", "", freelancer, "", "1d", "")
	})
	if dropproof.ProjectCount() != 0 {
		t.Fatal("no project should exist")
	}

	pid := dropproof.CreateProject(cross(cur), "Audit", "", freelancer, "Report:8000000:7d;Retest:2000000:7d", "3d", "")

	// --- Only the freelancer accepts; only the parties cancel.
	mustAbort(t, dropproof.ErrNotFreelancer, func() { dropproof.AcceptProject(cross(cur), pid) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	mustAbort(t, dropproof.ErrNotParty, func() { dropproof.CancelProject(cross(cur), pid) })
	mustAbort(t, dropproof.ErrUnknownProject, func() { dropproof.AcceptProject(cross(cur), 99) })
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.AcceptProject(cross(cur), pid)
	mustAbort(t, dropproof.ErrNotProposed, func() { dropproof.AcceptProject(cross(cur), pid) })
	mustAbort(t, dropproof.ErrNotProposed, func() { dropproof.CancelProject(cross(cur), pid) })

	// --- Funding: only the client, only exact ugnot, only from a user.
	testing.SetRealm(testing.NewUserRealm(stranger))
	attempt(8 * gnot)
	mustAbort(t, dropproof.ErrNotClient, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	testing.SetRealm(testing.NewUserRealm(client))
	attempt(8*gnot - 1)
	mustAbort(t, dropproof.ErrWrongAmount, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	attempt(8*gnot + 1)
	mustAbort(t, dropproof.ErrWrongAmount, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	testing.SetOriginSend(chain.Coins{chain.NewCoin("uatom", 8*gnot)})
	mustAbort(t, dropproof.ErrWrongAmount, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 8*gnot), chain.NewCoin("uatom", 1)})
	mustAbort(t, dropproof.ErrWrongAmount, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	noPay()
	mustAbort(t, dropproof.ErrWrongAmount, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	attempt(8 * gnot)
	mustAbort(t, dropproof.ErrUnknownMilestone, func() { dropproof.FundMilestone(cross(cur), pid, 2) })
	mustAbort(t, dropproof.ErrUnknownMilestone, func() { dropproof.FundMilestone(cross(cur), pid, -1) })
	// A realm cannot fund on someone's behalf: its OriginSend is not its own.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/tavern/middleman"))
	mustAbort(t, dropproof.ErrNotUserCall, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	testing.SetRealm(testing.NewUserRealm(client))
	pay(8 * gnot)
	dropproof.FundMilestone(cross(cur), pid, 0)
	attempt(8 * gnot)
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.FundMilestone(cross(cur), pid, 0) })
	noPay()
	checkBooks(t)

	// --- Submissions: only the freelancer, only funded, valid hash.
	mustAbort(t, dropproof.ErrNotFreelancer, func() {
		dropproof.SubmitDeliverable(cross(cur), pid, 0, "r.pdf", fileHash, 1, "", "")
	})
	testing.SetRealm(testing.NewUserRealm(freelancer))
	mustAbort(t, dropproof.ErrWrongState, func() {
		dropproof.SubmitDeliverable(cross(cur), pid, 1, "r.pdf", fileHash, 1, "", "")
	})
	mustAbort(t, dropproof.ErrBadHash, func() {
		dropproof.SubmitDeliverable(cross(cur), pid, 0, "r.pdf", "abc123", 1, "", "")
	})
	mustAbort(t, dropproof.ErrBadHash, func() {
		dropproof.SubmitDeliverable(cross(cur), pid, 0, "r.pdf", "z"+fileHash[1:], 1, "", "")
	})
	mustAbort(t, dropproof.ErrBadFileName, func() {
		dropproof.SubmitDeliverable(cross(cur), pid, 0, " ", fileHash, 1, "", "")
	})
	mustAbort(t, dropproof.ErrBadSize, func() {
		dropproof.SubmitDeliverable(cross(cur), pid, 0, "r.pdf", fileHash, -1, "", "")
	})
	mustAbort(t, dropproof.ErrBadReference, func() {
		dropproof.SubmitDeliverable(cross(cur), pid, 0, "r.pdf", fileHash, 1, strings.Repeat("x", 501), "")
	})
	dropproof.SubmitDeliverable(cross(cur), pid, 0, "r.pdf", fileHash, 1, "", "")
	mustAbort(t, dropproof.ErrWrongState, func() {
		dropproof.SubmitDeliverable(cross(cur), pid, 0, "r.pdf", fileHash, 1, "", "")
	})

	// --- Money out: nobody but the right party, never twice.
	mustAbort(t, dropproof.ErrNotClient, func() { dropproof.Approve(cross(cur), pid, 0) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	mustAbort(t, dropproof.ErrNotClient, func() { dropproof.Approve(cross(cur), pid, 0) })
	mustAbort(t, dropproof.ErrNotClient, func() { dropproof.RequestChanges(cross(cur), pid, 0, "x") })
	mustAbort(t, dropproof.ErrNotFreelancer, func() { dropproof.RefundClient(cross(cur), pid, 0) })
	mustAbort(t, dropproof.ErrNotArbiter, func() { dropproof.Resolve(cross(cur), pid, 0, 0) })
	testing.SetRealm(testing.NewUserRealm(client))
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.ProposeSplit(cross(cur), pid, 0, 1) })
	dropproof.Approve(cross(cur), pid, 0)
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.Approve(cross(cur), pid, 0) })
	testing.SetRealm(testing.NewUserRealm(freelancer))
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.RefundClient(cross(cur), pid, 0) })
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.ClaimAfterReview(cross(cur), pid, 0) })
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.OpenDispute(cross(cur), pid, 0, "late") })
	// An unfunded milestone cannot be disputed or refunded either.
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.OpenDispute(cross(cur), pid, 1, "x") })
	mustAbort(t, dropproof.ErrWrongState, func() { dropproof.RefundClient(cross(cur), pid, 1) })
	checkBooks(t)

	// --- A declined project is closed for good.
	testing.SetRealm(testing.NewUserRealm(client))
	pid2 := dropproof.CreateProject(cross(cur), "Declined", "", freelancer, "a:1000000:1d", "1d", "")
	testing.SetRealm(testing.NewUserRealm(freelancer))
	dropproof.CancelProject(cross(cur), pid2)
	mustAbort(t, dropproof.ErrNotProposed, func() { dropproof.AcceptProject(cross(cur), pid2) })
	mustContain(t, dropproof.GetProjectJSON(pid2), `"status":"cancelled"`)
	mustContain(t, dropproof.GetProjectJSON(pid2), `"kind":"declined"`)
	if dropproof.GetProjectJSON(42) != "null" || dropproof.MilestoneState(42, 0) != "" || dropproof.LatestHash(pid, 9) != "" {
		t.Fatal("unknown lookups should be empty")
	}

	// --- Text with quotes and newlines stays valid JSON and safe Markdown.
	testing.SetRealm(testing.NewUserRealm(client))
	pid3 := dropproof.CreateProject(cross(cur), `Say "hi" | [x](y)`, "line1\nline2", freelancer, "a:1000000:1d", "1d", "")
	js := dropproof.GetProjectJSON(pid3)
	mustContain(t, js, `"title":"Say \"hi\" | [x](y)"`)
	mustContain(t, js, `"description":"line1\nline2"`)
	page := dropproof.Render("p/" + ufmt.Sprintf("%d", pid3))
	mustContain(t, page, `# Say "hi" \| \[x\](y)`)
	mustContain(t, dropproof.Render(""), "# DropProof")
	mustContain(t, dropproof.Render(""), "[Audit](/r/tavern/dropproof:p/1)")
	mustContain(t, dropproof.Render("p/1"), "SHA-256: `"+fileHash+"`")
	mustContain(t, dropproof.Render("p/abc"), "# Not found")
	mustContain(t, dropproof.Render("nope"), "# Not found")
	println("PASS")
}

// Output:
// PASS
