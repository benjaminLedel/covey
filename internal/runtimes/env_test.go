package runtimes

import (
	"strings"
	"testing"
)

func TestValidateEnvAcceptsConfiguration(t *testing.T) {
	if err := ValidateEnv(map[string]string{"TZ": "Europe/Berlin", "PIP_INDEX_URL": "https://mirror.example.org/simple", "empty_ok": ""}); err != nil {
		t.Fatalf("plain configuration refused: %v", err)
	}
	if err := ValidateEnv(nil); err != nil {
		t.Fatalf("no variables refused: %v", err)
	}
}

func TestValidateEnvRefuses(t *testing.T) {
	long := strings.Repeat("x", MaxEnvValueLen+1)
	for name, tc := range map[string]struct {
		env  map[string]string
		want string
	}{
		"the engine's address":   {map[string]string{"COVEY_EDUCA_BASE_URL": "https://llm.example.org"}, "under Endpoint"},
		"platform namespace":     {map[string]string{"COVEY_DAEMON_TOKEN": "x"}, "COVEY_ namespace"},
		"namespace, lower case":  {map[string]string{"covey_ws_url": "x"}, "COVEY_ namespace"},
		"egress proxy":           {map[string]string{"HTTPS_PROXY": "http://elsewhere.example.org"}, "egress proxy"},
		"egress proxy, node":     {map[string]string{"NODE_USE_ENV_PROXY": "0"}, "egress proxy"},
		"egress proxy, lower":    {map[string]string{"https_proxy": "http://elsewhere.example.org"}, "egress proxy"},
		"agent home":             {map[string]string{"HOME": "/tmp"}, "agent home"},
		"an engine's credential": {map[string]string{"ANTHROPIC_API_KEY": "sk-made-up"}, "Secrets"},
		"not a name":             {map[string]string{"1ST": "x"}, "not a variable name"},
		"assignment in the name": {map[string]string{"A=B": "x"}, "not a variable name"},
		"two lines":              {map[string]string{"A": "x\ny"}, "single line"},
		"too long":               {map[string]string{"A": long}, "longer than"},
	} {
		err := ValidateEnv(tc.env)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: got %v, want an error containing %q", name, err, tc.want)
		}
	}

	many := map[string]string{}
	for i := 0; i <= MaxEnvVars; i++ {
		many["V"+strings.Repeat("A", i)] = "x"
	}
	if err := ValidateEnv(many); err == nil {
		t.Error("more variables than the bound were accepted")
	}
}
