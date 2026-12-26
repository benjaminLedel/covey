// Package details keeps a person's own details (name, address and the like) and
// what they agreed to have done with them (#962).
//
// They belong to the login and are read for one purpose: to be filled into a
// form by the agent that works for this person. Nobody else reads them, however
// much they may administer.
package details

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/secrets"
	"covey/internal/secrets/sealbox"
)

// Fields are the details there are, in the order they are shown in. The browser
// plugin names what it finds on a page with the same words.
var Fields = []string{
	"first_name", "last_name", "company", "street", "postal_code", "city", "country",
	"phone", "email", "birth_date",
}

// maxLen of one detail.
const maxLen = 200

// Details are the values by field; what is not there is not known.
type Details map[string]string

// Clean keeps what can be a detail and leaves out what is empty.
func Clean(in map[string]string) (Details, error) {
	out := Details{}
	for k, v := range in {
		if !slices.Contains(Fields, k) {
			return nil, fmt.Errorf("unknown detail %q", k)
		}
		v = strings.TrimSpace(v)
		if v == "" {
			continue
		}
		if utf8.RuneCountInString(v) > maxLen || strings.IndexFunc(v, unicode.IsControl) >= 0 {
			return nil, fmt.Errorf("%s is too long or not a line of text", k)
		}
		switch k {
		case "birth_date":
			if _, err := time.Parse(time.DateOnly, v); err != nil {
				return nil, errors.New("birth_date is written as 2001-12-31")
			}
		case "email":
			if at := strings.LastIndexByte(v, '@'); at < 1 || at == len(v)-1 || strings.ContainsAny(v, " \t") {
				return nil, errors.New("email is not an address")
			}
		}
		out[k] = v
	}
	return out, nil
}

// only sorts field names into the order of Fields and drops what is none.
func only(fields []string) []string {
	out := []string{}
	for _, f := range Fields {
		if slices.Contains(fields, f) {
			out = append(out, f)
		}
	}
	return out
}

// Wait is what a task waits for when a page wants details the person has not
// agreed to yet: Wait + Wish.String().
const Wait = "covey:details:"

// Wish is what a page wants to know.
type Wish struct {
	Site   string
	Fields []string
}

func (w Wish) String() string { return w.Site + "/" + strings.Join(w.Fields, ",") }

// NewWish checks a site and the fields found there.
func NewWish(site string, fields []string) (Wish, error) {
	clean, err := secrets.CleanSite(site)
	if err != nil {
		return Wish{}, err
	}
	w := Wish{Site: clean, Fields: only(fields)}
	if len(w.Fields) == 0 {
		return Wish{}, errors.New("no detail covey knows is asked for here")
	}
	return w, nil
}

// ParseWish reads what String wrote, with or without Wait before it.
func ParseWish(s string) (Wish, bool) {
	site, fields, ok := strings.Cut(strings.TrimPrefix(s, Wait), "/")
	if !ok {
		return Wish{}, false
	}
	w, err := NewWish(site, strings.Split(fields, ","))
	return w, err == nil
}

// Store keeps details and consents.
type Store struct {
	pool *pgxpool.Pool
	box  *sealbox.Box
}

func New(pool *pgxpool.Pool, box *sealbox.Box) *Store { return &Store{pool: pool, box: box} }

func aad(account uuid.UUID) []byte { return []byte("account_details/" + account.String()) }

// Get returns a person's details, none where nothing was entered.
func (s *Store) Get(ctx context.Context, account uuid.UUID) (Details, error) {
	var nonce, ct []byte
	err := s.pool.QueryRow(ctx, `SELECT nonce, ciphertext FROM account_details WHERE account_id=$1`, account).Scan(&nonce, &ct)
	if errors.Is(err, pgx.ErrNoRows) {
		return Details{}, nil
	}
	if err != nil {
		return nil, err
	}
	raw, err := s.box.Open("personal details", aad(account), nonce, ct)
	if err != nil {
		return nil, err
	}
	d := Details{}
	if err := json.Unmarshal([]byte(raw), &d); err != nil {
		return nil, errors.New("personal details are not readable")
	}
	return d, nil
}

// Put replaces them; with nothing in them the row goes.
func (s *Store) Put(ctx context.Context, account uuid.UUID, d Details) error {
	if len(d) == 0 {
		_, err := s.pool.Exec(ctx, `DELETE FROM account_details WHERE account_id=$1`, account)
		return err
	}
	raw, err := json.Marshal(d)
	if err != nil {
		return err
	}
	nonce, ct, err := s.box.Seal(aad(account), string(raw))
	if err != nil {
		return err
	}
	_, err = s.pool.Exec(ctx, `INSERT INTO account_details (account_id, nonce, ciphertext) VALUES ($1,$2,$3)
		ON CONFLICT (account_id) DO UPDATE SET nonce=EXCLUDED.nonce, ciphertext=EXCLUDED.ciphertext, updated_at=now()`,
		account, nonce, ct)
	return err
}

// Consent is something a person agreed to until they withdraw it.
type Consent struct {
	ID        uuid.UUID `json:"id"`
	AgentID   uuid.UUID `json:"agent_id"`
	Agent     string    `json:"agent"`
	Site      string    `json:"site"`
	Fields    []string  `json:"fields"`
	CreatedAt time.Time `json:"created_at"`
}

// Agree notes that the agent may fill in fields of what the page wished for.
// With a task it holds for that task alone.
func (s *Store) Agree(ctx context.Context, account, agent uuid.UUID, task *uuid.UUID, w Wish, fields []string) error {
	fields = only(fields)
	fields = slices.DeleteFunc(fields, func(f string) bool { return !slices.Contains(w.Fields, f) })
	_, err := s.pool.Exec(ctx, `INSERT INTO detail_consents (id, account_id, agent_id, task_id, site, asked, fields)
		VALUES ($1,$2,$3,$4,$5,$6,$7)
		ON CONFLICT (account_id, agent_id, site, COALESCE(task_id, '00000000-0000-0000-0000-000000000000'::uuid))
		DO UPDATE SET asked=EXCLUDED.asked, fields=EXCLUDED.fields, created_at=now()`,
		uuid.New(), account, agent, task, w.Site, w.Fields, fields)
	return err
}

// Agreed says which of the wished fields the agent may fill in for this task.
// ok is false where the person has yet to be asked: about the site, or about a
// field that was not on the page the last time.
//
// The consent for one task goes on with its continuation, which is the same
// work after a turn limit, and ends after a day.
func (s *Store) Agreed(ctx context.Context, account, agent, task uuid.UUID, w Wish) (fields []string, ok bool, err error) {
	rows, err := s.pool.Query(ctx, `
		WITH RECURSIVE work AS (
			SELECT id, parent_task_id, origin FROM backlog_tasks WHERE id=$3
			UNION
			SELECT t.id, t.parent_task_id, t.origin FROM backlog_tasks t
			JOIN work w ON t.id=w.parent_task_id AND w.origin LIKE 'continuation:%'
		)
		SELECT fields FROM detail_consents
		WHERE account_id=$1 AND agent_id=$2 AND site=$4 AND asked @> $5::text[]
		  AND (task_id IS NULL OR (task_id IN (SELECT id FROM work) AND created_at > now() - interval '1 day'))
		ORDER BY task_id IS NULL, created_at DESC LIMIT 1`, account, agent, task, w.Site, w.Fields)
	if err != nil {
		return nil, false, err
	}
	fields, err = pgx.CollectExactlyOneRow(rows, pgx.RowTo[[]string])
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	return slices.DeleteFunc(only(fields), func(f string) bool { return !slices.Contains(w.Fields, f) }), true, nil
}

// Consents lists what a person agreed to for good.
func (s *Store) Consents(ctx context.Context, account uuid.UUID) ([]Consent, error) {
	rows, err := s.pool.Query(ctx, `SELECT c.id, c.agent_id, a.display_name, c.site, c.fields, c.created_at
		FROM detail_consents c JOIN agents a ON a.id=c.agent_id
		WHERE c.account_id=$1 AND c.task_id IS NULL ORDER BY a.display_name, c.site`, account)
	if err != nil {
		return nil, err
	}
	out, err := pgx.CollectRows(rows, pgx.RowToStructByPos[Consent])
	if out == nil {
		out = []Consent{}
	}
	return out, err
}

// Withdraw takes one back.
func (s *Store) Withdraw(ctx context.Context, account, id uuid.UUID) error {
	_, err := s.pool.Exec(ctx, `DELETE FROM detail_consents WHERE account_id=$1 AND id=$2`, account, id)
	return err
}

// AccountOf is the login behind a seat, uuid.Nil where the seat is gone or has
// run out.
func (s *Store) AccountOf(ctx context.Context, human uuid.UUID) (uuid.UUID, error) {
	var id *uuid.UUID
	err := s.pool.QueryRow(ctx, `SELECT account_id FROM humans WHERE id=$1 AND (expires_at IS NULL OR expires_at > now())`, human).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && id == nil) {
		return uuid.Nil, nil
	}
	if err != nil {
		return uuid.Nil, err
	}
	return *id, nil
}
