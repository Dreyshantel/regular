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
	t := &T{"TestManyFansBooksBalance"}
	creator := testutils.TestAddress("many-creator")
	testing.SetRealm(testing.NewUserRealm(creator))
	noPay()
	regulars.Register(cross(cur), "Busy Bard", "")
	regulars.AddTier(cross(cur), "Odd", "", 7_777_777, "7d")
	regulars.AddTier(cross(cur), "Hourly", "", 3_333, "1h")
	regulars.AddTier(cross(cur), "Yearly", "", 123_456_789, "365d")

	fans := []address{}
	for _, n := range []string{"f1", "f2", "f3", "f4", "f5", "f6"} {
		fans = append(fans, testutils.TestAddress("many-"+n))
	}

	prices := []int64{7_777_777, 3_333, 123_456_789}
	fanPrice := map[address]int64{}
	baseline = balance(selfAddr)
	var paidIn, paidOut int64
	startBal := balance(selfAddr)
	seed := uint64(42)
	rnd := func(n int) int {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int((seed >> 33) % uint64(n))
	}

	for step := 0; step < 300; step++ {
		advance(time.Duration(rnd(5*24*3600)) * time.Second)
		fan := fans[rnd(len(fans))]
		_, isSub := regulars.GetMembership(creator, fan)
		switch op := rnd(4); {
		case op == 0 && !regulars.IsMember(creator, fan):
			tier := 1 + rnd(3)
			amt := prices[tier-1] * int64(1+rnd(4))
			fanPrice[fan] = prices[tier-1]
			amt += int64(rnd(1000))
			pay(fan, amt)
			testing.SetRealm(testing.NewUserRealm(fan))
			regulars.Subscribe(cross(cur), creator, tier)
			noPay()
			paidIn += amt
		case op == 1 && isSub:
			amt := int64(1 + rnd(50_000_000))
			m, _ := regulars.GetMembership(creator, fan)
			if !m.Active && amt < fanPrice[fan] {
				amt = fanPrice[fan]
			}
			pay(fan, amt)
			testing.SetRealm(testing.NewUserRealm(fan))
			regulars.Renew(cross(cur), creator)
			noPay()
			paidIn += amt
		case op == 2 && isSub:
			testing.SetRealm(testing.NewUserRealm(fan))
			paidOut += regulars.Cancel(cross(cur), creator)
		case op == 3:
			if regulars.Claimable(creator) > 0 {
				testing.SetRealm(testing.NewUserRealm(creator))
				paidOut += regulars.Claim(cross(cur))
			}
		}
		checkBooks(t, creator, fans...)
	}
	if got := balance(selfAddr) - startBal; got != paidIn-paidOut {
		t.Fatalf("conservation broken: realm delta %d, in %d out %d", got, paidIn, paidOut)
	}

	// Let every membership lapse: claim + nothing left = everything paid in
	// went to the creator or back to fans.
	advance(400 * day)
	if regulars.Claimable(creator) > 0 {
		testing.SetRealm(testing.NewUserRealm(creator))
		paidOut += regulars.Claim(cross(cur))
	}
	if paidIn != paidOut {
		t.Fatalf("after all lapse: in %d out %d", paidIn, paidOut)
	}
	if balance(selfAddr) != startBal {
		t.Fatal("realm should be empty for this creator")
	}
	println("PASS")
}

// Output:
// PASS
