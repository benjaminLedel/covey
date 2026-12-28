package secrets

import (
	"testing"
	"time"
)

func TestLoginSites(t *testing.T) {
	for in, want := range map[string]string{
		"example.org": "example.org", " https://Example.org/login?x=1 ": "example.org", "example.org:443": "example.org",
		"https://example.org:8443/": "example.org:8443", "example.org.": "example.org",
		"http://example.org": "", "": "", "https://": "", "https://ada@example.org": "", "javascript:alert(1)": "",
	} {
		if got, err := CleanSite(in); got != want || (err == nil) != (want != "") {
			t.Errorf("%q: %q, %v", in, got, err)
		}
	}
}

// The vectors of RFC 6238, appendix B, at six digits.
func TestLoginCodes(t *testing.T) {
	key, err := CleanCodeKey("gezd gnbv gy3t qojq gezd gnbv gy3t qojq")
	if err != nil {
		t.Fatal(err)
	}
	for at, want := range map[int64]string{59: "287082", 1111111109: "081804", 1234567890: "005924", 20000000000: "353130"} {
		if got, err := (Login{CodeKey: key}).Code(time.Unix(at, 0)); err != nil || got != want {
			t.Errorf("at %d: %s, %v", at, got, err)
		}
	}
	if got, err := CleanCodeKey("otpauth://totp/Example:ada?secret=" + key + "&issuer=Example"); err != nil || got != key {
		t.Errorf("from the address: %q, %v", got, err)
	}
	for _, bad := range []string{"123456", "not a key!", "otpauth://hotp/x?secret=" + key, "otpauth://totp/x?digits=8&secret=" + key} {
		if _, err := CleanCodeKey(bad); err == nil {
			t.Errorf("%q was taken", bad)
		}
	}
	if _, err := (Login{}).Code(time.Now()); err == nil {
		t.Error("a code without a key")
	}
}
