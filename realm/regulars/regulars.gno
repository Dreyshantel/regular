// Package regulars is an on-chain membership layer for gno.land.
//
// Creators open a page and publish tiers ("Supporter: 5 GNOT every 30
// days"). Fans prepay any amount of GNOT into a tier. The deposit streams to
// the creator second by second: the creator can Claim what has streamed so
// far at any time, and the fan can Cancel at any time to get back what has
// not streamed yet. While a deposit lasts, the fan is a member.
//
// Any other realm can gate features with one import:
//
//	import "gno.land/r/tavern/regulars"
//
//	if !regulars.IsMember(creator, caller) {
//		panic("members only")
//	}
package regulars

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const denom = "ugnot"

var (
	ErrNotCreator     = errors.New("regulars: caller has no creator page; call Register first")
	ErrAlreadyCreator = errors.New("regulars: caller already has a creator page")
	ErrUnknownCreator = errors.New("regulars: unknown creator")
	ErrUnknownTier    = errors.New("regulars: unknown tier")
	ErrTierRetired    = errors.New("regulars: tier is retired and takes no new members")
	ErrBadName        = errors.New("regulars: name must be 1 to 64 characters")
	ErrBadText        = errors.New("regulars: text is too long")
	ErrBadPrice       = errors.New("regulars: price must be between 1 ugnot and 1 billion GNOT")
	ErrBadPeriod      = errors.New("regulars: period must look like 10m, 12h or 30d, between 1 minute and 366 days")
	ErrTooManyTiers   = errors.New("regulars: a creator can have at most 10 tiers")
	ErrNotUserCall    = errors.New("regulars: payments must come directly from a user transaction")
	ErrBadPayment     = errors.New("regulars: send ugnot only, with a positive amount")
	ErrUnderpaid      = errors.New("regulars: deposit must cover at least one period of the tier")
	ErrTooMuch        = errors.New("regulars: deposit is too large")
	ErrAlreadyMember  = errors.New("regulars: already an active member; use Renew to add time or Cancel first")
	ErrNotMember      = errors.New("regulars: no membership with this creator")
	ErrSelfSubscribe  = errors.New("regulars: creators cannot subscribe to themselves")
	ErrNothingToClaim = errors.New("regulars: nothing to claim yet")
)

const (
	maxNameLen = 64
	maxBioLen  = 1000
	maxTiers   = 10
)

// Tier is a membership level offered by a creator. Price and Period are
// fixed once published so that existing members are never repriced; publish
// a new tier and retire the old one to change pricing.
type Tier struct {
	ID          int
	Name        string
	Description string
	Price       int64         // ugnot charged per Period
	Period      time.Duration // billing period
	Retired     bool
}

// Creator is someone who accepts members.
type Creator struct {
	Addr    address
	Name    string
	Bio     string
	Tiers   []*Tier
	Since   time.Time
	subs    *avl.Tree // member address -> *Sub
	pending int64     // settled but unclaimed ugnot (from cancels and renewals)
	claimed int64     // lifetime ugnot paid out to the creator
}

// Sub is one fan's membership with one creator. It snapshots the tier's
// price and period at the time it was (re)started.
type Sub struct {
	Creator address
	Member  address
	TierID  int
	Price   int64
	Period  time.Duration
	Start   time.Time
	Deposit int64 // ugnot deposited since Start
	Claimed int64 // ugnot of Deposit already paid to the creator
}

var (
	creators = avl.NewTree() // creator address -> *Creator
	members  = avl.NewTree() // member address -> *avl.Tree (creator address -> *Sub)
)

// ---------------------------------------------------------------------------
// Creator actions

// Register opens a creator page for the caller.
func Register(cur realm, name, bio string) {
	caller := cur.Previous().Address()
	if creators.Has(caller.String()) {
		panic(ErrAlreadyCreator)
	}
	mustName(name)
	mustText(bio, maxBioLen)
	creators.Set(caller.String(), &Creator{
		Addr:  caller,
		Name:  strings.TrimSpace(name),
		Bio:   bio,
		Since: time.Now(),
		subs:  avl.NewTree(),
	})
	chain.Emit("CreatorRegistered", "creator", caller.String(), "name", name)
}

// UpdateProfile changes the caller's display name and bio.
func UpdateProfile(cur realm, name, bio string) {
	c := mustCreator(cur.Previous().Address())
	mustName(name)
	mustText(bio, maxBioLen)
	c.Name = strings.TrimSpace(name)
	c.Bio = bio
}

// AddTier publishes a new tier. price is in ugnot (1 GNOT = 1000000 ugnot)
// and period looks like "30d", "12h" or "10m". It returns the tier ID.
func AddTier(cur realm, name, description string, price int64, period string) int {
	c := mustCreator(cur.Previous().Address())
	mustName(name)
	mustText(description, maxBioLen)
	if price <= 0 || price > maxAmount {
		panic(ErrBadPrice)
	}
	d, err := parsePeriod(period)
	if err != nil {
		panic(err)
	}
	if len(c.Tiers) >= maxTiers {
		panic(ErrTooManyTiers)
	}
	t := &Tier{
		ID:          len(c.Tiers) + 1,
		Name:        strings.TrimSpace(name),
		Description: description,
		Price:       price,
		Period:      d,
	}
	c.Tiers = append(c.Tiers, t)
	chain.Emit("TierAdded",
		"creator", c.Addr.String(),
		"tier", strconv.Itoa(t.ID),
		"price", strconv.FormatInt(price, 10),
		"period", period)
	return t.ID
}

// RetireTier stops a tier from taking new members. Existing members keep
// their membership until their deposit runs out, and can still renew.
func RetireTier(cur realm, tierID int) {
	c := mustCreator(cur.Previous().Address())
	t := c.tier(tierID)
	t.Retired = true
	chain.Emit("TierRetired", "creator", c.Addr.String(), "tier", strconv.Itoa(tierID))
}

// Claim pays the caller everything that has streamed to them so far, and
// returns the amount paid in ugnot.
func Claim(cur realm) int64 {
	c := mustCreator(cur.Previous().Address())
	now := time.Now()
	total := c.pending
	c.pending = 0

	var done []string
	c.subs.Iterate("", "", func(key string, v any) bool {
		s := v.(*Sub)
		a := s.accrued(now)
		total += a - s.Claimed
		s.Claimed = a
		if s.Claimed == s.Deposit {
			done = append(done, key)
		}
		return false
	})
	// Fully paid-out, expired memberships carry no more value: drop them.
	for _, key := range done {
		c.removeSub(address(key))
	}

	if total == 0 {
		panic(ErrNothingToClaim)
	}
	c.claimed += total
	send(cur, c.Addr, total)
	chain.Emit("Claimed", "creator", c.Addr.String(), "amount", strconv.FormatInt(total, 10))
	return total
}

// ---------------------------------------------------------------------------
// Member actions

// Subscribe joins tierID of creator. Send the deposit as ugnot with the
// call; it must cover at least one period. Sending more buys more time.
func Subscribe(cur realm, creator address, tierID int) {
	member, amount := mustPayment(cur)
	c := mustCreatorAt(creator)
	if member == creator {
		panic(ErrSelfSubscribe)
	}
	t := c.tier(tierID)
	if t.Retired {
		panic(ErrTierRetired)
	}
	if amount < t.Price {
		panic(ErrUnderpaid)
	}
	now := time.Now()
	if old := c.sub(member); old != nil {
		if old.active(now) {
			panic(ErrAlreadyMember)
		}
		// Expired membership: settle it fully, then start over.
		c.pending += old.Deposit - old.Claimed
	}
	s := &Sub{
		Creator: creator,
		Member:  member,
		TierID:  t.ID,
		Price:   t.Price,
		Period:  t.Period,
		Start:   now,
		Deposit: amount,
	}
	c.subs.Set(member.String(), s)
	memberSubs(member, true).Set(creator.String(), s)
	chain.Emit("Subscribed",
		"creator", creator.String(),
		"member", member.String(),
		"tier", strconv.Itoa(t.ID),
		"deposit", strconv.FormatInt(amount, 10),
		"until", s.Until().Format(time.RFC3339))
}

// Renew adds the sent ugnot to the caller's membership with creator,
// extending it. Works on active and expired memberships, and on retired
// tiers. The membership keeps its original price.
func Renew(cur realm, creator address) {
	member, amount := mustPayment(cur)
	c := mustCreatorAt(creator)
	s := c.sub(member)
	if s == nil {
		panic(ErrNotMember)
	}
	now := time.Now()
	accrued := s.accrued(now)
	remaining := s.Deposit - accrued
	if remaining+amount > maxAmount {
		panic(ErrTooMuch)
	}
	if remaining == 0 && amount < s.Price {
		// A lapsed membership restarts like a new one.
		panic(ErrUnderpaid)
	}
	// Rebase: settle what has streamed, carry the rest into a new deposit.
	c.pending += accrued - s.Claimed
	s.Start = now
	s.Deposit = remaining + amount
	s.Claimed = 0
	chain.Emit("Renewed",
		"creator", creator.String(),
		"member", member.String(),
		"deposit", strconv.FormatInt(amount, 10),
		"until", s.Until().Format(time.RFC3339))
}

// Cancel ends the caller's membership with creator right away and refunds
// the part of the deposit that has not streamed yet. It returns the refund
// in ugnot.
func Cancel(cur realm, creator address) int64 {
	member := cur.Previous().Address()
	c := mustCreatorAt(creator)
	s := c.sub(member)
	if s == nil {
		panic(ErrNotMember)
	}
	accrued := s.accrued(time.Now())
	refund := s.Deposit - accrued
	c.pending += accrued - s.Claimed
	c.removeSub(member)
	if refund > 0 {
		send(cur, member, refund)
	}
	chain.Emit("Cancelled",
		"creator", creator.String(),
		"member", member.String(),
		"refund", strconv.FormatInt(refund, 10))
	return refund
}

// ---------------------------------------------------------------------------
// Read API for other realms. These are plain functions: import the package
// and call them directly, no cross() needed.

// IsMember reports whether member currently holds any active tier of creator.
func IsMember(creator, member address) bool {
	s := findSub(creator, member)
	return s != nil && s.active(time.Now())
}

// HasTier reports whether member is an active member of creator at tierID or
// at any tier that costs at least as much per day. Use it to gate premium
// features ("VIP and above").
func HasTier(creator, member address, tierID int) bool {
	cv := creators.Get(creator.String())
	if cv == nil {
		return false
	}
	c := cv.(*Creator)
	if tierID < 1 || tierID > len(c.Tiers) {
		return false
	}
	s := c.sub(member)
	if s == nil || !s.active(time.Now()) {
		return false
	}
	want := c.Tiers[tierID-1]
	if s.TierID == tierID {
		return true
	}
	// Compare daily rates: s.Price/s.Period >= want.Price/want.Period.
	l, ok1 := mulDiv(s.Price, int64(want.Period/time.Second), 1)
	r, ok2 := mulDiv(want.Price, int64(s.Period/time.Second), 1)
	if !ok1 || !ok2 {
		return false
	}
	return l >= r
}

// Membership describes one membership at a point in time.
type Membership struct {
	Creator   address
	Member    address
	TierID    int
	TierName  string
	Until     time.Time // when the deposit runs out
	Active    bool
	Remaining int64 // ugnot that would be refunded on Cancel now
}

// GetMembership returns member's membership with creator, if any.
func GetMembership(creator, member address) (Membership, bool) {
	s := findSub(creator, member)
	if s == nil {
		return Membership{}, false
	}
	return s.view(time.Now()), true
}

// MemberCount returns how many active members creator has.
func MemberCount(creator address) int {
	cv := creators.Get(creator.String())
	if cv == nil {
		return 0
	}
	n := 0
	now := time.Now()
	cv.(*Creator).subs.Iterate("", "", func(_ string, v any) bool {
		if v.(*Sub).active(now) {
			n++
		}
		return false
	})
	return n
}

// Claimable returns how much creator could claim right now, in ugnot.
func Claimable(creator address) int64 {
	cv := creators.Get(creator.String())
	if cv == nil {
		return 0
	}
	c := cv.(*Creator)
	now := time.Now()
	total := c.pending
	c.subs.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Sub)
		total += s.accrued(now) - s.Claimed
		return false
	})
	return total
}

// TierCount returns how many tiers creator has published, retired ones
// included. Tier IDs run from 1 to TierCount.
func TierCount(creator address) int {
	cv := creators.Get(creator.String())
	if cv == nil {
		return 0
	}
	return len(cv.(*Creator).Tiers)
}

// RealmPath returns where Regulars is deployed, without the domain
// (for example /r/tavern/regulars), for building links to it.
func RealmPath() string {
	return selfPath
}

// IsCreator reports whether addr has a creator page.
func IsCreator(addr address) bool {
	return creators.Has(addr.String())
}

// CreatorName returns the display name of a creator, or "" if unknown.
func CreatorName(addr address) string {
	cv := creators.Get(addr.String())
	if cv == nil {
		return ""
	}
	return cv.(*Creator).Name
}

// ---------------------------------------------------------------------------
// Internals

func (s *Sub) accrued(now time.Time) int64 {
	return accruedAt(s.Start, now, s.Deposit, s.Price, s.Period)
}

func (s *Sub) active(now time.Time) bool {
	return now.Before(s.Until())
}

// Until returns when the membership's deposit runs out.
func (s *Sub) Until() time.Time {
	return paidUntil(s.Start, s.Deposit, s.Price, s.Period)
}

func (s *Sub) view(now time.Time) Membership {
	name := ""
	if cv := creators.Get(s.Creator.String()); cv != nil {
		c := cv.(*Creator)
		if s.TierID >= 1 && s.TierID <= len(c.Tiers) {
			name = c.Tiers[s.TierID-1].Name
		}
	}
	return Membership{
		Creator:   s.Creator,
		Member:    s.Member,
		TierID:    s.TierID,
		TierName:  name,
		Until:     s.Until(),
		Active:    s.active(now),
		Remaining: s.Deposit - s.accrued(now),
	}
}

func (c *Creator) tier(id int) *Tier {
	if id < 1 || id > len(c.Tiers) {
		panic(ErrUnknownTier)
	}
	return c.Tiers[id-1]
}

func (c *Creator) sub(member address) *Sub {
	v := c.subs.Get(member.String())
	if v == nil {
		return nil
	}
	return v.(*Sub)
}

func (c *Creator) removeSub(member address) {
	c.subs.Remove(member.String())
	if ms := memberSubs(member, false); ms != nil {
		ms.Remove(c.Addr.String())
		if ms.Size() == 0 {
			members.Remove(member.String())
		}
	}
}

func findSub(creator, member address) *Sub {
	ms := memberSubs(member, false)
	if ms == nil {
		return nil
	}
	v := ms.Get(creator.String())
	if v == nil {
		return nil
	}
	return v.(*Sub)
}

func memberSubs(member address, create bool) *avl.Tree {
	v := members.Get(member.String())
	if v != nil {
		return v.(*avl.Tree)
	}
	if !create {
		return nil
	}
	t := avl.NewTree()
	members.Set(member.String(), t)
	return t
}

func mustCreator(addr address) *Creator {
	v := creators.Get(addr.String())
	if v == nil {
		panic(ErrNotCreator)
	}
	return v.(*Creator)
}

func mustCreatorAt(addr address) *Creator {
	v := creators.Get(addr.String())
	if v == nil {
		panic(ErrUnknownCreator)
	}
	return v.(*Creator)
}

// mustPayment returns the paying user and the ugnot they sent with this
// call. Only direct user calls are accepted, so that the coins reported by
// OriginSend really landed in this realm on behalf of the caller.
func mustPayment(cur realm) (address, int64) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUserCall)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic(ErrBadPayment)
	}
	if sent[0].Amount > maxAmount {
		panic(ErrTooMuch)
	}
	return prev.Address(), sent[0].Amount
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
}

func mustName(name string) {
	n := len(strings.TrimSpace(name))
	if n == 0 || n > maxNameLen {
		panic(ErrBadName)
	}
}

func mustText(s string, max int) {
	if len(s) > max {
		panic(ErrBadText)
	}
}
