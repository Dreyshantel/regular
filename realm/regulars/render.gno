package regulars

import (
	"strconv"
	"strings"
	"time"
)

// Render serves the realm's pages on gnoweb:
//
//	""                 home: what this is and every creator
//	"c/<address>"      a creator's page, with tiers and join links
//	"m/<address>"      a member's memberships
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "c/"):
		return renderCreator(address(strings.TrimPrefix(path, "c/")))
	case strings.HasPrefix(path, "m/"):
		return renderMember(address(strings.TrimPrefix(path, "m/")))
	default:
		return "# Not found\n\n[Back to Regulars](" + realmURL("") + ")\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Regulars\n\n")
	b.WriteString("Memberships for gno.land creators. Fans prepay in GNOT, the deposit streams to the creator second by second, and fans can cancel any time to get back what has not streamed yet.\n\n")
	b.WriteString("Any realm can check membership with one import: `regulars.IsMember(creator, member)`.\n\n")
	b.WriteString("**Start:** [open your creator page](" + txURL("Register", "") + ") · [look up your memberships](" + realmURL("m/") + "your-address)\n\n")
	b.WriteString("## Creators\n\n")
	if creators.Size() == 0 {
		b.WriteString("No creators yet. Be the first.\n")
		return b.String()
	}
	b.WriteString("| Creator | Tiers | Members |\n|---|---|---|\n")
	creators.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Creator)
		open := 0
		for _, t := range c.Tiers {
			if !t.Retired {
				open++
			}
		}
		b.WriteString("| [" + escape(c.Name) + "](" + realmURL("c/"+c.Addr.String()) + ") | " +
			strconv.Itoa(open) + " | " + strconv.Itoa(MemberCount(c.Addr)) + " |\n")
		return false
	})
	return b.String()
}

func renderCreator(addr address) string {
	v := creators.Get(addr.String())
	if v == nil {
		return "# Unknown creator\n\n[Back to Regulars](" + realmURL("") + ")\n"
	}
	c := v.(*Creator)
	now := time.Now()
	var b strings.Builder
	b.WriteString("# " + escape(c.Name) + "\n\n")
	if c.Bio != "" {
		b.WriteString(escape(c.Bio) + "\n\n")
	}
	b.WriteString("`" + c.Addr.String() + "` · " + plural(MemberCount(c.Addr), "active member") + " · " +
		formatGNOT(c.claimed) + " paid out\n\n")

	b.WriteString("## Tiers\n\n")
	hasOpen := false
	for _, t := range c.Tiers {
		if t.Retired {
			continue
		}
		hasOpen = true
		b.WriteString("### " + escape(t.Name) + " · " + formatGNOT(t.Price) + " per " + formatPeriod(t.Period) + "\n\n")
		if t.Description != "" {
			b.WriteString(escape(t.Description) + "\n\n")
		}
		b.WriteString("[Join " + escape(t.Name) + "](" +
			txURL("Subscribe", "creator="+c.Addr.String()+"&tierID="+strconv.Itoa(t.ID)+"&.send="+strconv.FormatInt(t.Price, 10)+denom) +
			") · pays for the first " + formatPeriod(t.Period) + "; send more to prepay longer · tier " + strconv.Itoa(t.ID) + "\n\n")
	}
	if !hasOpen {
		b.WriteString("No open tiers yet.\n\n")
	}

	b.WriteString("## Members\n\n")
	if c.subs.Size() == 0 {
		b.WriteString("No members yet.\n\n")
	} else {
		b.WriteString("| Member | Tier | Until |\n|---|---|---|\n")
		c.subs.Iterate("", "", func(_ string, v any) bool {
			s := v.(*Sub)
			m := s.view(now)
			until := m.Until.UTC().Format("2006-01-02 15:04 UTC")
			if !m.Active {
				until += " (lapsed)"
			}
			b.WriteString("| " + shortAddr(s.Member) + " | " + escape(m.TierName) + " | " + until + " |\n")
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString("**Creator tools:** " + formatGNOT(Claimable(c.Addr)) + " ready · [claim](" + txURL("Claim", "") +
		") · [add a tier](" + txURL("AddTier", "") + ")\n\n")
	b.WriteString("[Back to Regulars](" + realmURL("") + ")\n")
	return b.String()
}

func renderMember(addr address) string {
	var b strings.Builder
	b.WriteString("# Memberships of " + shortAddr(addr) + "\n\n")
	ms := memberSubs(addr, false)
	if ms == nil || ms.Size() == 0 {
		b.WriteString("No memberships.\n\n[Back to Regulars](" + realmURL("") + ")\n")
		return b.String()
	}
	now := time.Now()
	b.WriteString("| Creator | Tier | Until | Refundable now | |\n|---|---|---|---|---|\n")
	ms.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Sub)
		m := s.view(now)
		until := m.Until.UTC().Format("2006-01-02 15:04 UTC")
		if !m.Active {
			until += " (lapsed)"
		}
		actions := "[renew](" + txURL("Renew", "creator="+s.Creator.String()+"&.send="+strconv.FormatInt(s.Price, 10)+denom) + ")"
		if m.Remaining > 0 {
			actions += " · [cancel](" + txURL("Cancel", "creator="+s.Creator.String()) + ")"
		}
		b.WriteString("| [" + escape(CreatorName(s.Creator)) + "](" + realmURL("c/"+s.Creator.String()) + ") | " +
			escape(m.TierName) + " | " + until + " | " + formatGNOT(m.Remaining) + " | " + actions + " |\n")
		return false
	})
	b.WriteString("\n[Back to Regulars](" + realmURL("") + ")\n")
	return b.String()
}

// selfPath is this realm's path without the domain, e.g. /r/tavern/regulars.
var selfPath string

func init(cur realm) {
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

func realmPath() string {
	return selfPath
}

func realmURL(sub string) string {
	if sub == "" {
		return realmPath()
	}
	return realmPath() + ":" + sub
}

func txURL(fn, query string) string {
	u := realmPath() + "$help&func=" + fn
	if query != "" {
		u += "&" + query
	}
	return u
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// escape keeps user text from breaking out of the markdown around it.
func escape(s string) string {
	r := strings.NewReplacer(
		"\n", " ", "|", "\\|", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "`", "'",
	)
	return r.Replace(s)
}

func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return strconv.Itoa(n) + " " + word + "s"
}
