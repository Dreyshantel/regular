// PKGPATH: gno.land/r/tavern/main

// Backroom lets members and the creator talk, turns everyone else away, and
// closes the door again when a membership lapses or is cancelled.
package main

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/tavern/backroom"
	"gno.land/r/tavern/regulars"
)

const gnot int64 = 1_000_000

var regularsAddr = chain.PackageAddress("gno.land/r/tavern/regulars")

func pay(amount int64) {
	coins := chain.Coins{chain.NewCoin("ugnot", amount)}
	testing.SetOriginSend(coins)
	testing.IssueCoins(regularsAddr, coins)
}

func advance(d time.Duration) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(d)
	testing.SetContext(ctx)
}

func abortMsg(f func()) string {
	r := revive(f)
	if r == nil {
		return ""
	}
	return r.(error).Error()
}

func expect(cond bool, what string) {
	if !cond {
		panic("FAILED: " + what)
	}
}

func main(cur realm) {
	creator := testutils.TestAddress("bard")
	fan := testutils.TestAddress("fan")
	vip := testutils.TestAddress("vip")
	stranger := testutils.TestAddress("stranger")

	testing.SetRealm(testing.NewUserRealm(creator))
	regulars.Register(cross(cur), "The Bard", "Songs from the tavern")
	regulars.AddTier(cross(cur), "Regular", "", 5*gnot, "30d")
	regulars.AddTier(cross(cur), "Patron", "", 20*gnot, "30d")
	backroom.Say(cross(cur), creator, "Welcome to the backroom!")
	backroom.OpenBooth(cross(cur), 2)
	expect(abortMsg(func() { backroom.OpenBooth(cross(cur), 3) }) == backroom.ErrUnknownBooth.Error(), "unknown booth tier")

	// A stranger is turned away.
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(nil)
	expect(abortMsg(func() { backroom.Say(cross(cur), creator, "let me in") }) == backroom.ErrNotRegular.Error(), "stranger blocked")
	expect(abortMsg(func() { backroom.Say(cross(cur), stranger, "hi") }) == backroom.ErrUnknownRoom.Error(), "unknown room")

	// A Regular can talk, but not in the VIP booth.
	pay(5 * gnot)
	testing.SetRealm(testing.NewUserRealm(fan))
	regulars.Subscribe(cross(cur), creator, 1)
	testing.SetOriginSend(nil)
	backroom.Say(cross(cur), creator, "First time here. Love the songs.")
	expect(abortMsg(func() { backroom.SayVIP(cross(cur), creator, "vip?") }) == backroom.ErrNotVIP.Error(), "regular blocked from booth")
	expect(abortMsg(func() { backroom.Say(cross(cur), creator, "   ") }) == backroom.ErrBadMessage.Error(), "empty message")

	// A Patron can use the booth.
	pay(20 * gnot)
	testing.SetRealm(testing.NewUserRealm(vip))
	regulars.Subscribe(cross(cur), creator, 2)
	testing.SetOriginSend(nil)
	backroom.SayVIP(cross(cur), creator, "Requesting the sea shanty.")

	// The Patron cancels: the door closes at once.
	regulars.Cancel(cross(cur), creator)
	expect(abortMsg(func() { backroom.SayVIP(cross(cur), creator, "still here?") }) == backroom.ErrNotVIP.Error(), "cancelled patron blocked")

	// The Regular's month runs out: the door closes too.
	advance(31 * 24 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(fan))
	expect(abortMsg(func() { backroom.Say(cross(cur), creator, "anyone?") }) == backroom.ErrNotRegular.Error(), "lapsed member blocked")

	page := backroom.Render(creator.String())
	expect(strings.Contains(page, "Love the songs"), "post shown")
	expect(strings.Contains(page, "VIP booth"), "booth post tagged")
	expect(strings.Contains(page, "**The Bard** (creator)"), "creator badge")
	expect(strings.Contains(backroom.Render(""), "| 3 | 3 |"), "room list counts")
	println(page)
}

// Output:
// # The Bard's backroom
//
// 0 regulars · [become one](/r/tavern/regulars:c/g1vfshyezlta047h6lta047h6lta047h6llz4gkn) · [say something](/r/tavern/backroom$help&func=Say&creator=g1vfshyezlta047h6lta047h6lta047h6llz4gkn) · [VIP booth](/r/tavern/backroom$help&func=SayVIP&creator=g1vfshyezlta047h6lta047h6lta047h6llz4gkn)
//
// > Requesting the sea shanty.
// >
// > — g1we5hqh…mhth · Feb 13 23:31 UTC · VIP booth
//
// > First time here. Love the songs.
// >
// > — g1veskuh…cd7y · Feb 13 23:31 UTC
//
// > Welcome to the backroom!
// >
// > — **The Bard** (creator) · Feb 13 23:31 UTC
