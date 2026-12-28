package wallet

import (
	"fmt"
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestAmount(t *testing.T) {
	for in, want := range map[string]int64{"23.90": 2390, "23,9": 2390, " 5 ": 500, "0.01": 1, "0": 0, "-3": 0, "1.234,50": 0, "1,234": 0, "3 €": 0, "": 0, "1e3": 0} {
		got, err := ParseAmount(in)
		if got != want || (err == nil) != (want > 0) {
			t.Errorf("%q: %d, %v; want %d", in, got, err, want)
		}
	}
	if s := FormatAmount(2305); s != "23.05" {
		t.Error(s)
	}
}

func TestCleanWallet(t *testing.T) {
	ok := Wallet{Currency: "eur", PerPurchase: 5000, PerMonth: 20000, Merchants: []string{"https://www.Shop.example/cart", "shop.example", ""}}
	w, err := ok.Clean()
	if err != nil || w.Currency != "EUR" || len(w.Merchants) != 1 || w.Merchants[0] != "shop.example" {
		t.Fatalf("%+v, %v", w, err)
	}
	for name, change := range map[string]func(*Wallet){
		"currency":          func(w *Wallet) { w.Currency = "JPY" },
		"no limit":          func(w *Wallet) { w.PerPurchase = 0 },
		"month below":       func(w *Wallet) { w.PerMonth = 100 },
		"too much":          func(w *Wallet) { w.PerMonth = maxAmount + 1 },
		"all of a country":  func(w *Wallet) { w.Merchants = []string{"co.uk"} },
		"everybody's host":  func(w *Wallet) { w.Merchants = []string{"github.io"} },
		"not https":         func(w *Wallet) { w.Merchants = []string{"http://shop.example"} },
		"anywhere, unasked": func(w *Wallet) { w.Merchants = nil },
	} {
		w := ok
		change(&w)
		if _, err := w.Clean(); err == nil {
			t.Errorf("%s was taken", name)
		}
	}
}

func TestCheck(t *testing.T) {
	w := Wallet{Currency: "EUR", PerPurchase: 5000, PerMonth: 8000, Merchants: []string{"shop.example"}}
	p := Purchase{Site: "pay.shop.example", Amount: 3000, Currency: "EUR"}
	if err := w.Check(p, 5000); err != nil {
		t.Error(err)
	}
	for want, change := range map[string]func(*Purchase){
		"left this month": func(p *Purchase) { p.Amount = 3001 },
		"one purchase":    func(p *Purchase) { p.Amount = 5001 },
		"not among":       func(p *Purchase) { p.Site = "evilshop.example" },
		"is in EUR":       func(p *Purchase) { p.Currency = "USD" },
	} {
		q := p
		change(&q)
		if err := w.Check(q, 5000); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: %v", want, err)
		}
	}
	// A limit lowered below what is spent leaves nothing, not a negative rest.
	if err := w.Check(p, 9000); err == nil || !strings.Contains(err.Error(), "0.00") {
		t.Error(err)
	}
}

func TestACardIsNeverPrinted(t *testing.T) {
	c, _ := trial{}.Issue(t.Context(), Order{ID: uuid.New()})
	for _, f := range []string{"%v", "%+v", "%#v", "%s"} {
		if s := fmt.Sprintf(f, c); strings.Contains(s, c.Number) || strings.Contains(s, c.CVC) {
			t.Errorf("%s prints %s", f, s)
		}
	}
	if _, err := NewProvider("typo"); err == nil {
		t.Error("an unknown provider was taken")
	}
}
