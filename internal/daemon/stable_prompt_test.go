package daemon

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Two tasks of one agent must start with the same flags: the prompt cache
// matches by prefix, and one line that differs has the whole system prompt
// written again (#1044).
func TestTwoTasksShareTheCachedPrefix(t *testing.T) {
	spec := func(task, page string) RunSpec {
		return RunSpec{TaskID: task, Title: "t " + task, Body: "b", SystemPrompt: "you are an agent",
			MemoryContext: withScratch("## Relevant from your wiki\n\n"+page, "/home/agent/scratch/"+task),
			AllowedTools:  []string{"Read"}, stableSystemPrompt: true}
	}
	one, two := spec("11111111", "page one"), spec("22222222", "page two")
	if a, b := strings.Join(prefixArgs(one), "\x00"), strings.Join(prefixArgs(two), "\x00"); a != b {
		t.Fatalf("the prefix differs per task:\n%s\n%s", a, b)
	}
	_, prompt := (&ClaudeCode{}).buildArgs(one)
	for _, want := range []string{"t 11111111\n\nb", "page one", "~/scratch/11111111/"} {
		if !strings.Contains(prompt, want) {
			t.Errorf("%q is missing from the task's message:\n%s", want, prompt)
		}
	}
	// A resumed session has read all of it already.
	one.ResumeSessionID, one.ResumeInput = "sess", "the answer"
	if _, prompt = (&ClaudeCode{}).buildArgs(one); prompt != "the answer" {
		t.Errorf("a resumed run says only what is new, got %q", prompt)
	}
}

// A CLI without the flag refuses to start when it is passed.
func TestStablePromptFlagOnlyWhereTheCLIHasIt(t *testing.T) {
	for _, knows := range []bool{true, false} {
		help := "--resume"
		if knows {
			help += " " + stableSystemPromptFlag
		}
		dir := t.TempDir()
		bin := filepath.Join(dir, "claude")
		script := "#!/bin/sh\nif [ \"$1\" = --help ]; then echo '" + help + "'; exit 0; fi\n" +
			"echo \"$@\" > '" + dir + "/args'\necho '{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"ok\"}'\n"
		if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
			t.Fatal(err)
		}
		if _, err := (&ClaudeCode{Binary: bin}).Run(context.Background(), RunSpec{Title: "t", HomeDir: dir},
			func(string, json.RawMessage) {}); err != nil {
			t.Fatal(err)
		}
		args, _ := os.ReadFile(filepath.Join(dir, "args"))
		if got := strings.Contains(string(args), stableSystemPromptFlag); got != knows {
			t.Errorf("CLI knows the flag: %v, passed: %v", knows, got)
		}
	}
}
