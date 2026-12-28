package connect

import (
	"net/url"
	"strings"
	"testing"

	"golang.org/x/oauth2"
)

func TestWhatIsAskedForAndGranted(t *testing.T) {
	ms := Providers()["microsoft"]
	caps := only([]string{"mail:write", "calendar:read", "nonsense"})
	if got := strings.Join(caps, " "); got != "mail:read mail:write calendar:read" {
		t.Fatalf("writing contains reading: %s", got)
	}
	c := ms.config(Client{ID: "id", Secret: "s"}, "https://covey.example.org/api/connect/callback", caps)
	u, err := url.Parse(c.AuthCodeURL("state", ms.params...))
	if err != nil {
		t.Fatal(err)
	}
	if u.Path != "/common/oauth2/v2.0/authorize" || u.Query().Get("scope") != "offline_access User.Read Mail.ReadWrite Mail.Send Calendars.Read" {
		t.Fatalf("asked: %s", u)
	}
	if c := ms.config(Client{Tenant: "../evil"}, "", nil); strings.Contains(c.Endpoint.TokenURL, "..") && !strings.Contains(c.Endpoint.TokenURL, "..%2F") {
		t.Fatalf("the tenant leads elsewhere: %s", c.Endpoint.TokenURL)
	}
	for scope, want := range map[string]string{
		"": "mail:read mail:write calendar:read", // left out: as asked
		"User.Read Mail.ReadWrite Mail.Send Calendars.Read":                           "mail:read mail:write calendar:read",
		"https://graph.microsoft.com/mail.readwrite https://graph.microsoft.com/x":    "", // no sending, and reading was not named
		"openid profile https://graph.microsoft.com/Calendars.ReadWrite User.Read":    "calendar:read calendar:write",
		"https://graph.microsoft.com/Mail.Read https://graph.microsoft.com/User.Read": "mail:read",
	} {
		tok := (&oauth2.Token{}).WithExtra(map[string]any{"scope": scope})
		if got := strings.Join(ms.granted(tok, caps), " "); got != want {
			t.Errorf("%q grants %q, want %q", scope, got, want)
		}
	}
	for _, p := range Providers() {
		for _, k := range Capabilities {
			if len(p.scopes[k]) == 0 {
				t.Errorf("%s: %s asks for nothing", p.Name, k)
			}
		}
	}
}
