// Package wallet keeps what an agent may spend and what it spent (#983).
//
// The rules are decided here, in the control plane and on the numbers in the
// database, never by what the agent says it has left.
package wallet

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"golang.org/x/net/publicsuffix"

	"covey/internal/secrets"
)

// Currencies with two decimals; others would need their own arithmetic.
var Currencies = []string{"EUR", "USD", "GBP", "CHF"}

const (
	maxAmount    = 100_000_00 // per purchase and month, against a slip of the finger
	maxMerchants = 100
	maxPurpose   = 200
	// repeatWithin: the same purchase again in the same piece of work is asked
	// about, also where the wallet does not ask.
	repeatWithin = 24 * time.Hour
	// cardLife is how long a card stays open after the purchase, for a merchant
	// that charges on dispatch.
	cardLife = 7 * 24 * time.Hour
)

var (
	// ErrNone: the agent has no wallet.
	ErrNone = errors.New("this agent has no wallet")
	// ErrNotAsked: no purchase belongs to that approval.
	ErrNotAsked = errors.New("no purchase was asked for with that approval")
)

// Refusal is a no of the wallet, in words the agent can act on.
type Refusal string

func (r Refusal) Error() string { return string(r) }

// Wallet is what one agent may spend.
type Wallet struct {
	Currency    string   `json:"currency"`
	PerPurchase int64    `json:"per_purchase"`
	PerMonth    int64    `json:"per_month"`
	Ask         bool     `json:"ask"`
	Merchants   []string `json:"merchants"`
}

// Purchase is one line of the statement.
type Purchase struct {
	ID         uuid.UUID  `json:"id"`
	TaskID     *uuid.UUID `json:"task_id,omitempty"`
	ApprovalID *uuid.UUID `json:"approval_id,omitempty"`
	Site       string     `json:"site"`
	Amount     int64      `json:"amount"`
	Currency   string     `json:"currency"`
	Purpose    string     `json:"purpose"`
	// Status is asked, approved (and not bought yet), refused, open, sent or
	// failed.
	Status    string    `json:"status"`
	Last4     string    `json:"last4,omitempty"`
	DecidedBy string    `json:"decided_by,omitempty"`
	At        time.Time `json:"at"`
}

var amountRe = regexp.MustCompile(`^(\d{1,7})(?:[.,](\d{1,2}))?$`)

// ParseAmount reads "23.90". Grouped thousands are refused rather than guessed.
func ParseAmount(s string) (int64, error) {
	m := amountRe.FindStringSubmatch(strings.TrimSpace(s))
	if m == nil {
		return 0, errors.New(`the amount is written as "23.90", without a currency and without grouping`)
	}
	whole, _ := strconv.ParseInt(m[1], 10, 64)
	cents, _ := strconv.ParseInt((m[2] + "00")[:2], 10, 64)
	if n := whole*100 + cents; n > 0 {
		return n, nil
	}
	return 0, errors.New("the amount is zero")
}

// FormatAmount is the way back.
func FormatAmount(n int64) string { return fmt.Sprintf("%d.%02d", n/100, n%100) }

// Clean checks a wallet somebody set up and puts its sites into one form.
func (w Wallet) Clean() (Wallet, error) {
	w.Currency = strings.ToUpper(strings.TrimSpace(w.Currency))
	if !slices.Contains(Currencies, w.Currency) {
		return w, fmt.Errorf("the currency is one of %s", strings.Join(Currencies, ", "))
	}
	if w.PerPurchase <= 0 || w.PerMonth < w.PerPurchase || w.PerMonth > maxAmount {
		return w, fmt.Errorf("the limits are more than zero, at most %s, and the month is not below the single purchase", FormatAmount(maxAmount))
	}
	sites := []string{}
	for _, m := range w.Merchants {
		if strings.TrimSpace(m) == "" {
			continue
		}
		site, err := secrets.CleanSite(m)
		if err != nil {
			return w, fmt.Errorf("%q: %w", m, err)
		}
		site = strings.TrimPrefix(site, "www.")
		// "co.uk" or a host everybody can have a page on is no merchant.
		if s, icann := publicsuffix.PublicSuffix(site); s == site && (icann || strings.Contains(s, ".")) {
			return w, fmt.Errorf("%q is not one merchant", m)
		}
		if !slices.Contains(sites, site) {
			sites = append(sites, site)
		}
	}
	slices.Sort(sites)
	if w.Merchants = sites; len(sites) > maxMerchants {
		return w, fmt.Errorf("at most %d merchants", maxMerchants)
	}
	if !w.Ask && len(sites) == 0 {
		return w, errors.New("without a list of merchants every purchase is asked about")
	}
	return w, nil
}

// Sells says whether site is one of the wallet's merchants or below one.
func (w Wallet) Sells(site string) bool {
	return slices.ContainsFunc(w.Merchants, func(m string) bool { return site == m || strings.HasSuffix(site, "."+m) })
}

// Check decides one purchase with what the month has cost so far.
func (w Wallet) Check(p Purchase, used int64) error {
	switch {
	case p.Currency != w.Currency:
		return Refusal("the wallet is in " + w.Currency + "; a purchase in " + p.Currency + " is not possible")
	case len(w.Merchants) > 0 && !w.Sells(p.Site):
		return Refusal(p.Site + " is not among the merchants this wallet may buy from")
	case p.Amount > w.PerPurchase:
		return Refusal("the amount is above the limit for one purchase, " + FormatAmount(w.PerPurchase) + " " + w.Currency)
	case p.Amount > w.PerMonth-used:
		return Refusal("the amount is above what is left this month, " + FormatAmount(max(0, w.PerMonth-used)) + " " + w.Currency)
	}
	return nil
}

// NewPurchase checks what the agent says about a purchase. site is the
// browser's word.
func NewPurchase(site, amount, currency, purpose string) (Purchase, error) {
	p := Purchase{Currency: strings.ToUpper(strings.TrimSpace(currency)), Purpose: strings.Join(strings.Fields(purpose), " ")}
	var err error
	if p.Site, err = secrets.CleanSite(site); err != nil {
		return p, err
	}
	if p.Amount, err = ParseAmount(amount); err != nil {
		return p, err
	}
	if !slices.Contains(Currencies, p.Currency) {
		return p, fmt.Errorf("the currency is one of %s", strings.Join(Currencies, ", "))
	}
	if p.Purpose == "" || utf8.RuneCountInString(p.Purpose) > maxPurpose || strings.IndexFunc(p.Purpose, unicode.IsControl) >= 0 {
		return p, fmt.Errorf("purpose says in a few words what is bought, in at most %d characters", maxPurpose)
	}
	return p, nil
}

// Store keeps wallets and purchases.
type Store struct {
	pool *pgxpool.Pool
	// Provider is nil where the instance has none: then nothing is bought.
	Provider Provider
}

// New is a store on the pool.
func New(pool *pgxpool.Pool, p Provider) *Store { return &Store{pool: pool, Provider: p} }

type querier interface {
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
}

func get(ctx context.Context, q querier, agentID uuid.UUID, lock string) (Wallet, error) {
	var w Wallet
	err := q.QueryRow(ctx, `SELECT currency, per_purchase, per_month, ask, merchants FROM agent_wallets WHERE agent_id=$1`+lock, agentID).
		Scan(&w.Currency, &w.PerPurchase, &w.PerMonth, &w.Ask, &w.Merchants)
	if errors.Is(err, pgx.ErrNoRows) {
		return w, ErrNone
	}
	return w, err
}

// Get is the agent's wallet, or ErrNone.
func (s *Store) Get(ctx context.Context, agentID uuid.UUID) (Wallet, error) {
	return get(ctx, s.pool, agentID, "")
}

// Put sets a wallet up or changes it. w comes from Clean.
func (s *Store) Put(ctx context.Context, orgID, agentID uuid.UUID, by *uuid.UUID, w Wallet) error {
	_, err := s.pool.Exec(ctx, `INSERT INTO agent_wallets (agent_id, org_id, currency, per_purchase, per_month, ask, merchants, updated_by)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
		ON CONFLICT (agent_id) DO UPDATE SET currency=$3, per_purchase=$4, per_month=$5, ask=$6, merchants=$7, updated_by=$8, updated_at=now()`,
		agentID, orgID, w.Currency, w.PerPurchase, w.PerMonth, w.Ask, w.Merchants, by)
	return err
}

// Remove takes the wallet away; the statement stays.
func (s *Store) Remove(ctx context.Context, agentID uuid.UUID) error {
	_, err := s.pool.Exec(ctx, `DELETE FROM agent_wallets WHERE agent_id=$1`, agentID)
	return err
}

// used is what the month has cost, in one currency. What is under way counts.
func used(ctx context.Context, q querier, agentID uuid.UUID, currency string) (n int64, err error) {
	err = q.QueryRow(ctx, `SELECT COALESCE(sum(amount),0)::bigint FROM agent_purchases
		WHERE agent_id=$1 AND currency=$2 AND status IN ('open','sent') AND spent_at >= date_trunc('month', now())`, agentID, currency).Scan(&n)
	return n, err
}

// Used is what the agent has spent this month.
func (s *Store) Used(ctx context.Context, agentID uuid.UUID, currency string) (int64, error) {
	return used(ctx, s.pool, agentID, currency)
}

// MustAsk decides whether a purchase the wallet allows needs a person's yes.
func (s *Store) MustAsk(ctx context.Context, agentID, taskID uuid.UUID, p Purchase) (bool, error) {
	w, err := s.Get(ctx, agentID)
	if err != nil {
		return true, err
	}
	n, err := s.Used(ctx, agentID, w.Currency)
	if err != nil {
		return true, err
	}
	if err := w.Check(p, n); err != nil {
		return true, err
	}
	if w.Ask {
		return true, nil
	}
	var again bool
	err = s.pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM agent_purchases WHERE agent_id=$1 AND task_id=$2 AND site=$3
		AND amount=$4 AND currency=$5 AND status IN ('open','sent') AND spent_at > $6)`,
		agentID, taskID, p.Site, p.Amount, p.Currency, time.Now().Add(-repeatWithin)).Scan(&again)
	return again || err != nil, err
}

// Asked notes a purchase that waits for its approval.
func (s *Store) Asked(ctx context.Context, orgID, agentID, taskID, approvalID uuid.UUID, p Purchase) error {
	_, err := s.pool.Exec(ctx, `INSERT INTO agent_purchases (id, org_id, agent_id, task_id, approval_id, site, amount, currency, purpose, status)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,'asked')`, uuid.New(), orgID, agentID, taskID, approvalID, p.Site, p.Amount, p.Currency, p.Purpose)
	return err
}

// Waiting is the approval the same purchase already waits for. A no holds for
// the piece of work it was said in: asked again there, it is a Refusal.
func (s *Store) Waiting(ctx context.Context, agentID, taskID uuid.UUID, p Purchase) (uuid.UUID, bool, error) {
	var (
		id     uuid.UUID
		status string
	)
	err := s.pool.QueryRow(ctx, `SELECT a.id, a.status FROM agent_purchases p JOIN approvals a ON a.id=p.approval_id
		WHERE p.agent_id=$1 AND p.status='asked' AND p.site=$2 AND p.amount=$3 AND p.currency=$4 AND p.purpose=$5
		  AND (a.status='pending' OR a.status='denied' AND p.task_id=$6)
		ORDER BY p.created_at DESC LIMIT 1`, agentID, p.Site, p.Amount, p.Currency, p.Purpose, taskID).Scan(&id, &status)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		return id, false, nil
	case err != nil:
		return id, false, err
	case status == "denied":
		return id, false, Refusal("a person said no to this purchase; do not ask again in this task")
	}
	return id, true, nil
}

// Begin counts a purchase against the wallet and says under which id. The
// wallet is locked meanwhile: two at once cannot both fit into what is left.
// approvalID is the approval it was granted with, uuid.Nil without one.
func (s *Store) Begin(ctx context.Context, orgID, agentID, taskID, approvalID uuid.UUID, p Purchase) (uuid.UUID, error) {
	id := uuid.New()
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		w, err := get(ctx, tx, agentID, " FOR UPDATE")
		if err != nil {
			return err
		}
		n, err := used(ctx, tx, agentID, w.Currency)
		if err != nil {
			return err
		}
		if err := w.Check(p, n); err != nil {
			return err
		}
		if approvalID != uuid.Nil {
			err := tx.QueryRow(ctx, `UPDATE agent_purchases SET status='open', spent_at=now()
				WHERE approval_id=$1 AND agent_id=$2 AND status='asked' AND site=$3 AND amount=$4 AND currency=$5 RETURNING id`,
				approvalID, agentID, p.Site, p.Amount, p.Currency).Scan(&id)
			if errors.Is(err, pgx.ErrNoRows) {
				return ErrNotAsked
			}
			return err
		}
		if !w.Ask {
			_, err = tx.Exec(ctx, `INSERT INTO agent_purchases (id, org_id, agent_id, task_id, site, amount, currency, purpose, status, spent_at)
				VALUES ($1,$2,$3,$4,$5,$6,$7,$8,'open',now())`, id, orgID, agentID, taskID, p.Site, p.Amount, p.Currency, p.Purpose)
			return err
		}
		return Refusal("this wallet asks about every purchase")
	})
	if err != nil && approvalID != uuid.Nil {
		// The approval is used up; the statement must not go on saying that
		// somebody is being waited for.
		_, _ = s.pool.Exec(ctx, `UPDATE agent_purchases SET status='failed' WHERE approval_id=$1 AND status='asked'`, approvalID)
	}
	return id, err
}

// Issue makes the card of a purchase that has begun. Where that fails, the
// purchase is off and its amount free again.
func (s *Store) Issue(ctx context.Context, id uuid.UUID, p Purchase) (Card, error) {
	if s.Provider == nil {
		return Card{}, errors.New("no card provider")
	}
	c, err := s.Provider.Issue(ctx, Order{ID: id, Amount: p.Amount, Currency: p.Currency, Site: p.Site, Purpose: p.Purpose})
	if err == nil {
		_, err = s.pool.Exec(ctx, `UPDATE agent_purchases SET card_ref=$2, last4=$3 WHERE id=$1`, id, c.Ref, c.Last4())
	}
	if err != nil {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		defer cancel()
		if c.Ref != "" {
			_ = s.Provider.Close(ctx, c.Ref)
		}
		_, _ = s.pool.Exec(ctx, `UPDATE agent_purchases SET status='failed', card_closed=TRUE WHERE id=$1`, id)
		return Card{}, err
	}
	return c, nil
}

// Done says how a purchase of the agent went. sent: the card went to the
// merchant. Otherwise nothing did; the card is closed before the amount is
// free again, so that it cannot be spent twice.
func (s *Store) Done(ctx context.Context, agentID, id uuid.UUID, sent bool) error {
	if sent {
		_, err := s.pool.Exec(ctx, `UPDATE agent_purchases SET status='sent' WHERE id=$1 AND agent_id=$2 AND status='open'`, id, agentID)
		return err
	}
	var ref string
	err := s.pool.QueryRow(ctx, `SELECT card_ref FROM agent_purchases WHERE id=$1 AND agent_id=$2 AND status='open'`, id, agentID).Scan(&ref)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	if s.Provider == nil {
		return errors.New("no card provider to close the card")
	}
	if err := s.Provider.Close(ctx, ref); err != nil {
		return fmt.Errorf("card not closed, the amount stays counted: %w", err)
	}
	_, err = s.pool.Exec(ctx, `UPDATE agent_purchases SET status='failed', card_closed=TRUE WHERE id=$1 AND status='open'`, id)
	return err
}

// CloseOld closes the cards of purchases that lie long enough behind.
func (s *Store) CloseOld(ctx context.Context) (int, error) {
	if s.Provider == nil {
		return 0, nil
	}
	rows, err := s.pool.Query(ctx, `SELECT id, card_ref FROM agent_purchases WHERE card_ref<>'' AND NOT card_closed AND spent_at < $1 LIMIT 200`,
		time.Now().Add(-cardLife))
	if err != nil {
		return 0, err
	}
	type card struct {
		ID  uuid.UUID
		Ref string
	}
	list, err := pgx.CollectRows(rows, pgx.RowToStructByPos[card])
	if err != nil {
		return 0, err
	}
	n := 0
	var errs []error
	for _, c := range list {
		if err := s.Provider.Close(ctx, c.Ref); err != nil {
			errs = append(errs, err)
			continue
		}
		if _, err := s.pool.Exec(ctx, `UPDATE agent_purchases SET card_closed=TRUE WHERE id=$1`, c.ID); err != nil {
			errs = append(errs, err)
			continue
		}
		n++
	}
	return n, errors.Join(errs...)
}

// List is the statement, the latest first.
func (s *Store) List(ctx context.Context, agentID uuid.UUID, limit int) ([]Purchase, error) {
	rows, err := s.pool.Query(ctx, `SELECT p.id, p.task_id, p.approval_id, p.site, p.amount, p.currency, p.purpose,
			CASE WHEN p.status='asked' AND a.status IN ('denied','expired') THEN 'refused'
			     WHEN p.status='asked' AND a.status='approved' THEN 'approved' ELSE p.status END,
			p.last4, COALESCE(h.display_name,''), COALESCE(p.spent_at, p.created_at)
		FROM agent_purchases p LEFT JOIN approvals a ON a.id=p.approval_id LEFT JOIN humans h ON h.id=a.decided_by
		WHERE p.agent_id=$1 ORDER BY p.created_at DESC LIMIT $2`, agentID, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (p Purchase, err error) {
		err = r.Scan(&p.ID, &p.TaskID, &p.ApprovalID, &p.Site, &p.Amount, &p.Currency, &p.Purpose, &p.Status, &p.Last4, &p.DecidedBy, &p.At)
		return p, err
	})
}
