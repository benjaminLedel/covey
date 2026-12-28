package connect

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"golang.org/x/oauth2"

	"covey/internal/secrets/sealbox"
)

// Wait is what a task waits for when it needs an account of the person that is
// not there yet: Wait + provider.
const Wait = "covey:connect:"

// attemptFor is how long a sign-in may take.
const attemptFor = 15 * time.Minute

var (
	ErrNotOffered = errors.New("connecting this account is not set up here")
	ErrAttempt    = errors.New("this sign-in was not started by you, or it has run out. Start it again")
	ErrNothing    = errors.New("nothing was allowed at the provider, so there is nothing to connect")
	ErrNone       = errors.New("no such connection")
	// ErrEnded: the provider no longer accepts the sign-in.
	ErrEnded = errors.New("the sign-in no longer holds")
)

// Store keeps the connections.
type Store struct {
	pool *pgxpool.Pool
	box  *sealbox.Box
	// Client reads the operator's application for a provider; one without an
	// ID is not offered.
	Client    func(ctx context.Context, provider string) (Client, error)
	Providers map[string]*Provider
	HTTP      *http.Client

	mu   sync.Mutex
	live map[string]access
}

// access is a token that still holds. It is kept in memory only.
type access struct {
	token string
	until time.Time
	since time.Time // the sign-in it came from
}

func New(pool *pgxpool.Pool, box *sealbox.Box, client func(context.Context, string) (Client, error)) *Store {
	return &Store{pool: pool, box: box, Client: client, Providers: Providers(), HTTP: defaultHTTP, live: map[string]access{}}
}

func key(account uuid.UUID, provider string) string { return account.String() + "/" + provider }

func aad(kind string, account uuid.UUID, provider string) []byte {
	return []byte("account_connection_" + kind + "/" + key(account, provider))
}

// offered is the provider with the operator's application, or ErrNotOffered.
func (s *Store) offered(ctx context.Context, provider string) (*Provider, Client, error) {
	p := s.Providers[provider]
	if p == nil {
		return nil, Client{}, ErrNotOffered
	}
	c, err := s.Client(ctx, provider)
	if err != nil {
		return nil, Client{}, err
	}
	if c.ID == "" || c.Secret == "" {
		return nil, Client{}, ErrNotOffered
	}
	return p, c, nil
}

// Offered lists the providers people can connect here.
func (s *Store) Offered(ctx context.Context) ([]string, error) {
	out := []string{}
	for _, name := range Systems {
		_, _, err := s.offered(ctx, name)
		if err != nil && !errors.Is(err, ErrNotOffered) {
			return nil, err
		}
		if err == nil {
			out = append(out, name)
		}
	}
	return out, nil
}

// AppState marks a sign-in that goes back to the app rather than to the page.
const AppState = "app."

// Start begins a sign-in and returns the address of the provider's page.
func (s *Store) Start(ctx context.Context, account uuid.UUID, provider string, caps []string, agent *uuid.UUID, app bool, redirect string) (string, error) {
	p, c, err := s.offered(ctx, provider)
	if err != nil {
		return "", err
	}
	if caps = only(caps); len(caps) == 0 {
		return "", errors.New("choose what the agent may use")
	}
	state, verifier := oauth2.GenerateVerifier(), oauth2.GenerateVerifier()
	if app {
		state = AppState + state
	}
	nonce, ct, err := s.box.Seal(aad("attempt", account, provider), verifier)
	if err != nil {
		return "", err
	}
	hash := sha256.Sum256([]byte(state))
	if _, err := s.pool.Exec(ctx, `DELETE FROM account_connection_attempts WHERE created_at < now() - make_interval(secs => $1)`, attemptFor.Seconds()); err != nil {
		return "", err
	}
	if _, err := s.pool.Exec(ctx, `INSERT INTO account_connection_attempts (state_hash, account_id, provider, capabilities, agent_id, nonce, ciphertext)
		VALUES ($1,$2,$3,$4,$5,$6,$7)`, hash[:], account, provider, caps, agent, nonce, ct); err != nil {
		return "", err
	}
	return p.config(c, redirect, caps).AuthCodeURL(state, append(slices.Clone(p.params), oauth2.S256ChallengeOption(verifier))...), nil
}

// Finish takes the code the provider sent back. Only the login that started
// the sign-in can: a link somebody else started connects nothing, whoever
// follows it. It returns the agent the sign-in was for, if any.
func (s *Store) Finish(ctx context.Context, account uuid.UUID, state, code, redirect string) (Connection, *uuid.UUID, error) {
	hash := sha256.Sum256([]byte(state))
	var provider string
	var asked []string
	var agent *uuid.UUID
	var nonce, ct []byte
	err := s.pool.QueryRow(ctx, `DELETE FROM account_connection_attempts
		WHERE state_hash=$1 AND account_id=$2 AND created_at > now() - make_interval(secs => $3)
		RETURNING provider, capabilities, agent_id, nonce, ciphertext`, hash[:], account, attemptFor.Seconds()).Scan(&provider, &asked, &agent, &nonce, &ct)
	if errors.Is(err, pgx.ErrNoRows) {
		return Connection{}, nil, ErrAttempt
	}
	if err != nil {
		return Connection{}, nil, err
	}
	if code == "" {
		return Connection{}, nil, ErrNothing
	}
	verifier, err := s.box.Open("sign-in", aad("attempt", account, provider), nonce, ct)
	if err != nil {
		return Connection{}, nil, err
	}
	p, c, err := s.offered(ctx, provider)
	if err != nil {
		return Connection{}, nil, err
	}
	octx := context.WithValue(ctx, oauth2.HTTPClient, s.HTTP)
	tok, err := p.config(c, redirect, asked).Exchange(octx, code, oauth2.VerifierOption(verifier))
	if err != nil {
		return Connection{}, nil, fmt.Errorf("%s did not accept the sign-in: %s", p.Label, reason(err))
	}
	caps := p.granted(tok, asked)
	if len(caps) == 0 {
		return Connection{}, nil, ErrNothing
	}
	if tok.RefreshToken == "" {
		return Connection{}, nil, fmt.Errorf("%s gave no lasting access. Remove covey in your account there and connect again", p.Label)
	}
	email, err := p.whose(ctx, s.HTTP, tok.AccessToken)
	if err != nil {
		return Connection{}, nil, err
	}
	nonce, ct, err = s.box.Seal(aad("token", account, provider), tok.RefreshToken)
	if err != nil {
		return Connection{}, nil, err
	}
	err = pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		// What was shared of one account is not shared of another.
		if _, err := tx.Exec(ctx, `DELETE FROM account_connections WHERE account_id=$1 AND provider=$2 AND lower(email)<>lower($3)`, account, provider, email); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `INSERT INTO account_connections (account_id, provider, email, capabilities, nonce, ciphertext)
			VALUES ($1,$2,$3,$4,$5,$6)
			ON CONFLICT (account_id, provider) DO UPDATE SET email=EXCLUDED.email, capabilities=EXCLUDED.capabilities,
			nonce=EXCLUDED.nonce, ciphertext=EXCLUDED.ciphertext, connected_at=now(), ended=FALSE`,
			account, provider, email, caps, nonce, ct); err != nil {
			return err
		}
		if agent == nil {
			return nil
		}
		_, err := tx.Exec(ctx, `INSERT INTO account_connection_agents (account_id, provider, agent_id) VALUES ($1,$2,$3) ON CONFLICT DO NOTHING`, account, provider, *agent)
		return err
	})
	if err != nil {
		return Connection{}, nil, err
	}
	all, err := s.List(ctx, account)
	if err != nil {
		return Connection{}, nil, err
	}
	for _, conn := range all {
		if conn.Provider == provider {
			s.mu.Lock()
			s.live[key(account, provider)] = access{token: tok.AccessToken, until: tok.Expiry, since: conn.ConnectedAt}
			s.mu.Unlock()
			return conn, agent, nil
		}
	}
	return Connection{}, nil, ErrNone
}

// reason is what a provider says about a refused token, without the request.
func reason(err error) string {
	var re *oauth2.RetrieveError
	if errors.As(err, &re) {
		if re.ErrorDescription != "" {
			return re.ErrorDescription
		}
		if re.ErrorCode != "" {
			return re.ErrorCode
		}
		if re.Response != nil {
			return re.Response.Status
		}
	}
	var ue *url.Error
	if errors.As(err, &ue) {
		return ue.Err.Error()
	}
	return err.Error()
}

// Agent is one that may use a connection.
type Agent struct {
	ID    uuid.UUID `json:"id"`
	Name  string    `json:"name"`
	Org   string    `json:"org"`
	OrgID uuid.UUID `json:"org_id"`
}

// Connection is what a person sees of theirs.
type Connection struct {
	Provider     string     `json:"provider"`
	Email        string     `json:"email"`
	Capabilities []string   `json:"capabilities"`
	ConnectedAt  time.Time  `json:"connected_at"`
	UsedAt       *time.Time `json:"used_at,omitempty"`
	Ended        bool       `json:"ended"`
	Agents       []Agent    `json:"agents"`
}

// List returns the connections of a login.
func (s *Store) List(ctx context.Context, account uuid.UUID) ([]Connection, error) {
	rows, err := s.pool.Query(ctx, `SELECT provider, email, capabilities, connected_at, used_at, ended
		FROM account_connections WHERE account_id=$1 ORDER BY provider`, account)
	if err != nil {
		return nil, err
	}
	out, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (Connection, error) {
		c := Connection{Agents: []Agent{}}
		return c, r.Scan(&c.Provider, &c.Email, &c.Capabilities, &c.ConnectedAt, &c.UsedAt, &c.Ended)
	})
	if err != nil {
		return nil, err
	}
	rows, err = s.pool.Query(ctx, `SELECT g.provider, a.id, a.display_name, o.name, o.id FROM account_connection_agents g
		JOIN agents a ON a.id=g.agent_id JOIN organizations o ON o.id=a.org_id
		WHERE g.account_id=$1 ORDER BY a.display_name`, account)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var provider string
		var a Agent
		if err := rows.Scan(&provider, &a.ID, &a.Name, &a.Org, &a.OrgID); err != nil {
			return nil, err
		}
		for i := range out {
			if out[i].Provider == provider {
				out[i].Agents = append(out[i].Agents, a)
			}
		}
	}
	if out == nil {
		out = []Connection{}
	}
	return out, rows.Err()
}

// Allow lets an agent use the connection.
func (s *Store) Allow(ctx context.Context, account uuid.UUID, provider string, agent uuid.UUID) error {
	tag, err := s.pool.Exec(ctx, `INSERT INTO account_connection_agents (account_id, provider, agent_id)
		SELECT account_id, provider, $3 FROM account_connections WHERE account_id=$1 AND provider=$2
		ON CONFLICT (account_id, provider, agent_id) DO UPDATE SET agent_id=EXCLUDED.agent_id`, account, provider, agent)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNone
	}
	return err
}

// Forbid takes it back.
func (s *Store) Forbid(ctx context.Context, account uuid.UUID, provider string, agent uuid.UUID) error {
	_, err := s.pool.Exec(ctx, `DELETE FROM account_connection_agents WHERE account_id=$1 AND provider=$2 AND agent_id=$3`, account, provider, agent)
	return err
}

// Disconnect deletes the connection and takes the access back at the provider.
// It is gone here in any case; ended says whether it is gone there too.
func (s *Store) Disconnect(ctx context.Context, account uuid.UUID, provider string) (ended bool, err error) {
	var nonce, ct []byte
	err = s.pool.QueryRow(ctx, `DELETE FROM account_connections WHERE account_id=$1 AND provider=$2 RETURNING nonce, ciphertext`, account, provider).Scan(&nonce, &ct)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, ErrNone
	}
	if err != nil {
		return false, err
	}
	s.forget(account, provider)
	p := s.Providers[provider]
	if p == nil || p.revoke == "" {
		return false, nil
	}
	token, err := s.box.Open("connection", aad("token", account, provider), nonce, ct)
	if err != nil {
		return false, nil // unreadable, so nobody can use it either
	}
	return p.takeBack(ctx, s.HTTP, token) == nil, nil
}

func (s *Store) forget(account uuid.UUID, provider string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.live, key(account, provider))
}

// Use is a connection an agent may work with.
type Use struct {
	Provider     string
	Email        string
	Capabilities []string
	Ended        bool
}

// Has says whether the person allowed a capability.
func (u Use) Has(capability string) bool { return slices.Contains(u.Capabilities, capability) }

// For lists the connections of a login this agent may use.
func (s *Store) For(ctx context.Context, account, agent uuid.UUID) ([]Use, error) {
	rows, err := s.pool.Query(ctx, `SELECT c.provider, c.email, c.capabilities, c.ended FROM account_connections c
		JOIN account_connection_agents g USING (account_id, provider)
		WHERE c.account_id=$1 AND g.agent_id=$2 ORDER BY c.provider`, account, agent)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[Use])
}

// ForOne is For with one provider; ErrNone where the agent may not use it.
func (s *Store) ForOne(ctx context.Context, account, agent uuid.UUID, provider string) (Use, error) {
	all, err := s.For(ctx, account, agent)
	if err != nil {
		return Use{}, err
	}
	for _, u := range all {
		if u.Provider == provider {
			return u, nil
		}
	}
	return Use{}, ErrNone
}

// Token returns an access token of the connection and what goes into the
// credential as the address. The row is locked while a new one is fetched, so
// that two actions at once do not use one refresh token twice: Microsoft hands
// out a new one each time.
func (s *Store) Token(ctx context.Context, account uuid.UUID, provider string) (token, address string, err error) {
	p, c, err := s.offered(ctx, provider)
	if err != nil {
		return "", "", err
	}
	k, over := key(account, provider), false
	err = pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		var email string
		var caps []string
		var nonce, ct []byte
		var since time.Time
		var ended bool
		err := tx.QueryRow(ctx, `SELECT email, capabilities, nonce, ciphertext, connected_at, ended FROM account_connections
			WHERE account_id=$1 AND provider=$2 FOR UPDATE`, account, provider).Scan(&email, &caps, &nonce, &ct, &since, &ended)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrNone
		}
		if err != nil {
			return err
		}
		if ended {
			return ErrEnded
		}
		address = strings.TrimSpace(email + " " + p.API)
		s.mu.Lock()
		held, ok := s.live[k]
		s.mu.Unlock()
		if ok && held.since.Equal(since) && time.Until(held.until) > 2*time.Minute {
			token = held.token
			_, err := tx.Exec(ctx, `UPDATE account_connections SET used_at=now() WHERE account_id=$1 AND provider=$2`, account, provider)
			return err
		}
		refresh, err := s.box.Open("connection", aad("token", account, provider), nonce, ct)
		if err != nil {
			return err
		}
		octx := context.WithValue(ctx, oauth2.HTTPClient, s.HTTP)
		tok, err := p.config(c, "", caps).TokenSource(octx, &oauth2.Token{RefreshToken: refresh}).Token()
		var re *oauth2.RetrieveError
		if errors.As(err, &re) && (re.ErrorCode == "invalid_grant" || re.ErrorCode == "interaction_required") {
			over = true
			_, err := tx.Exec(ctx, `UPDATE account_connections SET ended=TRUE WHERE account_id=$1 AND provider=$2`, account, provider)
			return err
		}
		if err != nil {
			return fmt.Errorf("%s: %s", p.Label, reason(err))
		}
		if tok.RefreshToken != "" && tok.RefreshToken != refresh {
			if nonce, ct, err = s.box.Seal(aad("token", account, provider), tok.RefreshToken); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(ctx, `UPDATE account_connections SET nonce=$3, ciphertext=$4, used_at=now() WHERE account_id=$1 AND provider=$2`,
			account, provider, nonce, ct); err != nil {
			return err
		}
		token = tok.AccessToken
		s.mu.Lock()
		s.live[k] = access{token: token, until: tok.Expiry, since: since}
		s.mu.Unlock()
		return nil
	})
	if err != nil {
		return "", "", err
	}
	if over {
		s.forget(account, provider)
		return "", "", ErrEnded
	}
	return token, address, nil
}

// Rejected notes that the provider refused a token that should have held: the
// next action fetches a new one, and finds out whether the sign-in is over.
func (s *Store) Rejected(account uuid.UUID, provider string) { s.forget(account, provider) }
