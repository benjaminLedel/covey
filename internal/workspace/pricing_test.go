package workspace

import (
	"context"
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"testing"

	"covey/internal/claudeapi"
	"covey/internal/llm"
)

func TestPriceOfIsExact(t *testing.T) {
	for _, m := range []string{"claude-opus-5-6", "claude-haiku-4-5-20251001", "claude-sonnet-5"} {
		if _, ok := priceOf(m); !ok {
			t.Errorf("%s has a price", m)
		}
	}
	for _, m := range []string{"", "claude-opus-5-9", "claude-opus-5-6-fast", "gpt-5"} {
		if _, ok := priceOf(m); ok {
			t.Errorf("%q must not borrow the price of a relative", m)
		}
	}
}

func TestUsagePrices(t *testing.T) {
	hour := tokens{Input: 1_000_000, Output: 100_000, CacheRead: 1_000_000, CacheCreation: 2_000_000}
	hour.CacheTTL.Hour = 1_000_000
	hour.ServerTools.WebSearch = 10
	for _, c := range []struct {
		name  string
		model string
		t     tokens
		usd   float64
	}{
		// 4 input + 2 output + 0.2 read + 5 five-minute write + 8 one-hour write + 0.10 search
		{"every kind", "claude-opus-5-6", hour, 19.3},
		{"short prompt", "claude-haiku-5-5", tokens{Input: 100_000, Output: 1000}, 0.0105},
		{"long prompt", "claude-haiku-5-5", tokens{Input: 100, CacheRead: 100_000}, 0.00505},
		{"unknown answers cost the most", "claude-something", tokens{Output: 1_000_000}, 50},
	} {
		if got := c.t.usage(c.model).USD; math.Abs(got-c.usd) > 1e-9 {
			t.Errorf("%s: %v, expected %v", c.name, got, c.usd)
		}
	}
}

// The control plane's own calls run under the same limit, so the models it
// picks have to be in the list.
func TestControlPlaneModelsHavePrices(t *testing.T) {
	var asked []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ Model string }
		_ = json.NewDecoder(r.Body).Decode(&in)
		asked = append(asked, in.Model)
		_, _ = w.Write([]byte(`{"content":[{"type":"text","text":"ok"}]}`))
	}))
	defer srv.Close()
	old := claudeapi.BaseURL
	claudeapi.BaseURL = srv.URL
	defer func() { claudeapi.BaseURL = old }()
	for _, tier := range []llm.Tier{llm.TierBest, llm.TierFast} {
		if _, err := llm.Anthropic("k", false).Complete(context.Background(), llm.Request{Tier: tier, MaxTokens: 1}); err != nil {
			t.Fatal(err)
		}
	}
	for _, m := range asked {
		if _, ok := priceOf(m); !ok {
			t.Errorf("%s has no price", m)
		}
	}
}
