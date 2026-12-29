package integration

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"io"
	"net/http"
	"net/url"
	"testing"
	"time"

	jose "github.com/go-jose/go-jose/v4"
	"github.com/go-jose/go-jose/v4/jwt"

	"covey/internal/secrets/sealbox"
	"covey/internal/settings"
	"covey/internal/signin"
	"covey/internal/sso"
)

// signinStack is an installation with both providers set up, played by one
// fake each.
func signinStack(t *testing.T) (s *stack, google, apple *fakeIdP) {
	t.Helper()
	s = newStack(t)
	ctx := context.Background()
	google, apple = newFakeIdP(t), newFakeIdP(t)
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	der, _ := x509.MarshalPKCS8PrivateKey(key)
	apple.checkSecret = func(raw string) bool {
		tok, err := jwt.ParseSigned(raw, []jose.SignatureAlgorithm{jose.ES256})
		if err != nil || tok.Headers[0].KeyID != "KEY1234567" {
			return false
		}
		var c jwt.Claims
		return tok.Claims(&key.PublicKey, &c) == nil && c.Issuer == "TEAM123456" && c.Subject == apple.clientID &&
			c.Audience.Contains("https://appleid.apple.com") && c.Expiry.Time().After(time.Now())
	}
	mk, _ := sealbox.GenerateMasterKey()
	box, _ := sealbox.New(mk)
	s.srv.SSO = &sso.Service{Pool: s.pool, Box: box}
	s.srv.Signin = &signin.Service{Pool: s.pool, Box: box, Settings: s.settings, SSORequired: s.srv.SSO.PasswordRefused,
		Issuers: map[string]string{signin.Google: google.srv.URL, signin.Apple: apple.srv.URL}}

	if got := s.srv.Signin.Offered(ctx); len(got) != 0 {
		t.Fatalf("offered without a configuration: %v", got)
	}
	for k, v := range map[string]string{settings.SigninGoogleID: google.clientID, settings.SigninAppleID: apple.clientID,
		settings.SigninAppleTeam: "TEAM123456", settings.SigninAppleKey: "KEY1234567"} {
		if err := s.settings.Set(ctx, k, v, nil); err != nil {
			t.Fatal(err)
		}
	}
	for k, v := range map[string]string{settings.SigninGoogleSecret: "google-secret",
		settings.SigninApplePrivateKey: string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}))} {
		if err := s.settings.SetSecret(ctx, k, v, nil); err != nil {
			t.Fatal(err)
		}
	}
	return s, google, apple
}

func (f *fakeIdP) carry(claims map[string]any) {
	f.mu.Lock()
	f.next = claims
	f.mu.Unlock()
}

// through sends the browser to an address and answers where it ended up. For
// Apple it also plays the page that posts the answer.
func through(t *testing.T, s *stack, c *apiClient, provider, to string) *url.URL {
	t.Helper()
	resp, err := c.http.Get(to)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if provider == signin.Apple && resp.Request.URL.Path == "/authorize" {
		var a map[string]string
		if err := json.NewDecoder(resp.Body).Decode(&a); err != nil {
			t.Fatal(err)
		}
		back, err := c.http.PostForm(s.http.URL+"/api/signin/apple/callback", url.Values{"code": {a["code"]},
			"state": {a["state"]}, "user": {`{"name":{"firstName":"Ada","lastName":"Example"}}`}})
		if err != nil {
			t.Fatal(err)
		}
		io.Copy(io.Discard, back.Body)
		back.Body.Close()
		return back.Request.URL
	}
	io.Copy(io.Discard, resp.Body)
	return resp.Request.URL
}

func comeIn(t *testing.T, s *stack, f *fakeIdP, provider string, claims map[string]any) (*apiClient, string) {
	t.Helper()
	f.carry(claims)
	c := &apiClient{t: t, base: s.http.URL, http: &http.Client{Jar: newJar()}}
	return c, ssoError(through(t, s, c, provider, s.http.URL+"/api/signin/"+provider+"/start"))
}

func (c *apiClient) email() any {
	c.t.Helper()
	return c.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK)["Email"]
}

// Who gets which account (#1017).
func TestSigninFindsTheAccount(t *testing.T) {
	s, google, apple := signinStack(t)
	ctx := context.Background()
	s.mitglied(t, "anna@gmail.com", "Anna", "agent_owner", "anna-passwort")
	s.mitglied(t, "ben@test.local", "Ben", "agent_owner", "ben-passwort")
	s.mitglied(t, "ops@gmail.com", "Ops", "auditor", "ops-passwort")
	if _, err := s.pool.Exec(ctx, `UPDATE accounts SET platform_role='system_admin' WHERE email='ops@gmail.com'`); err != nil {
		t.Fatal(err)
	}

	c, code := comeIn(t, s, google, signin.Google, map[string]any{"sub": "g-anna", "email": "Anna@gmail.com", "email_verified": true})
	if code != "" || c.email() != "anna@gmail.com" {
		t.Fatalf("an existing account did not sign in: %q", code)
	}
	// The identity counts from now on, not the address.
	if c, code = comeIn(t, s, google, signin.Google, map[string]any{"sub": "g-anna", "email": "new@gmail.com", "email_verified": true}); code != "" || c.email() != "anna@gmail.com" {
		t.Fatalf("the account was lost with the address: %q", code)
	}
	for name, tc := range map[string]struct {
		claims map[string]any
		want   string
	}{
		"not verified":                {map[string]any{"sub": "x1", "email": "anna@gmail.com", "email_verified": false}, "signin_no_email"},
		"no address":                  {map[string]any{"sub": "x2"}, "signin_no_email"},
		"another identity":            {map[string]any{"sub": "x3", "email": "anna@gmail.com", "email_verified": true}, "signin_taken"},
		"address Google does not run": {map[string]any{"sub": "x4", "email": "ben@test.local", "email_verified": true}, "signin_connect_first"},
		"system admin":                {map[string]any{"sub": "x5", "email": "ops@gmail.com", "email_verified": true}, "signin_connect_first"},
		"nobody here":                 {map[string]any{"sub": "x6", "email": "who@gmail.com", "email_verified": true}, "signin_no_account"},
	} {
		if c, code := comeIn(t, s, google, signin.Google, tc.claims); code != tc.want {
			t.Errorf("%s: %q, want %q", name, code, tc.want)
		} else {
			c.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusUnauthorized)
		}
	}
	// A Workspace account is Google's to vouch for.
	if _, code := comeIn(t, s, google, signin.Google, map[string]any{"sub": "g-ben", "email": "ben@test.local", "email_verified": true, "hd": "test.local"}); code != "" {
		t.Errorf("a Workspace address was refused: %q", code)
	}

	// Registration open: a new account, with Apple's string for a boolean and
	// the name from the form.
	s.workingMailer(t)
	if err := s.settings.Set(ctx, settings.SignupMode, settings.ModeOpen, nil); err != nil {
		t.Fatal(err)
	}
	ada := map[string]any{"sub": "a-ada", "email": "x7@privaterelay.appleid.com", "email_verified": "true"}
	c, code = comeIn(t, s, apple, signin.Apple, ada)
	if code != "" {
		t.Fatalf("no account through Apple: %q", code)
	}
	if me := c.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK); me["DisplayName"] != "Ada Example" {
		t.Errorf("name: %v", me["DisplayName"])
	}
	// It has no password: Apple is the last way in, and a fresh sign-in is
	// what deletes the account.
	c.expect(http.MethodDelete, "/api/v1/me/signins/apple", nil, http.StatusConflict)
	if _, err := s.pool.Exec(ctx, `UPDATE http_sessions SET created_at=now()-interval '1 hour'`); err != nil {
		t.Fatal(err)
	}
	c.expect(http.MethodPost, "/api/v1/me/account/delete", map[string]string{}, http.StatusForbidden)
	c, _ = comeIn(t, s, apple, signin.Apple, ada)
	c.expect(http.MethodPost, "/api/v1/me/account/delete", map[string]string{}, http.StatusOK)
}

// An answer is worth something once, and only in the browser that asked.
func TestSigninBelongsToTheBrowser(t *testing.T) {
	s, google, _ := signinStack(t)
	s.mitglied(t, "anna@gmail.com", "Anna", "agent_owner", "anna-passwort")
	google.carry(map[string]any{"sub": "g-anna", "email": "anna@gmail.com", "email_verified": true})
	c := &apiClient{t: t, base: s.http.URL, http: &http.Client{Jar: newJar()}}
	var callback string
	c.http.CheckRedirect = func(r *http.Request, _ []*http.Request) error {
		if r.URL.Path == "/api/signin/google/callback" {
			callback = r.URL.String()
			return http.ErrUseLastResponse
		}
		return nil
	}
	through(t, s, c, signin.Google, s.http.URL+"/api/signin/google/start")
	c.http.CheckRedirect = nil

	other := &apiClient{t: t, base: s.http.URL, http: &http.Client{Jar: newJar()}}
	if code := ssoError(through(t, s, other, signin.Google, callback)); code != "expired" {
		t.Errorf("another browser: %q", code)
	}
	through(t, s, other, signin.Google, s.http.URL+"/api/signin/google/start?x=1") // signs the other browser in on its own
	if code := ssoError(through(t, s, c, signin.Google, callback)); code != "" {
		t.Errorf("the browser that asked: %q", code)
	}
	if code := ssoError(through(t, s, c, signin.Google, callback)); code != "expired" {
		t.Errorf("a second time: %q", code)
	}
}

func TestSigninConnectAndDisconnect(t *testing.T) {
	s, _, apple := signinStack(t)
	ctx := context.Background()
	s.mitglied(t, "ben@test.local", "Ben", "agent_owner", "ben-passwort")
	s.mitglied(t, "eve@test.local", "Eve", "agent_owner", "eve-passwort")
	ben, eve := login(t, s, "ben@test.local", "ben-passwort"), login(t, s, "eve@test.local", "eve-passwort")
	hidden := map[string]any{"sub": "a-ben", "email": "b1@privaterelay.appleid.com", "email_verified": true, "is_private_email": "true"}
	connect := func(c *apiClient) string {
		apple.carry(hidden)
		to := c.expect(http.MethodPost, "/api/v1/me/signins/apple", nil, http.StatusOK)["url"].(string)
		return through(t, s, c, signin.Apple, to).Query().Get("signin_error")
	}
	if code := connect(ben); code != "" {
		t.Fatalf("connecting: %q", code)
	}
	if c, code := comeIn(t, s, apple, signin.Apple, hidden); code != "" || c.email() != "ben@test.local" {
		t.Fatalf("the connected sign-in: %q", code)
	}
	if code := connect(eve); code != "signin_taken" {
		t.Errorf("somebody else's identity: %q", code)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE accounts SET email_verified_at=NULL WHERE email='eve@test.local'`); err != nil {
		t.Fatal(err)
	}
	if code := connect(eve); code != "signin_unconfirmed" {
		t.Errorf("an unconfirmed account: %q", code)
	}

	// Required single sign-on closes this way, connected or not.
	if _, err := s.pool.Exec(ctx, `WITH o AS (SELECT org_id FROM humans WHERE email='ben@test.local' LIMIT 1),
		c AS (INSERT INTO org_sso (org_id, issuer, client_id, secret_nonce, secret_ct, default_role, required)
			SELECT org_id, 'https://idp.example.org', 'c', '', '', 'auditor', true FROM o)
		INSERT INTO org_sso_domains (domain, org_id, token, verified_at) SELECT 'test.local', org_id, 't', now() FROM o`); err != nil {
		t.Fatal(err)
	}
	if _, code := comeIn(t, s, apple, signin.Apple, hidden); code != "signin_sso_required" {
		t.Errorf("around required single sign-on: %q", code)
	}
	if _, err := s.pool.Exec(ctx, `DELETE FROM org_sso`); err != nil {
		t.Fatal(err)
	}

	ben.expect(http.MethodDelete, "/api/v1/me/signins/apple", nil, http.StatusNoContent)
	if _, code := comeIn(t, s, apple, signin.Apple, hidden); code != "signin_no_account" {
		t.Errorf("after disconnecting: %q", code)
	}
}
