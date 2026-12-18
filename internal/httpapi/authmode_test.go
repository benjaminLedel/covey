package httpapi

import (
	"covey/internal/accounts"
	"covey/internal/identity"
	"covey/internal/sso"
	"net/http/httptest"
	"testing"
)

func TestAuthMode(t *testing.T) {
	p := &sso.LoginPolicy{Domains: []string{"example.org"}, LocalOnly: []string{"ops@example.org"}}
	for _, addr := range []string{"0.0.0.0:8496", "localhost:8496", "127.0.0.1:0", "127.0.0.1:65536", "[::]:8496"} {
		if _, err := ParseAuthMode("sso_only", "example.org", addr, p); err == nil {
			t.Fatal(addr)
		}
	}
	for _, args := range [][2]string{{"default", "example.org"}, {"sso_only", ""}, {"sso_only", "other.example"}, {"unknown", ""}} {
		if _, err := ParseAuthMode(args[0], args[1], "", p); err == nil {
			t.Fatal(args)
		}
	}
	m, err := ParseAuthMode("default", "", "", nil)
	if err != nil || m != (AuthMode{}) {
		t.Fatal(m, err)
	}
	if _, err := ParseAuthMode("sso_only", "example.org", "127.0.0.1:8496", nil); err == nil {
		t.Fatal("unrestricted recovery")
	}
	m, err = ParseAuthMode("sso_only", "example.org", "127.0.0.1:8496", p)
	if err != nil {
		t.Fatal(err)
	}
	s := Server{AuthMode: m, SSO: &sso.Service{LoginPolicy: p}}
	r := httptest.NewRequest("GET", "http://127.0.0.1:8496/", nil)
	r.Header.Set("X-Forwarded-For", "127.0.0.1")
	r.RemoteAddr = "127.0.0.1:1234"
	for _, pr := range []identity.Principal{{PlatformRole: accounts.RoleSystemAdmin, ViaAPIKey: true}, {Email: "ops@example.org"}} {
		if s.permittedPrincipal(r, pr) {
			t.Fatal("public recovery")
		}
	}
	if !s.permittedPrincipal(r, identity.Principal{Email: "user@example.org", ViaAPIKey: true}) {
		t.Fatal("ordinary API key")
	}
}
