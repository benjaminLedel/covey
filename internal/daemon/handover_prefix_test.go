package daemon

import (
	"slices"
	"testing"
)

// flagValues reads the values of the flags that shape the cached prefix.
func flagValues(args []string) map[string]string {
	out := map[string]string{}
	for i := 0; i+1 < len(args); i++ {
		switch args[i] {
		case "--append-system-prompt", "--mcp-config", "--allowedTools", "--tools", "--model", "--effort":
			out[args[i]] = args[i+1]
		}
	}
	return out
}

// The handover run after a turn limit resumes the session; with a different
// prefix it re-wrote the whole context at the cache-write rate, about 20 times
// the read (#284). Both argument lists have to agree on every flag that shapes
// the prefix — they sit far apart in the file and nothing else ties them.
func TestHandoverRunKeepsTheCachedPrefix(t *testing.T) {
	spec := RunSpec{
		Title: "t", Body: "b",
		SystemPrompt:  "you are an agent",
		MemoryContext: "what you remember",
		AllowedTools:  []string{"Read", "Edit", "Bash(git *)"},
		MCPConfig:     `{"mcpServers":{}}`,
		Model:         "claude-opus-5",
		Effort:        "high",
		MaxTurns:      200,

		stableSystemPrompt: true,
	}
	run, _ := (&ClaudeCode{}).buildArgs(spec)
	handover := summaryArgs(spec, "sess-1")

	want, got := flagValues(run), flagValues(handover)
	for _, f := range []string{"--append-system-prompt", "--mcp-config", "--allowedTools", "--tools", "--model", "--effort"} {
		if want[f] == "" {
			t.Fatalf("the main run carries no %s — the spec above should set it", f)
		}
		if got[f] != want[f] {
			t.Errorf("%s: handover %q, run %q", f, got[f], want[f])
		}
	}
	if !slices.Contains(run, stableSystemPromptFlag) || !slices.Contains(handover, stableSystemPromptFlag) {
		t.Errorf("both runs keep the working directory out of the system prompt:\n%v\n%v", run, handover)
	}
	// It stays one turn on the resumed session.
	if i := slices.Index(handover, "--max-turns"); i < 0 || handover[i+1] != "1" {
		t.Errorf("the handover is one turn: %v", handover)
	}
	if i := slices.Index(handover, "--resume"); i < 0 || handover[i+1] != "sess-1" {
		t.Errorf("the handover resumes the session: %v", handover)
	}
}
