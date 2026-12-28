package daemon

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"
)

/* browser/pay (#983): the agent stands at the checkout and says what it buys
   for how much. The merchant is read off the browser, the control plane
   decides and hands out a card made for this one amount, and the plugin fills
   it in, sends the form and leaves nothing of it on the page, all within one
   action. The agent never sees the card. */

// PayBrowser is a browser plugin that can pay with a card.
type PayBrowser interface {
	// Pay fills in the card form of the open page and presses button. lookup is
	// asked for the card once the form and the button are found, with the site
	// the browser is on. sent says whether the button was pressed, also beside
	// an error. An error of lookup is returned as it is.
	Pay(ctx context.Context, button, postalCode string,
		lookup func(ctx context.Context, site string) (map[string]string, error)) (out map[string]any, sent bool, err error)
}

// RequestPurchase asks for a card.
type RequestPurchase struct {
	RequestID string `json:"request_id"`
	TaskID    string `json:"task_id,omitempty"`
	Site      string `json:"site"`
	Amount    string `json:"amount"`
	Currency  string `json:"currency"`
	Purpose   string `json:"purpose"`
}

// InjectCard is the answer: a card, a wait for somebody's yes, or a no.
type InjectCard struct {
	RequestID      string `json:"request_id"`
	Granted        bool   `json:"granted"`
	Reason         string `json:"reason,omitempty"`
	ApprovalID     string `json:"approval_id,omitempty"`
	CorrelationKey string `json:"correlation_key,omitempty"`
	PurchaseID     string `json:"purchase_id,omitempty"`
	Number         string `json:"number,omitempty"`
	Month          int    `json:"month,omitempty"`
	Year           int    `json:"year,omitempty"`
	CVC            string `json:"cvc,omitempty"`
	Holder         string `json:"holder,omitempty"`
}

// Never print a card: a stray %v must not reach a log.
func (c InjectCard) String() string { return fmt.Sprintf("card (granted=%t)", c.Granted) }

// GoString is the same for %#v.
func (c InjectCard) GoString() string { return c.String() }

// PurchaseDone says how it went. Sent: the card went to the merchant.
type PurchaseDone struct {
	PurchaseID string `json:"purchase_id"`
	Sent       bool   `json:"sent"`
}

func (c *Client) card(ctx context.Context, req RequestPurchase) (InjectCard, error) {
	req.RequestID = uuid.NewString()
	reqCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	msg, err := c.request(reqCtx, TypeRequestPurchase, req.RequestID, req)
	if err != nil {
		return InjectCard{}, err
	}
	return DecodePayload[InjectCard](msg)
}

type notNow struct{ InjectCard }

func (n notNow) Error() string { return "the purchase waits for an approval" }

// pay carries out browser/pay and answers as run does. It asks no guard rail
// itself: the control plane does, for the site the browser is on, together
// with the wallet, so that a person is asked once and sees where.
func (p *actionProxy) pay(ctx context.Context, params json.RawMessage) any {
	fail := func(m string) any { return map[string]any{"status": "error", "error": m} }
	var in struct {
		Amount   json.RawMessage `json:"amount"`
		Currency string          `json:"currency"`
		Purpose  string          `json:"purpose"`
		Button   string          `json:"button"`
		// PostalCode of the billing address, which some card forms ask for in
		// a frame the agent does not reach.
		PostalCode string `json:"postal_code"`
	}
	if err := json.Unmarshal(params, &in); err != nil {
		return fail("params: " + err.Error())
	}
	amount := strings.Trim(string(in.Amount), `" `)
	if amount == "" || in.Currency == "" || in.Purpose == "" || in.Button == "" {
		return fail(`pay needs {"amount":"23.90","currency":"EUR","purpose":"what is bought","button":"selector of the button that pays"}`)
	}
	live, _ := LiveBrowserSource()
	b, ok := live.(PayBrowser)
	if !ok {
		return fail("this sandbox's browser cannot pay; ask a person to your browser instead")
	}
	if _, err := p.client.credential(ctx, "browser", p.taskID); err != nil {
		return fail(err.Error())
	}
	step := p.client.browser.begin("pay", params)
	var card InjectCard
	out, sent, err := b.Pay(ctx, in.Button, in.PostalCode, func(ctx context.Context, site string) (map[string]string, error) {
		c, err := p.fetchCard(ctx, RequestPurchase{TaskID: p.taskID, Site: site, Amount: amount, Currency: in.Currency, Purpose: in.Purpose})
		switch {
		case err != nil:
			return nil, err
		case c.CorrelationKey != "":
			return nil, notNow{c}
		case !c.Granted:
			return nil, errors.New(c.Reason)
		}
		card = c
		return map[string]string{"number": c.Number, "month": fmt.Sprintf("%02d", c.Month), "year": fmt.Sprintf("%d", c.Year), "cvc": c.CVC, "holder": c.Holder}, nil
	})
	step(err == nil)
	var wait notNow
	if errors.As(err, &wait) {
		return map[string]any{"status": "pending_approval", "approval_id": wait.ApprovalID, "correlation_key": wait.CorrelationKey,
			"hint": "Nothing was paid. Leave the checkout as it is, wait for the approval, then call browser/pay again with exactly the same parameters."}
	}
	if card.PurchaseID != "" {
		if e := p.client.send(TypePurchaseDone, PurchaseDone{PurchaseID: card.PurchaseID, Sent: sent}); e != nil {
			p.client.log.Warn("outcome of a purchase not reported", "purchase", card.PurchaseID, "err", e)
		}
	}
	result := map[string]any{"status": "ok", "data": maskSecrets(out, cardWords(card.Number))}
	if err != nil {
		msg := maskSecretText(err.Error(), cardWords(card.Number))
		if sent {
			msg += ". The card had been sent: the purchase may have gone through. Look at the page and at the mail before you try again."
		}
		result = map[string]any{"status": "error", "error": msg}
	}
	audit, _ := json.Marshal(map[string]any{"action": "browser:pay", "ok": err == nil, "sent": sent, "purchase_id": card.PurchaseID,
		"params": map[string]any{"amount": amount, "currency": in.Currency, "purpose": in.Purpose, "button": in.Button}})
	_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
	return result
}

// cardWords are the ways a page writes the number.
func cardWords(number string) map[string]string {
	if number == "" {
		return nil
	}
	var groups []string
	for rest := number; rest != ""; {
		n := min(4, len(rest))
		groups, rest = append(groups, rest[:n]), rest[n:]
	}
	return map[string]string{number: "card", strings.Join(groups, " "): "card", strings.Join(groups, "-"): "card"}
}
