package regulars

import (
	"math/bits"
	"strconv"
	"strings"
	"time"
)

const (
	minPeriod = time.Minute
	maxPeriod = 366 * 24 * time.Hour

	// maxAmount caps any single price or deposit at 1 billion GNOT, so that
	// sums of deposits can never overflow int64.
	maxAmount int64 = 1_000_000_000_000_000

	// maxHorizon caps how far ahead a membership can run: 200 years.
	maxHorizon int64 = 200 * 366 * 24 * 3600
)

// mulDiv returns floor(a*b/c) for non-negative a, b and positive c, using a
// 128-bit intermediate product so that a*b cannot overflow. ok is false if
// the result does not fit in an int64.
func mulDiv(a, b, c int64) (res int64, ok bool) {
	if a < 0 || b < 0 || c <= 0 {
		panic("mulDiv: invalid operands")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		return 0, false
	}
	q, _ := bits.Div64(hi, lo, uint64(c))
	if q > uint64(1<<63-1) {
		return 0, false
	}
	return int64(q), true
}

// accruedAt returns how much of a deposit has streamed to the creator at
// time now, for a subscription that started at start and pays price ugnot
// every period. It never exceeds deposit, and it reaches deposit exactly at
// endsAt (see paidUntil).
func accruedAt(start, now time.Time, deposit, price int64, period time.Duration) int64 {
	if !now.After(start) {
		return 0
	}
	if !now.Before(paidUntil(start, deposit, price, period)) {
		return deposit
	}
	elapsed := int64(now.Sub(start) / time.Second)
	periodSec := int64(period / time.Second)
	got, ok := mulDiv(price, elapsed, periodSec)
	if !ok || got > deposit {
		return deposit
	}
	return got
}

// paidUntil returns the time at which a deposit is fully streamed out.
func paidUntil(start time.Time, deposit, price int64, period time.Duration) time.Time {
	periodSec := int64(period / time.Second)
	secs, ok := mulDiv(deposit, periodSec, price)
	if !ok || secs > maxHorizon {
		// Far beyond any realistic horizon. Capping keeps time.Duration
		// (int64 nanoseconds, about 292 years) from overflowing.
		secs = maxHorizon
	}
	return start.Add(time.Duration(secs) * time.Second)
}

// parsePeriod parses a billing period such as "30d", "12h" or "10m".
func parsePeriod(s string) (time.Duration, error) {
	s = strings.TrimSpace(strings.ToLower(s))
	if len(s) < 2 {
		return 0, ErrBadPeriod
	}
	unit := s[len(s)-1]
	n, err := strconv.Atoi(s[:len(s)-1])
	if err != nil || n <= 0 {
		return 0, ErrBadPeriod
	}
	var d time.Duration
	switch unit {
	case 'm':
		d = time.Minute
	case 'h':
		d = time.Hour
	case 'd':
		d = 24 * time.Hour
	default:
		return 0, ErrBadPeriod
	}
	if int64(n) > int64(maxPeriod/d) {
		return 0, ErrBadPeriod
	}
	d = time.Duration(n) * d
	if d < minPeriod || d > maxPeriod {
		return 0, ErrBadPeriod
	}
	return d, nil
}

// formatPeriod renders a period in the largest exact unit.
func formatPeriod(d time.Duration) string {
	day := 24 * time.Hour
	switch {
	case d%day == 0:
		n := int64(d / day)
		if n == 1 {
			return "day"
		}
		return strconv.FormatInt(n, 10) + " days"
	case d%time.Hour == 0:
		n := int64(d / time.Hour)
		if n == 1 {
			return "hour"
		}
		return strconv.FormatInt(n, 10) + " hours"
	default:
		n := int64(d / time.Minute)
		if n == 1 {
			return "minute"
		}
		return strconv.FormatInt(n, 10) + " minutes"
	}
}

// formatGNOT renders an ugnot amount as GNOT with up to 6 decimals.
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:]
		f = strings.TrimRight(f, "0")
		s += "." + f
	}
	return s + " GNOT"
}
