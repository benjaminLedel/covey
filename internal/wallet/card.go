package wallet

import (
	"context"
	"fmt"
	"strings"

	"github.com/google/uuid"
)

// Provider issues cards for one purchase each. The amount is the limit the
// provider itself holds the card to: what a page shows afterwards does not
// matter to it.
type Provider interface {
	Name() string
	// Issue makes a card that takes at most the order's amount, once. The same
	// order twice is the same card.
	Issue(ctx context.Context, o Order) (Card, error)
	// Close ends a card. One that is closed already is no error.
	Close(ctx context.Context, ref string) error
}

// Order is what a card is for.
type Order struct {
	ID       uuid.UUID
	Amount   int64
	Currency string
	Site     string
	Purpose  string
}

// Card is a card for one purchase. It passes through and is never stored.
type Card struct {
	Ref    string
	Number string
	Month  int
	Year   int
	CVC    string
	Holder string
}

// Last4 is what may be shown of the number.
func (c Card) Last4() string {
	if len(c.Number) < 4 {
		return ""
	}
	return c.Number[len(c.Number)-4:]
}

// Never print a card: a stray %v must not reach a log.
func (c Card) String() string { return "card …" + c.Last4() }

// GoString is the same for %#v.
func (c Card) GoString() string { return c.String() }

// NewProvider is the provider of that name; nil for none.
func NewProvider(name string) (Provider, error) {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "", "none":
		return nil, nil
	case "trial":
		return trial{}, nil
	}
	return nil, fmt.Errorf("unknown card provider %q (there is: trial)", name)
}

// trial hands out the number payment services publish for tests. It pays
// nowhere: shops in test mode take it, all others refuse it.
type trial struct{}

func (trial) Name() string { return "trial" }

func (trial) Issue(_ context.Context, o Order) (Card, error) {
	return Card{Ref: "trial-" + o.ID.String(), Number: "4242424242424242", Month: 12, Year: 2034, CVC: "123", Holder: "COVEY TRIAL"}, nil
}

func (trial) Close(context.Context, string) error { return nil }
