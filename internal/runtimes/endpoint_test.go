package runtimes

import (
	"reflect"
	"strings"
	"testing"
)

func TestNormalizeEndpoint(t *testing.T) {
	got, err := NormalizeEndpoint("educa-ai", Endpoint{
		BaseURL:      " http://vllm.example.org:8000/ ",
		Models:       []string{" Qwen/Qwen3-Coder ", "", "local-small", "Qwen/Qwen3-Coder"},
		EffortLevels: []string{"low", "high"},
	})
	if err != nil {
		t.Fatal(err)
	}
	want := Endpoint{BaseURL: "http://vllm.example.org:8000",
		Models: []string{"Qwen/Qwen3-Coder", "local-small"}, EffortLevels: []string{"low", "high"}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v, want %+v", got, want)
	}

	// Clearing is allowed everywhere, and yields empty lists rather than nil —
	// the columns are NOT NULL.
	got, err = NormalizeEndpoint("claude-code", Endpoint{})
	if err != nil || got.Models == nil || got.EffortLevels == nil {
		t.Fatalf("clearing: %+v, %v", got, err)
	}
}

func TestNormalizeEndpointRefuses(t *testing.T) {
	for name, tc := range map[string]struct {
		engine string
		in     Endpoint
		want   string
	}{
		"an engine in front of one provider": {"claude-code", Endpoint{BaseURL: "https://llm.example.org"}, "no configurable endpoint"},
		"models on such an engine":           {"claude-code", Endpoint{Models: []string{"x"}}, "no configurable endpoint"},
		"an unknown engine":                  {"gibtesnicht", Endpoint{BaseURL: "https://llm.example.org"}, "unknown engine"},
		"not a URL":                          {"educa-ai", Endpoint{BaseURL: "llm.example.org"}, "URL"},
		"another scheme":                     {"educa-ai", Endpoint{BaseURL: "ftp://llm.example.org"}, "http://"},
		"a credential in the URL":            {"educa-ai", Endpoint{BaseURL: "https://ada:made-up@llm.example.org"}, "user or password"},
		"a query":                            {"educa-ai", Endpoint{BaseURL: "https://llm.example.org/v1?key=made-up"}, "base URL"},
		"a model that reads as a flag":       {"educa-ai", Endpoint{Models: []string{"--dangerously-skip-permissions"}}, "not a model id"},
		"a model with a space":               {"educa-ai", Endpoint{Models: []string{"two words"}}, "not a model id"},
		"a level that reads as a flag":       {"educa-ai", Endpoint{EffortLevels: []string{"-x"}}, "not an effort level"},
	} {
		_, err := NormalizeEndpoint(tc.engine, tc.in)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: got %v, want an error containing %q", name, err, tc.want)
		}
	}
}

func TestTheSeatsListsReplaceTheEngines(t *testing.T) {
	// Without lists of its own a seat answers as its engine does.
	plain := Runtime{Engine: "educa-ai"}
	if !plain.AcceptsModel("gpt-oss-120b") || plain.AcceptsModel("local-small") {
		t.Fatal("a seat without a list has to follow the engine's declaration")
	}
	if !plain.AcceptsEffort("xhigh") || plain.AcceptsEffort("max") {
		t.Fatal("a seat without levels has to follow the engine's declaration")
	}

	// With them, they are the list — in both directions.
	own := Runtime{Engine: "educa-ai", Models: []string{"local-small"}, EffortLevels: []string{"low", "max"}}
	if !own.AcceptsModel("local-small") || own.AcceptsModel("gpt-oss-120b") || !own.AcceptsModel("") {
		t.Fatal("the seat's models have to replace the engine's, and empty stays the default")
	}
	if !own.AcceptsEffort("max") || own.AcceptsEffort("xhigh") || !own.AcceptsEffort("") {
		t.Fatal("the seat's levels have to replace the engine's, and empty stays the default")
	}
	if got := own.ModelsInEffect(); len(got) != 1 || got[0] != "local-small" {
		t.Fatalf("models in effect: %v", got)
	}
	if got := plain.EffortLevelsInEffect(); len(got) == 0 {
		t.Fatal("the engine's levels are in effect on a seat that names none")
	}
}
