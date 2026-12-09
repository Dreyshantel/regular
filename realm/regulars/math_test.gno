package regulars

import (
	"testing"
	"time"
)

func TestMulDiv(t *testing.T) {
	cases := []struct {
		a, b, c int64
		want    int64
		ok      bool
	}{
		{10, 3, 4, 7, true},
		{0, 5, 7, 0, true},
		{1_000_000_000_000_000, 31_622_400, 31_622_400, 1_000_000_000_000_000, true}, // a*b overflows int64, result does not
		{1 << 62, 4, 2, 1<<63 - 2, false},                                            // result overflows int64... (2^63)
		{1 << 62, 4, 1, 0, false},                                                    // hi >= c
		{9_000_000_000_000_000_000 / 3, 3, 3, 3_000_000_000_000_000_000, true},
	}
	for i, tc := range cases {
		got, ok := mulDiv(tc.a, tc.b, tc.c)
		if ok != tc.ok || (ok && got != tc.want) {
			t.Errorf("case %d: mulDiv(%d,%d,%d) = %d,%v; want %d,%v", i, tc.a, tc.b, tc.c, got, ok, tc.want, tc.ok)
		}
	}
}

func TestAccruedAt(t *testing.T) {
	start := time.Unix(1_700_000_000, 0)
	month := 30 * 24 * time.Hour
	price := int64(10_000_000) // 10 GNOT a month
	deposit := 3 * price       // three months prepaid

	at := func(d time.Duration) int64 { return accruedAt(start, start.Add(d), deposit, price, month) }

	if got := at(-time.Hour); got != 0 {
		t.Errorf("before start: got %d", got)
	}
	if got := at(0); got != 0 {
		t.Errorf("at start: got %d", got)
	}
	if got := at(month / 2); got != price/2 {
		t.Errorf("half a month: got %d want %d", got, price/2)
	}
	if got := at(month); got != price {
		t.Errorf("one month: got %d want %d", got, price)
	}
	if got := at(3*month - time.Second); got >= deposit || got < deposit-4 {
		t.Errorf("one second before the end: got %d", got)
	}
	if got := at(3 * month); got != deposit {
		t.Errorf("at the end: got %d want %d", got, deposit)
	}
	if got := at(100 * month); got != deposit {
		t.Errorf("long after the end: got %d want %d", got, deposit)
	}

	// Monotonic, never above deposit, for an awkward price.
	odd := int64(7_777_777)
	prev := int64(0)
	for s := int64(0); s < int64(3*month/time.Second); s += 86_399 {
		a := accruedAt(start, start.Add(time.Duration(s)*time.Second), 2*odd+3, odd, month)
		if a < prev || a > 2*odd+3 {
			t.Fatalf("not monotonic or over deposit at %ds: %d (prev %d)", s, a, prev)
		}
		prev = a
	}
}

func TestPaidUntil(t *testing.T) {
	start := time.Unix(1_700_000_000, 0)
	day := 24 * time.Hour
	if got := paidUntil(start, 25_000_000, 10_000_000, 30*day); !got.Equal(start.Add(75 * day)) {
		t.Errorf("2.5 periods: got %v", got.Sub(start))
	}
	// Huge deposit at a tiny price must not overflow.
	got := paidUntil(start, maxAmount, 1, maxPeriod)
	if !got.After(start.Add(100 * 366 * day)) {
		t.Errorf("huge deposit: got %v", got.Sub(start))
	}
}

func TestParsePeriod(t *testing.T) {
	good := map[string]time.Duration{
		"1m":   time.Minute,
		"90m":  90 * time.Minute,
		"12h":  12 * time.Hour,
		"30d":  30 * 24 * time.Hour,
		" 7D ": 7 * 24 * time.Hour,
		"366d": maxPeriod,
	}
	for in, want := range good {
		got, err := parsePeriod(in)
		if err != nil || got != want {
			t.Errorf("parsePeriod(%q) = %v, %v; want %v", in, got, err, want)
		}
	}
	for _, in := range []string{"", "d", "0d", "-1d", "367d", "10s", "1w", "abc", "1.5d", "99999999999999d"} {
		if _, err := parsePeriod(in); err == nil {
			t.Errorf("parsePeriod(%q) should fail", in)
		}
	}
}

func TestFormat(t *testing.T) {
	if got := formatGNOT(5_000_000); got != "5 GNOT" {
		t.Errorf("got %q", got)
	}
	if got := formatGNOT(1_250_000); got != "1.25 GNOT" {
		t.Errorf("got %q", got)
	}
	if got := formatGNOT(7); got != "0.000007 GNOT" {
		t.Errorf("got %q", got)
	}
	if got := formatPeriod(30 * 24 * time.Hour); got != "30 days" {
		t.Errorf("got %q", got)
	}
	if got := formatPeriod(time.Hour); got != "hour" {
		t.Errorf("got %q", got)
	}
	if got := formatPeriod(10 * time.Minute); got != "10 minutes" {
		t.Errorf("got %q", got)
	}
}

func TestEscape(t *testing.T) {
	// User text cannot inject links, tables or HTML.
	if got := escape("a|b[c](d)\n<x>"); got != "a\\|b\\[c\\](d) &lt;x&gt;" {
		t.Fatalf("escape: %q", got)
	}
}
