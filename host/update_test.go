package main

import (
	"os"
	"testing"
)

func TestNewer(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{
		{"0.2.0", "0.1.0", true}, {"0.10.0", "0.9.9", true}, {"1.0", "0.9.9", true},
		{"0.2.0", "0.2.0", false}, {"0.1.9", "0.2.0", false}, {"0.2", "0.2.0", false}, {"junk", "0.0.1", false},
	} {
		if got := newer(c.a, c.b); got != c.want {
			t.Errorf("newer(%q, %q) = %v", c.a, c.b, got)
		}
	}
}

// testdata holds a list signed with the release key.
func TestVerifyList(t *testing.T) {
	data, _ := os.ReadFile("testdata/host-update.json")
	sig, _ := os.ReadFile("testdata/host-update.json.sig")
	l, err := verifyList(data, sig)
	if err != nil || l.Version != "0.2.0" || len(l.Assets) != 3 {
		t.Fatalf("signed list refused: %v %+v", err, l)
	}
	// One changed byte, as someone pointing hosts at another file would need.
	tampered := append([]byte{}, data...)
	tampered[len(tampered)/2] ^= 1
	if _, err := verifyList(tampered, sig); err == nil {
		t.Fatal("a changed list was accepted")
	}
	if _, err := verifyList(data, []byte("AAAA")); err == nil {
		t.Fatal("a list with a bad signature was accepted")
	}
}

func TestDownloadAllowed(t *testing.T) {
	for _, u := range []string{"https://github.com/unafk/unafk/releases/download/v0.2.3/x.zip", "https://github.com/karvidsson/unafk/releases/download/v0.2.0/x.zip"} {
		if !downloadAllowed(u) {
			t.Errorf("the project's own release file %s was refused", u)
		}
	}
	for _, u := range []string{"https://example.com/x.zip", "http://github.com/unafk/unafk/releases/download/x", "https://github.com/unafk/other/releases/download/x", "https://github.com/someone/else/releases/download/x"} {
		if downloadAllowed(u) {
			t.Errorf("%s was allowed", u)
		}
	}
}
