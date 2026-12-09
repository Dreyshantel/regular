// PKGPATH: gno.land/r/tavern/main

// Lifecycle tests for Regulars. They run as a filetest so that each call
// reaches the realm as a real user call would (testing.SetRealm + cross).
package main

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/tavern/regulars"
)

const gnot int64 = 1_000_000

var (
	day   = 24 * time.Hour
	month = 30 * day

	selfPkg  = "gno.land/r/tavern/regulars"
	selfAddr = chain.PackageAddress(selfPkg)
)

// pay simulates the ugnot a user sends with their next call: the coins land
// in the realm and OriginSend reports them. testing.SetRealm must be called
// in main itself, so callers follow pay with it.
func pay(addr address, amount int64) {
	coins := chain.Coins{chain.NewCoin("ugnot", amount)}
	testing.SetOriginSend(coins)
	testing.IssueCoins(selfAddr, coins)
}

// attempt sets the ugnot a call is about to send, without moving coins:
// for calls that are expected to fail, where the chain would revert the
// transfer together with the call.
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
	t.Helper()
	got := aborts(f)
	if got == "" {
		t.Fatalf("expected abort %q, got none", want.Error())
	}
	if !strings.Contains(got, want.Error()) {
		t.Fatalf("expected abort %q, got %q", want.Error(), got)
	}
}

// checkBooks asserts that the realm holds exactly what it owes, using only
// the public read API: every creator's claimable balance plus every
// member's refundable remainder.
func checkBooks(t *T, creator address, fans ...address) {
	t.Helper()
	var owed int64
	owed += regulars.Claimable(creator)
	for _, f := range fans {
		if m, ok := regulars.GetMembership(creator, f); ok {
			if m.Remaining < 0 {
				t.Fatalf("negative remaining for %s", f)
			}
			owed += m.Remaining
		}
	}
	if got := balance(selfAddr) - baseline; got != owed {
		t.Fatalf("books do not balance: realm holds %d, owes %d", got, owed)
	}
}

// baseline is what the realm held before the current test started; tests
// share realm state, and each one checks only what it added.
var baseline int64


// T is a tiny stand-in for testing.T: any failure aborts the filetest.
type T struct{ name string }

func (t *T) Helper()                         {}
func (t *T) Fatal(args ...any)               { panic(t.name + ": " + ufmt.Sprint(args...)) }
func (t *T) Fatalf(format string, a ...any)  { panic(t.name + ": " + ufmt.Sprintf(format, a...)) }
func (t *T) Errorf(format string, a ...any)  { t.Fatalf(format, a...) }

func main(cur realm) {
	t := &T{"TestFullLifecycle"}
	creator := testutils.TestAddress("life-creator")
	fan := testutils.TestAddress("life-fan")
	testing.SetRealm(testing.NewUserRealm(creator))
	noPay()
	regulars.Register(cross(cur), "Ada's Tavern Tales", "Weekly stories from the tavern.")
	regulars.AddTier(cross(cur), "Supporter", "Every story, a day early.", 10*gnot, "30d")
	regulars.AddTier(cross(cur), "VIP", "Plus a members-only chat.", 30*gnot, "30d")
	baseline = balance(selfAddr)

	// Fan prepays three months of Supporter.
	pay(fan, 30*gnot)
	testing.SetRealm(testing.NewUserRealm(fan))
	regulars.Subscribe(cross(cur), creator, 1)
	noPay()
	if !regulars.IsMember(creator, fan) {
		t.Fatal("fan should be a member")
	}
	if regulars.MemberCount(creator) != 1 {
		t.Fatalf("member count %d", regulars.MemberCount(creator))
	}
	m, ok := regulars.GetMembership(creator, fan)
	if !ok || m.TierName != "Supporter" || m.Remaining != 30*gnot {
		t.Fatalf("bad membership %+v", m)
	}
	checkBooks(t, creator, fan)

	// Half a month later the creator can take 5 GNOT.
	advance(month / 2)
	if got := regulars.Claimable(creator); got != 5*gnot {
		t.Fatalf("claimable %d", got)
	}
	before := balance(creator)
	testing.SetRealm(testing.NewUserRealm(creator))
	if got := regulars.Claim(cross(cur)); got != 5*gnot {
		t.Fatalf("claimed %d", got)
	}
	if balance(creator)-before != 5*gnot {
		t.Fatal("creator was not paid")
	}
	checkBooks(t, creator, fan)

	// Nothing more to claim in the same instant.
	mustAbort(t, regulars.ErrNothingToClaim, func() { regulars.Claim(cross(cur)) })

	// Another half month, then the fan cancels: 20 GNOT come back.
	advance(month / 2)
	fanBefore := balance(fan)
	testing.SetRealm(testing.NewUserRealm(fan))
	if got := regulars.Cancel(cross(cur), creator); got != 20*gnot {
		t.Fatalf("refund %d", got)
	}
	if balance(fan)-fanBefore != 20*gnot {
		t.Fatal("fan was not refunded")
	}
	if regulars.IsMember(creator, fan) {
		t.Fatal("fan should no longer be a member")
	}
	if _, ok := regulars.GetMembership(creator, fan); ok {
		t.Fatal("membership should be gone")
	}
	checkBooks(t, creator, fan)

	// The creator still gets the second 5 GNOT that streamed before cancel.
	testing.SetRealm(testing.NewUserRealm(creator))
	if got := regulars.Claim(cross(cur)); got != 5*gnot {
		t.Fatalf("claimed after cancel %d", got)
	}
	checkBooks(t, creator, fan)
	if balance(selfAddr) != baseline {
		t.Fatalf("realm should hold nothing for this creator, holds %d", balance(selfAddr)-baseline)
	}
	println("PASS")
}

// Output:
// PASS
