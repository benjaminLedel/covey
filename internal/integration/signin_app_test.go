package integration

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/url"
	"strings"
	"testing"

	"covey/internal/settings"
	"covey/internal/signin"
)

const appVerifier = "a-secret-only-this-app-knows"

func challengeOf(verifier string) string {
	sum := sha256.Sum256([]byte(verifier))
	return base64.RawURLEncoding.EncodeToString(sum[:])
}

// appSignin is the app's part: it starts with its challenge, and its window
// closes with the first covey:// address.
func appSignin(t *testing.T, s *stack, f *fakeIdP, provider string, claims map[string]any, extra string) (*apiClient, *url.URL) {
	t.Helper()
	f.carry(claims)
	c := &apiClient{t: t, base: s.http.URL, http: &http.Client{Jar: newJar()}}
	var last *url.URL
	c.http.CheckRedirect = func(r *http.Request, _ []*http.Request) error {
		last = r.URL
		if r.URL.Scheme == "covey" || r.URL.Path == "/pair" {
			return http.ErrUseLastResponse
		}
		return nil
	}
	through(t, s, c, provider, s.http.URL+"/api/signin/"+provider+"/start?app="+challengeOf(appVerifier)+extra)
	c.http.CheckRedirect = nil
	return c, last
}

func redeemWith(t *testing.T, s *stack, code, verifier string) (int, string) {
	t.Helper()
	raw, _ := json.Marshal(map[string]any{"code": code, "device": "phone", "verifier": verifier, "all_orgs": true})
	resp, err := http.Post(s.http.URL+"/api/v1/auth/pair", "application/json", bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out.Token
}

// A sign-in the app started ends in a key for that app, and in nothing else (#1019).
func TestSigninFromTheApp(t *testing.T) {
	s, google, _ := signinStack(t)
	s.mitglied(t, "anna@gmail.com", "Anna", "agent_owner", "anna-passwort")
	anna := map[string]any{"sub": "g-anna", "email": "anna@gmail.com", "email_verified": true}

	c, back := appSignin(t, s, google, signin.Google, anna, "&window=1")
	code := back.Query().Get("code")
	if back.Scheme != "covey" || back.Host != "signin" || !strings.HasPrefix(code, "coveypair_") {
		t.Fatalf("the app's window ended at %s", back)
	}
	// The browser is not signed in by it.
	c.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusUnauthorized)

	// Whoever catches the link has no use for it, and does not spoil it either.
	for _, v := range []string{"", "another secret"} {
		if st, _ := redeemWith(t, s, code, v); st != http.StatusUnauthorized {
			t.Errorf("redeemed with verifier %q: %d", v, st)
		}
	}
	st, key := redeemWith(t, s, code, appVerifier)
	if st != http.StatusCreated {
		t.Fatalf("the app that asked: %d", st)
	}
	if resp := bearer(t, s, key, http.MethodGet, "/api/v1/auth/me", nil); resp.StatusCode != http.StatusOK {
		t.Errorf("the key does not work: %d", resp.StatusCode)
	}
	if st, _ := redeemWith(t, s, code, appVerifier); st != http.StatusUnauthorized {
		t.Errorf("a second time: %d", st)
	}

	// The other way round: an app waiting for its sign-in takes no code that
	// somebody made in their own account.
	foreign := login(t, s, "admin@test.local", "admin-passwort").
		expect(http.MethodPost, "/api/v1/auth/pairings", nil, http.StatusCreated)["code"].(string)
	if st, _ := redeemWith(t, s, foreign, appVerifier); st != http.StatusUnauthorized {
		t.Errorf("a code from elsewhere: %d", st)
	}

	// An ordinary browser gets the page that opens the app.
	if _, back = appSignin(t, s, google, signin.Google, anna, ""); back.Path != "/pair" || back.Query().Get("code") == "" {
		t.Errorf("the browser ended at %s", back)
	}
	// What goes wrong is said in the app.
	if _, back = appSignin(t, s, google, signin.Google, map[string]any{"sub": "x", "email": "who@gmail.com", "email_verified": true}, "&window=1"); back.Query().Get("error") != "signin_no_account" {
		t.Errorf("nobody here: %s", back)
	}
	// A challenge that is none starts nothing.
	resp, err := (&http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}).
		Get(s.http.URL + "/api/signin/google/start?app=short&window=1")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if to := resp.Header.Get("Location"); to != "covey://signin?error=expired" {
		t.Errorf("a bad challenge: %s", to)
	}
}

// An account that came through Apple can be deleted from the app, and Apple
// gets its token back (#1019).
func TestSigninFromTheAppDeletesTheAccount(t *testing.T) {
	s, _, apple := signinStack(t)
	ctx := context.Background()
	s.workingMailer(t)
	if err := s.settings.Set(ctx, settings.SignupMode, settings.ModeOpen, nil); err != nil {
		t.Fatal(err)
	}
	ada := map[string]any{"sub": "a-ada", "email": "x7@privaterelay.appleid.com", "email_verified": "true"}
	_, back := appSignin(t, s, apple, signin.Apple, ada, "&window=1")
	st, key := redeemWith(t, s, back.Query().Get("code"), appVerifier)
	if st != http.StatusCreated {
		t.Fatalf("redeem: %d, window ended at %s", st, back)
	}
	del := func(key string) int {
		resp := bearer(t, s, key, http.MethodPost, "/api/v1/me/account/delete", map[string]string{})
		resp.Body.Close()
		return resp.StatusCode
	}
	// The token is not readable where it lies.
	var plain bool
	if err := s.pool.QueryRow(ctx, `SELECT position('rt-'::bytea in refresh_ciphertext) > 0 FROM account_signins WHERE subject='a-ada'`).Scan(&plain); err != nil || plain {
		t.Errorf("the refresh token is stored open or not at all: %v", err)
	}
	// Later the key alone is not enough.
	age := func(by string) {
		for _, q := range []string{`UPDATE device_pairings SET redeemed_at=redeemed_at` + by, `UPDATE api_keys SET created_at=created_at` + by} {
			if _, err := s.pool.Exec(ctx, q); err != nil {
				t.Fatal(err)
			}
		}
	}
	age(`-interval '11 minutes'`)
	if st := del(key); st != http.StatusForbidden {
		t.Fatalf("an old key deleted the account: %d", st)
	}
	age(`+interval '11 minutes'`)
	if st := del(key); st != http.StatusOK {
		t.Fatalf("delete right after the sign-in: %d", st)
	}
	apple.mu.Lock()
	defer apple.mu.Unlock()
	if len(apple.revoked) != 1 || apple.revoked[0] != "rt-"+apple.clientID {
		t.Errorf("revoked at Apple: %v", apple.revoked)
	}
}
