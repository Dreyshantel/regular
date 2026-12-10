// Package backroom is a members-only wall for every Regulars creator, and a
// worked example of gating a realm with one import of Regulars.
//
// Anyone can read a creator's backroom. Only their regulars (active
// members) and the creator can post in it, and the creator can open a VIP
// booth that only members of a given tier or above can post in.
package backroom

import (
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/tavern/regulars"
)

var (
	ErrNotRegular   = errors.New("backroom: members only; join one of the creator's tiers on Regulars first")
	ErrNotVIP       = errors.New("backroom: the VIP booth needs a higher tier")
	ErrNoBooth      = errors.New("backroom: this creator has not opened a VIP booth")
	ErrNotCreator   = errors.New("backroom: only creators with a Regulars page can do this")
	ErrBadMessage   = errors.New("backroom: message must be 1 to 280 characters")
	ErrUnknownRoom  = errors.New("backroom: unknown creator")
	ErrUnknownBooth = errors.New("backroom: tier does not exist")
)

const (
	maxMessage = 280
	showLast   = 50
)

type Post struct {
	Author address
	Text   string
	Time   time.Time
	Booth  bool // posted in the VIP booth
}

type Room struct {
	Creator  address
	VIPTier  int // 0: no booth
	Posts    []*Post
	Visitors int // distinct members who have posted
	posters  *avl.Tree
}

var rooms = avl.NewTree() // creator address -> *Room

// Say posts a message in creator's backroom. Members and the creator only.
func Say(cur realm, creator address, text string) {
	caller := cur.Previous().Address()
	if !regulars.IsCreator(creator) {
		panic(ErrUnknownRoom)
	}
	if caller != creator && !regulars.IsMember(creator, caller) {
		panic(ErrNotRegular)
	}
	post(room(creator), caller, text, false)
}

// SayVIP posts in creator's VIP booth: members of the booth's tier or of
// any tier that costs at least as much, and the creator.
func SayVIP(cur realm, creator address, text string) {
	caller := cur.Previous().Address()
	r := roomOf(creator)
	if r == nil || r.VIPTier == 0 {
		panic(ErrNoBooth)
	}
	if caller != creator && !regulars.HasTier(creator, caller, r.VIPTier) {
		panic(ErrNotVIP)
	}
	post(r, caller, text, true)
}

// OpenBooth lets a creator open a VIP booth for members of tierID and up.
// Pass 0 to close it.
func OpenBooth(cur realm, tierID int) {
	caller := cur.Previous().Address()
	if !regulars.IsCreator(caller) {
		panic(ErrNotCreator)
	}
	if tierID < 0 {
		panic(ErrUnknownBooth)
	}
	if tierID > regulars.TierCount(caller) {
		panic(ErrUnknownBooth)
	}
	room(caller).VIPTier = tierID
}

func post(r *Room, author address, text string, booth bool) {
	text = strings.TrimSpace(text)
	if len(text) == 0 || len(text) > maxMessage {
		panic(ErrBadMessage)
	}
	r.Posts = append(r.Posts, &Post{Author: author, Text: text, Time: time.Now(), Booth: booth})
	if !r.posters.Has(author.String()) {
		r.posters.Set(author.String(), true)
		r.Visitors++
	}
	chain.Emit("BackroomPost", "creator", r.Creator.String(), "author", author.String(), "vip", strconv.FormatBool(booth))
}

func room(creator address) *Room {
	if r := roomOf(creator); r != nil {
		return r
	}
	r := &Room{Creator: creator, posters: avl.NewTree()}
	rooms.Set(creator.String(), r)
	return r
}

func roomOf(creator address) *Room {
	v := rooms.Get(creator.String())
	if v == nil {
		return nil
	}
	return v.(*Room)
}

// selfPath is this realm's path without the domain, for links.
var selfPath string

func init(cur realm) {
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Render shows the list of rooms, or one creator's room.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	return renderRoom(address(path))
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Backroom\n\n")
	b.WriteString("A members-only wall for every creator on [Regulars](" + regulars.RealmPath() + "). Anyone can read. Only a creator's regulars can talk.\n\n")
	b.WriteString("This whole realm is gated by one line: `regulars.IsMember(creator, caller)`.\n\n")
	if rooms.Size() == 0 {
		b.WriteString("No conversations yet. Join a creator on Regulars, then say hi here.\n")
		return b.String()
	}
	b.WriteString("| Room | Posts | People who spoke |\n|---|---|---|\n")
	rooms.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Room)
		b.WriteString("| [" + clean(regulars.CreatorName(r.Creator)) + "](" + selfPath + ":" + r.Creator.String() + ") | " +
			strconv.Itoa(len(r.Posts)) + " | " + strconv.Itoa(r.Visitors) + " |\n")
		return false
	})
	return b.String()
}

func renderRoom(creator address) string {
	if !regulars.IsCreator(creator) {
		return "# Unknown room\n\n[All rooms](" + selfPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# " + clean(regulars.CreatorName(creator)) + "'s backroom\n\n")
	n := regulars.MemberCount(creator)
	word := " regulars"
	if n == 1 {
		word = " regular"
	}
	b.WriteString(strconv.Itoa(n) + word + " · [become one](" + regulars.RealmPath() + ":c/" + creator.String() + ") · " +
		"[say something](" + selfPath + "$help&func=Say&creator=" + creator.String() + ")")
	r := roomOf(creator)
	if r != nil && r.VIPTier > 0 {
		b.WriteString(" · [VIP booth](" + selfPath + "$help&func=SayVIP&creator=" + creator.String() + ")")
	}
	b.WriteString("\n\n")
	if r == nil || len(r.Posts) == 0 {
		b.WriteString("Quiet in here. Members can start the conversation.\n")
		return b.String()
	}
	from := 0
	if len(r.Posts) > showLast {
		from = len(r.Posts) - showLast
	}
	for i := len(r.Posts) - 1; i >= from; i-- {
		p := r.Posts[i]
		who := short(p.Author)
		if p.Author == creator {
			who = "**" + clean(regulars.CreatorName(creator)) + "** (creator)"
		}
		tag := ""
		if p.Booth {
			tag = " · VIP booth"
		}
		b.WriteString("> " + clean(p.Text) + "\n>\n> — " + who + " · " + p.Time.UTC().Format("Jan 2 15:04 UTC") + tag + "\n\n")
	}
	return b.String()
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func clean(s string) string {
	return strings.NewReplacer("\n", " ", "<", "&lt;", ">", "&gt;", "[", "\\[", "]", "\\]", "|", "\\|").Replace(s)
}
