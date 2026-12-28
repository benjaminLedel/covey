package workspace

import (
	"encoding/json"
	"regexp"
	"strings"

	"covey/internal/daemon"
)

// What the platform pays per million tokens, from the provider's price list
// (https://platform.claude.com/docs/en/about-claude/pricing). CacheCreation is
// the five-minute write; the one-hour write is twice the input price for every
// model.
//
// The list is also the list of models a workspace may use: a call nobody can
// price is a call no limit holds for.
var prices = daemon.PriceList{
	"claude-fable-5-2":  {Input: 8, Output: 40, CacheRead: 0.20, CacheCreation: 10},
	"claude-fable-5-1":  {Input: 10, Output: 50, CacheRead: 0.25, CacheCreation: 12.5},
	"claude-fable-5":    {Input: 10, Output: 50, CacheRead: 1, CacheCreation: 12.5},
	"claude-opus-5-6":   {Input: 4, Output: 20, CacheRead: 0.20, CacheCreation: 5},
	"claude-opus-5-5":   {Input: 4, Output: 20, CacheRead: 0.20, CacheCreation: 5},
	"claude-opus-5":     {Input: 5, Output: 25, CacheRead: 0.50, CacheCreation: 6.25},
	"claude-opus-4-8":   {Input: 5, Output: 25, CacheRead: 0.50, CacheCreation: 6.25},
	"claude-opus-4-7":   {Input: 5, Output: 25, CacheRead: 0.50, CacheCreation: 6.25},
	"claude-opus-4-6":   {Input: 5, Output: 25, CacheRead: 0.50, CacheCreation: 6.25},
	"claude-opus-4-5":   {Input: 5, Output: 25, CacheRead: 0.50, CacheCreation: 6.25},
	"claude-sonnet-5-6": {Input: 2, Output: 10, CacheRead: 0.10, CacheCreation: 2.5},
	"claude-sonnet-5-5": {Input: 2, Output: 10, CacheRead: 0.10, CacheCreation: 2.5},
	"claude-sonnet-5":   {Input: 2, Output: 10, CacheRead: 0.20, CacheCreation: 2.5},
	"claude-sonnet-4-6": {Input: 3, Output: 15, CacheRead: 0.30, CacheCreation: 3.75},
	"claude-haiku-5-5":  {Input: 0.10, Output: 0.50, CacheRead: 0.01, CacheCreation: 0.125},
	"claude-haiku-4-5":  {Input: 1, Output: 5, CacheRead: 0.10, CacheCreation: 1.25},
}

const (
	// Haiku 5.5 costs five times as much once the prompt is over 100,000 tokens.
	haikuLongPrompt = 100_000
	haikuLongFactor = 5
	webSearchUSD    = 0.01
)

var dated = regexp.MustCompile(`-20\d{6}$`)

// priceOf looks a model up by its exact id, with or without the date of a
// snapshot. Not by prefix: claude-opus-5-9 is not claude-opus-5, and guessing
// its price would be guessing the limit.
func priceOf(model string) (daemon.ModelPrice, bool) {
	p, ok := prices[dated.ReplaceAllString(strings.TrimSpace(model), "")]
	return p, ok
}

// tokens is the usage block of a Messages API answer.
type tokens struct {
	Input         int64 `json:"input_tokens"`
	Output        int64 `json:"output_tokens"`
	CacheRead     int64 `json:"cache_read_input_tokens"`
	CacheCreation int64 `json:"cache_creation_input_tokens"`
	CacheTTL      struct {
		Hour int64 `json:"ephemeral_1h_input_tokens"`
	} `json:"cache_creation"`
	ServerTools struct {
		WebSearch int64 `json:"web_search_requests"`
	} `json:"server_tool_use"`
}

// merge takes over what a later event of the stream says. Its counts are
// running totals, and a field it leaves out keeps its value.
func (t *tokens) merge(n tokens) {
	t.Input = max(t.Input, n.Input)
	t.Output = max(t.Output, n.Output)
	t.CacheRead = max(t.CacheRead, n.CacheRead)
	t.CacheCreation = max(t.CacheCreation, n.CacheCreation)
	t.CacheTTL.Hour = max(t.CacheTTL.Hour, n.CacheTTL.Hour)
	t.ServerTools.WebSearch = max(t.ServerTools.WebSearch, n.ServerTools.WebSearch)
}

func (t tokens) usage(model string) Usage {
	u := Usage{Model: model, Input: t.Input, Output: t.Output, CacheRead: t.CacheRead, CacheCreation: t.CacheCreation}
	p, ok := priceOf(model)
	if !ok {
		// Refused before the call; what answers under a name we do not know is
		// booked at the highest price rather than for free.
		p = prices["claude-fable-5"]
	}
	hour := min(t.CacheTTL.Hour, t.CacheCreation)
	u.USD = p.Cost(t.Input, t.Output, t.CacheRead, t.CacheCreation-hour) + float64(hour)*2*p.Input/1e6
	if strings.HasPrefix(model, "claude-haiku-5-5") && t.Input+t.CacheRead+t.CacheCreation > haikuLongPrompt {
		u.USD *= haikuLongFactor
	}
	u.USD += float64(t.ServerTools.WebSearch) * webSearchUSD
	return u
}

// UsageOf reads the usage of one whole answer, priced from the list.
func UsageOf(model string, raw json.RawMessage) (Usage, error) {
	var t tokens
	err := json.Unmarshal(raw, &t)
	return t.usage(model), err
}
