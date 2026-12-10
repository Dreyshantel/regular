package dropproof

import (
	"testing"
	"time"
)

func panicsWith(f func()) (msg string) {
	defer func() {
		if r := recover(); r != nil {
			if e, ok := r.(error); ok {
				msg = e.Error()
			} else {
				msg = "panic"
			}
		}
	}()
	f()
	return ""
}

func TestParseMilestones(t *testing.T) {
	ms := parseMilestones(" Wireframes : 5000000 : 7d ;Final design:15000000:36h")
	if len(ms) != 2 {
		t.Fatalf("want 2 milestones, got %d", len(ms))
	}
	if ms[0].Title != "Wireframes" || ms[0].Amount != 5_000_000 || ms[0].Deadline != 7*24*time.Hour || ms[0].Index != 0 {
		t.Fatalf("bad first milestone %+v", ms[0])
	}
	if ms[1].Title != "Final design" || ms[1].Amount != 15_000_000 || ms[1].Deadline != 36*time.Hour || ms[1].State != StatePending {
		t.Fatalf("bad second milestone %+v", ms[1])
	}
}

func TestParseMilestonesRejects(t *testing.T) {
	cases := []struct {
		in   string
		want error
	}{
		{"", ErrBadMilestones},
		{"only title", ErrBadMilestones},
		{"a:1", ErrBadMilestones},
		{"a:b:c:d", ErrBadMilestones},
		{":100:7d", ErrBadMilestoneTitle},
		{"a:0:7d", ErrBadAmount},
		{"a:-5:7d", ErrBadAmount},
		{"a:1.5:7d", ErrBadAmount},
		{"a:1000000000000001:7d", ErrBadAmount},
		{"a:100:7w", ErrBadDeadline},
		{"a:100:5m", ErrBadDeadline},
		{"a:100:366d", ErrBadDeadline},
		{"a:1:1d;b:1:1d;c:1:1d;d:1:1d;e:1:1d;f:1:1d;g:1:1d;h:1:1d;i:1:1d;j:1:1d;k:1:1d", ErrBadMilestones},
		{"a:100:7d;", ErrBadMilestones},
	}
	for _, c := range cases {
		got := panicsWith(func() { parseMilestones(c.in) })
		if got != c.want.Error() {
			t.Errorf("%q: want %q, got %q", c.in, c.want.Error(), got)
		}
	}
	// Ten milestones is the limit, and allowed.
	ms := parseMilestones("a:1:1d;b:1:1d;c:1:1d;d:1:1d;e:1:1d;f:1:1d;g:1:1d;h:1:1d;i:1:1d;j:1:1d")
	if len(ms) != 10 {
		t.Fatalf("want 10, got %d", len(ms))
	}
}

func TestParseDuration(t *testing.T) {
	ok := map[string]time.Duration{
		"10m": 10 * time.Minute,
		"48h": 48 * time.Hour,
		"3D":  72 * time.Hour,
		"60d": 60 * 24 * time.Hour,
	}
	for in, want := range ok {
		got, err := parseDuration(in, minReview, maxReview)
		if err != nil || got != want {
			t.Errorf("%q: got %v, %v", in, got, err)
		}
	}
	for _, in := range []string{"", "d", "0d", "-1h", "9m", "61d", "1y", "99999999999999999d", "1.5h"} {
		if _, err := parseDuration(in, minReview, maxReview); err == nil {
			t.Errorf("%q should be rejected", in)
		}
	}
}

func TestNormalizeHash(t *testing.T) {
	h := "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855"
	got, ok := normalizeHash(" " + h + " ")
	if !ok || got != "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" {
		t.Fatalf("got %q %v", got, ok)
	}
	for _, bad := range []string{"", "abc", h[:63], h + "0", "g" + h[1:], "0x" + h[2:]} {
		if _, ok := normalizeHash(bad); ok {
			t.Errorf("%q should be rejected", bad)
		}
	}
}

func TestMustTextRejectsControlCharacters(t *testing.T) {
	if got := panicsWith(func() { mustText("ok\nfine\ttoo", 1, 80, ErrBadTitle) }); got != "" {
		t.Fatalf("newline and tab are allowed, got %q", got)
	}
	if got := panicsWith(func() { mustText("bad\x00", 1, 80, ErrBadTitle) }); got != ErrBadTitle.Error() {
		t.Fatalf("NUL must be rejected, got %q", got)
	}
	if got := panicsWith(func() { mustText("", 1, 80, ErrBadTitle) }); got != ErrBadTitle.Error() {
		t.Fatalf("empty must be rejected, got %q", got)
	}
}

func TestQuote(t *testing.T) {
	cases := map[string]string{
		"plain":        `"plain"`,
		`say "hi"`:     `"say \"hi\""`,
		`back\slash`:   `"back\\slash"`,
		"line\nbreak":  `"line\nbreak"`,
		"bell\x07":     `"bell\u0007"`,
		"café ünïcode": `"café ünïcode"`,
	}
	for in, want := range cases {
		if got := quote(in); got != want {
			t.Errorf("quote(%q) = %s, want %s", in, got, want)
		}
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := map[int64]string{
		0:          "0 GNOT",
		1:          "0.000001 GNOT",
		1_500_000:  "1.5 GNOT",
		25_000_000: "25 GNOT",
	}
	for in, want := range cases {
		if got := formatGNOT(in); got != want {
			t.Errorf("formatGNOT(%d) = %q, want %q", in, got, want)
		}
	}
}
