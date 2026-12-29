// Package signin lets people sign in through a public provider, Apple or
// Google (#1017). Like internal/sso it is an OIDC client and leaves the ID
// tokens to go-oidc; it is a package of its own because the trust is another
// one. An organisation's provider speaks for that organisation's domains. A
// public provider speaks for nobody but the person in front of it, so what is
// decided here is which account that person gets:
//
//   - the one the identity is connected to, by provider and subject;
//   - else the one with the same address, but only where the provider is
//     authoritative for the address. That an address was verified at some time
//     does not say who holds it today;
//   - else a new one, where the installation takes registrations.
package signin

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
	jose "github.com/go-jose/go-jose/v4"
	"github.com/go-jose/go-jose/v4/jwt"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"golang.org/x/oauth2"

	"covey/internal/accounts"
	"covey/internal/secrets/sealbox"
	"covey/internal/settings"
)

const (
	Apple  = "apple"
	Google = "google"
)

// Providers in the order the sign-in page shows them.
var Providers = []string{Apple, Google}

// NoPassword is the password hash of an account that never had one. It is no
// PHC string, so no password verifies against it.
const NoPassword = "!signin"

// FlowTTL is how long a started sign-in may take, FlowCookie what it travels in.
const (
	FlowTTL    = 10 * time.Minute
	FlowCookie = "covey_signin_flow"
)

var (
	// ErrNotOffered: the provider is unknown or not configured here.
	ErrNotOffered = errors.New("signin: this provider is not offered on this installation")
	// ErrFlow: the sign-in was not started in this browser, or it expired.
	ErrFlow = errors.New("signin: the sign-in does not belong to a request started in this browser, or it expired")
	// ErrProvider: the provider did not redeem the code or its answer does not verify.
	ErrProvider = errors.New("signin: the provider's answer could not be used")
	// ErrNoEmail: no address, or one the provider has not verified.
	ErrNoEmail = errors.New("signin: the provider names no verified e-mail address")
	// ErrNoAccount: nobody here, and the installation takes no registrations.
	ErrNoAccount = errors.New("signin: there is no account for this sign-in, and this installation takes no registrations through it")
	// ErrTooMany: too many new accounts from one place.
	ErrTooMany = errors.New("signin: too many attempts")
	// ErrConnectFirst: there is an account with the address, and the provider
	// is no proof that it is this person's.
	ErrConnectFirst = errors.New("signin: an account with this address exists; it has to be connected from its settings")
	// ErrSSORequired: the address signs in through its organisation.
	ErrSSORequired = errors.New("signin: this address signs in with single sign-on")
	// ErrUnconfirmed: the account's own address is not confirmed yet.
	ErrUnconfirmed = errors.New("signin: confirm the address of this account first")
	// ErrTaken: the identity belongs to another account, or the account has
	// another identity at this provider.
	ErrTaken = errors.New("signin: this sign-in is connected to another account, or the account has another one connected")
	// ErrLastWay: without it nobody could sign in to the account any more.
	ErrLastWay = errors.New("signin: this is the only way to sign in to the account; set a password first")
	// ErrNotConnected: nothing to disconnect.
	ErrNotConnected = errors.New("signin: not connected")
)

// Service signs people in through public providers.
type Service struct {
	Pool     *pgxpool.Pool
	Box      *sealbox.Box
	Settings *settings.Store
	// SSORequired says whether an address has to use its organisation's
	// single sign-on. An error counts as yes.
	SSORequired func(ctx context.Context, email string) (bool, error)
	// Issuers replaces the providers' addresses; only tests set it.
	Issuers map[string]string

	mu    sync.Mutex
	known map[string]knownProvider
}

type knownProvider struct {
	p  *oidc.Provider
	at time.Time
}

// provider reads what the provider publishes about itself, and keeps it for an
// hour: the start of a sign-in is open to everybody and must not turn into a
// request to the provider each time.
func (s *Service) provider(ctx context.Context, name string) (*oidc.Provider, error) {
	issuer := issuers[name]
	if v := s.Issuers[name]; v != "" {
		issuer = v
	}
	s.mu.Lock()
	k, ok := s.known[issuer]
	s.mu.Unlock()
	if ok && time.Since(k.at) < time.Hour {
		return k.p, nil
	}
	p, err := oidc.NewProvider(oidc.ClientContext(ctx, client), issuer)
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrProvider, err)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.known == nil {
		s.known = map[string]knownProvider{}
	}
	s.known[issuer] = knownProvider{p, time.Now()}
	return p, nil
}

var issuers = map[string]string{Apple: "https://appleid.apple.com", Google: "https://accounts.google.com"}

var client = &http.Client{Timeout: 15 * time.Second}

// Offered lists the providers with a complete configuration.
func (s *Service) Offered(ctx context.Context) []string {
	out := []string{}
	if s == nil {
		return out
	}
	for _, p := range Providers {
		if _, ok, err := s.Settings.SigninFor(ctx, p); ok && err == nil {
			out = append(out, p)
		}
	}
	return out
}

// flow is what the browser carries between start and callback, sealed.
// Account is set when a signed-in person connects the provider: the session
// cookie is SameSite=Strict and does not come along on the way back.
type flow struct {
	Provider string    `json:"p"`
	State    string    `json:"s"`
	Nonce    string    `json:"n"`
	Verifier string    `json:"v,omitempty"`
	Account  uuid.UUID `json:"a"`
	Lang     string    `json:"l,omitempty"`
	Expires  int64     `json:"e"`
}

var flowAAD = []byte("signin:flow")

func (s *Service) oauth(ctx context.Context, provider, redirect string) (*oidc.Provider, oauth2.Config, error) {
	c, ok, err := s.Settings.SigninFor(ctx, provider)
	if err != nil {
		return nil, oauth2.Config{}, err
	}
	if !ok {
		return nil, oauth2.Config{}, ErrNotOffered
	}
	p, err := s.provider(ctx, provider)
	if err != nil {
		return nil, oauth2.Config{}, err
	}
	oc := oauth2.Config{ClientID: c.ID, ClientSecret: c.Secret, RedirectURL: redirect,
		Endpoint: p.Endpoint(), Scopes: []string{oidc.ScopeOpenID, "email", "profile"}}
	oc.Endpoint.AuthStyle = oauth2.AuthStyleInParams
	if provider == Apple {
		oc.Scopes = []string{"name", "email"}
		if oc.ClientSecret, err = appleSecret(c, time.Now()); err != nil {
			return nil, oauth2.Config{}, err
		}
	}
	return p, oc, nil
}

// appleSecret is Apple's client secret: a token signed with the key from the
// developer account. Made for each request, so that none has to be renewed.
func appleSecret(c settings.SigninClient, now time.Time) (string, error) {
	key, err := settings.ParseAppleKey(c.PrivateKey)
	if err != nil {
		return "", err
	}
	signer, err := jose.NewSigner(jose.SigningKey{Algorithm: jose.ES256, Key: key},
		(&jose.SignerOptions{}).WithHeader("kid", c.Key))
	if err != nil {
		return "", err
	}
	return jwt.Signed(signer).Claims(jwt.Claims{Issuer: c.Team, Subject: c.ID,
		Audience: jwt.Audience{issuers[Apple]}, IssuedAt: jwt.NewNumericDate(now),
		Expiry: jwt.NewNumericDate(now.Add(5 * time.Minute))}).Serialize()
}

// Begin starts a sign-in, or with an account the connecting of a provider to
// it: the address to send the browser to, and the value of the flow cookie.
func (s *Service) Begin(ctx context.Context, provider, redirect, lang string, account uuid.UUID) (authURL, cookie string, err error) {
	_, oc, err := s.oauth(ctx, provider, redirect)
	if err != nil {
		return "", "", err
	}
	f := flow{Provider: provider, State: rand.Text(), Nonce: rand.Text(), Account: account, Lang: lang,
		Expires: time.Now().Add(FlowTTL).Unix()}
	opts := []oauth2.AuthCodeOption{oidc.Nonce(f.Nonce)}
	if provider == Apple {
		// Apple posts the answer as soon as a scope is asked for. It documents
		// no PKCE; state and nonce bind the answer to this browser.
		opts = append(opts, oauth2.SetAuthURLParam("response_mode", "form_post"))
	} else {
		f.Verifier = oauth2.GenerateVerifier()
		opts = append(opts, oauth2.S256ChallengeOption(f.Verifier), oauth2.SetAuthURLParam("prompt", "select_account"))
	}
	raw, err := json.Marshal(f)
	if err != nil {
		return "", "", err
	}
	n, ct, err := s.Box.Seal(flowAAD, string(raw))
	if err != nil {
		return "", "", err
	}
	return oc.AuthCodeURL(f.State, opts...),
		base64.RawURLEncoding.EncodeToString(n) + "." + base64.RawURLEncoding.EncodeToString(ct), nil
}

func (s *Service) openFlow(cookie string) (f flow, err error) {
	a, b, _ := strings.Cut(cookie, ".")
	n, err1 := base64.RawURLEncoding.DecodeString(a)
	ct, err2 := base64.RawURLEncoding.DecodeString(b)
	if err1 != nil || err2 != nil || len(n) == 0 {
		return flow{}, ErrFlow
	}
	raw, err := s.Box.Open("sign-in flow", flowAAD, n, ct)
	if err != nil || json.Unmarshal([]byte(raw), &f) != nil || time.Now().Unix() > f.Expires {
		return flow{}, ErrFlow
	}
	return f, nil
}

// Connecting says whether the flow connects a provider to an account that is
// signed in, which decides where the browser goes when it fails.
func (s *Service) Connecting(cookie string) bool {
	f, err := s.openFlow(cookie)
	return err == nil && f.Account != uuid.Nil
}

// truth is a boolean that Apple may send as a string.
type truth bool

func (t *truth) UnmarshalJSON(b []byte) error {
	*t = string(b) == "true" || string(b) == `"true"`
	return nil
}

type claims struct {
	Email         string `json:"email"`
	EmailVerified truth  `json:"email_verified"`
	HostedDomain  string `json:"hd"`
	Name          string `json:"name"`
}

// authoritative says whether the provider runs the mailbox, so that its word
// about the address holds today and not only on the day it was checked.
func authoritative(provider string, c claims) bool {
	_, domain, _ := strings.Cut(c.Email, "@")
	if provider == Apple {
		return slices.Contains([]string{"icloud.com", "me.com", "mac.com", "privaterelay.appleid.com"}, domain)
	}
	return domain == "gmail.com" || domain == "googlemail.com" || c.HostedDomain != ""
}

// Result is a finished sign-in.
type Result struct {
	AccountID uuid.UUID
	Provider  string
	// Connected: the provider was connected from the account's settings, and
	// no session is to be started.
	Connected bool
	Created   bool
}

// Answer is what the provider sent back. Name is only for a new account; it
// comes through the browser and proves nothing. MayRegister is asked before one
// is created; nil: always.
type Answer struct {
	State, Code, Name string
	MayRegister       func() bool
}

// Finish completes a sign-in at the callback.
func (s *Service) Finish(ctx context.Context, provider, cookie, redirect string, a Answer) (Result, error) {
	f, err := s.openFlow(cookie)
	if err != nil {
		return Result{}, err
	}
	if f.Provider != provider || a.State == "" || a.State != f.State {
		return Result{}, ErrFlow
	}
	p, oc, err := s.oauth(ctx, provider, redirect)
	if err != nil {
		return Result{}, err
	}
	octx := oidc.ClientContext(ctx, client)
	var opts []oauth2.AuthCodeOption
	if f.Verifier != "" {
		opts = append(opts, oauth2.VerifierOption(f.Verifier))
	}
	tok, err := oc.Exchange(octx, a.Code, opts...)
	if err != nil {
		return Result{}, fmt.Errorf("%w: %w", ErrProvider, err)
	}
	raw, _ := tok.Extra("id_token").(string)
	idt, err := p.Verifier(&oidc.Config{ClientID: oc.ClientID}).Verify(octx, raw)
	if err != nil {
		return Result{}, fmt.Errorf("%w: %w", ErrProvider, err)
	}
	if idt.Nonce != f.Nonce {
		return Result{}, ErrFlow
	}
	var c claims
	if err := idt.Claims(&c); err != nil {
		return Result{}, fmt.Errorf("%w: %w", ErrProvider, err)
	}
	c.Email = strings.ToLower(strings.TrimSpace(c.Email))
	if !bool(c.EmailVerified) || !strings.Contains(c.Email, "@") {
		c.Email = ""
	}
	if c.Name == "" {
		c.Name = a.Name
	}
	if f.Account != uuid.Nil {
		return s.connect(ctx, f, idt.Subject, c)
	}
	return s.resolve(ctx, f, idt.Subject, c, a.MayRegister)
}

// ssoRequired fails closed: an address that cannot be checked does not get
// past its organisation's sign-in.
func (s *Service) ssoRequired(ctx context.Context, email string) error {
	if s.SSORequired == nil || email == "" {
		return nil
	}
	required, err := s.SSORequired(ctx, email)
	if err != nil {
		return err
	}
	if required {
		return ErrSSORequired
	}
	return nil
}

func (s *Service) connect(ctx context.Context, f flow, subject string, c claims) (Result, error) {
	var email string
	var verified bool
	if err := s.Pool.QueryRow(ctx, `SELECT email, email_verified_at IS NOT NULL FROM accounts WHERE id=$1`,
		f.Account).Scan(&email, &verified); err != nil {
		return Result{}, err
	}
	// Whoever registered somebody else's address must not leave a way in behind.
	if !verified {
		return Result{}, ErrUnconfirmed
	}
	if err := s.ssoRequired(ctx, email); err != nil {
		return Result{}, err
	}
	// Connected already is fine; to somebody else, or beside another identity
	// at the same provider, is not.
	tag, err := s.Pool.Exec(ctx, `INSERT INTO account_signins (provider, subject, account_id, email)
		VALUES ($1,$2,$3,$4) ON CONFLICT DO NOTHING`, f.Provider, subject, f.Account, c.Email)
	if err != nil {
		return Result{}, err
	}
	if tag.RowsAffected() == 0 {
		var same bool
		if err := s.Pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM account_signins
			WHERE provider=$1 AND subject=$2 AND account_id=$3)`, f.Provider, subject, f.Account).Scan(&same); err != nil {
			return Result{}, err
		}
		if !same {
			return Result{}, ErrTaken
		}
	}
	return Result{AccountID: f.Account, Provider: f.Provider, Connected: true}, nil
}

func (s *Service) resolve(ctx context.Context, f flow, subject string, c claims, may func() bool) (Result, error) {
	res := Result{Provider: f.Provider}
	var stored string
	err := s.Pool.QueryRow(ctx, `SELECT a.id, a.email FROM account_signins i JOIN accounts a ON a.id=i.account_id
		WHERE i.provider=$1 AND i.subject=$2`, f.Provider, subject).Scan(&res.AccountID, &stored)
	if err == nil {
		if err := s.ssoRequired(ctx, stored); err != nil {
			return Result{}, err
		}
		return res, s.signedIn(ctx, f.Provider, subject, c.Email)
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return Result{}, err
	}
	if c.Email == "" {
		return Result{}, ErrNoEmail
	}
	if err := s.ssoRequired(ctx, c.Email); err != nil {
		return Result{}, err
	}

	found, err := s.adopt(ctx, f.Provider, subject, c)
	if err != nil {
		return Result{}, err
	}
	if found != uuid.Nil {
		res.AccountID = found
		return res, s.signedIn(ctx, f.Provider, subject, c.Email)
	}

	// With a waitlist somebody needs a code, and there is no field for one.
	if s.Settings.Mode(ctx) != settings.ModeOpen {
		return Result{}, ErrNoAccount
	}
	if may != nil && !may() {
		return Result{}, ErrTooMany
	}
	name := strings.Join(strings.Fields(c.Name), " ")
	if r := []rune(name); len(r) > 100 {
		name = string(r[:100])
	}
	if name == "" {
		name, _, _ = strings.Cut(c.Email, "@")
	}
	acc, err := accounts.New(s.Pool).Register(ctx, accounts.Registration{Email: c.Email, DisplayName: name,
		PasswordHash: NoPassword, Verified: true, Lang: f.Lang},
		func(tx pgx.Tx, id uuid.UUID) error {
			_, err := tx.Exec(ctx, `INSERT INTO account_signins (provider, subject, account_id, email)
				VALUES ($1,$2,$3,$4)`, f.Provider, subject, id, c.Email)
			return err
		})
	if errors.Is(err, accounts.ErrEmailTaken) {
		return Result{}, ErrConnectFirst
	}
	if err != nil {
		return Result{}, err
	}
	res.AccountID, res.Created = acc.ID, true
	return res, s.signedIn(ctx, f.Provider, subject, c.Email)
}

// adopt connects the identity to the account that has its address. uuid.Nil:
// there is none.
func (s *Service) adopt(ctx context.Context, provider, subject string, c claims) (uuid.UUID, error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return uuid.Nil, err
	}
	defer tx.Rollback(ctx)
	var id uuid.UUID
	var verified, admin bool
	err = tx.QueryRow(ctx, `SELECT id, email_verified_at IS NOT NULL, platform_role='system_admin'
		FROM accounts WHERE email=$1 FOR UPDATE`, c.Email).Scan(&id, &verified, &admin)
	if errors.Is(err, pgx.ErrNoRows) {
		return uuid.Nil, nil
	}
	if err != nil {
		return uuid.Nil, err
	}
	// Whoever runs the installation connects it deliberately.
	if admin || !authoritative(provider, c) {
		return uuid.Nil, ErrConnectFirst
	}
	// Whoever registered the address without confirming it proved nothing;
	// the provider's person just did (accounts.TakeOverIn).
	if !verified {
		if err := accounts.TakeOverIn(ctx, tx, id, NoPassword, strings.TrimSpace(c.Name)); err != nil {
			return uuid.Nil, err
		}
	}
	tag, err := tx.Exec(ctx, `INSERT INTO account_signins (provider, subject, account_id, email)
		VALUES ($1,$2,$3,$4) ON CONFLICT DO NOTHING`, provider, subject, id, c.Email)
	if err != nil {
		return uuid.Nil, err
	}
	if tag.RowsAffected() == 0 {
		return uuid.Nil, ErrTaken
	}
	return id, tx.Commit(ctx)
}

func (s *Service) signedIn(ctx context.Context, provider, subject, email string) error {
	_, err := s.Pool.Exec(ctx, `WITH i AS (UPDATE account_signins SET last_login_at=now(),
			email=COALESCE(NULLIF($3,''), email) WHERE provider=$1 AND subject=$2 RETURNING account_id)
		UPDATE accounts SET last_login_at=now() FROM i WHERE accounts.id=i.account_id`, provider, subject, email)
	return err
}

// Connection is a provider connected to an account.
type Connection struct {
	Provider  string    `json:"provider"`
	Email     string    `json:"email"`
	CreatedAt time.Time `json:"created_at"`
}

// List shows what is connected to an account.
func (s *Service) List(ctx context.Context, account uuid.UUID) ([]Connection, error) {
	rows, err := s.Pool.Query(ctx, `SELECT provider, email, created_at FROM account_signins
		WHERE account_id=$1 ORDER BY provider`, account)
	if err != nil {
		return nil, err
	}
	return pgx.AppendRows([]Connection{}, rows, pgx.RowToStructByPos[Connection])
}

// HasPassword says whether the account can sign in with a password.
func (s *Service) HasPassword(ctx context.Context, account uuid.UUID) (bool, error) {
	var has bool
	err := s.Pool.QueryRow(ctx, `SELECT password_hash LIKE '$%' FROM accounts WHERE id=$1`, account).Scan(&has)
	return has, err
}

// Disconnect takes a provider off an account, unless nothing would be left to
// sign in with.
func (s *Service) Disconnect(ctx context.Context, account uuid.UUID, provider string) error {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	// The lock keeps two disconnects from each counting on the other.
	var other bool
	if err := tx.QueryRow(ctx, `SELECT password_hash LIKE '$%' FROM accounts WHERE id=$1 FOR UPDATE`, account).Scan(&other); err != nil {
		return err
	}
	if !other {
		if err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM account_signins WHERE account_id=$1 AND provider<>$2)
			OR EXISTS (SELECT 1 FROM account_identities WHERE account_id=$1)`, account, provider).Scan(&other); err != nil {
			return err
		}
	}
	tag, err := tx.Exec(ctx, `DELETE FROM account_signins WHERE account_id=$1 AND provider=$2`, account, provider)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotConnected
	}
	if !other {
		return ErrLastWay
	}
	return tx.Commit(ctx)
}
