package daemon

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeClaude creates a fake `claude` binary that writes its arguments to
// args.txt and emits a predefined stream-json protocol.
func fakeClaude(t *testing.T, script string) (bin, dir string) {
	t.Helper()
	dir = t.TempDir()
	bin = filepath.Join(dir, "claude")
	content := "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"" + dir + "/args.txt\"\n" + script + "\n"
	if err := os.WriteFile(bin, []byte(content), 0o755); err != nil {
		t.Fatal(err)
	}
	return bin, dir
}

func TestClaudeCodeAdapterFlagsAndResult(t *testing.T) {
	bin, dir := fakeClaude(t, `
cat <<'EOF'
{"type":"system","subtype":"init","session_id":"sess-123"}
{"type":"assistant","message":{"content":"denke nach"}}
{"type":"result","subtype":"success","session_id":"sess-123","result":"Erledigt.\nCOVEY_STATUS: {\"status\":\"done\",\"result\":\"Ticket beantwortet\",\"memory\":\"Kunde nutzt Chrome\"}","total_cost_usd":0.42,"usage":{"input_tokens":100,"output_tokens":50}}
EOF`)
	adapter := &ClaudeCode{Binary: bin}

	var events []string
	res, err := adapter.Run(context.Background(), RunSpec{
		TaskID: "t1", Title: "Ticket 42", Body: "Bitte prüfen",
		SystemPrompt: "Du bist der Support-Agent.",
		Model:        "claude-opus-4-8",
		AllowedTools: []string{"Bash", "Read"},
		MaxTurns:     30,
		HomeDir:      dir,
	}, func(kind string, payload json.RawMessage) {
		events = append(events, string(payload))
	})
	if err != nil {
		t.Fatal(err)
	}
	if res.Status != "done" || res.Result != "Ticket beantwortet" || res.Memory != "Kunde nutzt Chrome" {
		t.Fatalf("result wrong: %+v", res)
	}
	if res.SessionID != "sess-123" {
		t.Fatalf("session_id missing: %+v", res)
	}
	if res.CostUSD != 0.42 || res.InputTokens != 100 {
		t.Fatalf("cost wrong: %+v", res)
	}
	if len(events) != 3 {
		t.Fatalf("every stream-json line must flow as an event, got %d", len(events))
	}

	args, err := os.ReadFile(filepath.Join(dir, "args.txt"))
	if err != nil {
		t.Fatal(err)
	}
	got := string(args)
	for _, want := range []string{"-p", "Ticket 42", "--output-format", "stream-json",
		"--append-system-prompt", "Du bist der Support-Agent.", "--allowedTools", "Bash,Read",
		"--max-turns", "30", "--model", "claude-opus-4-8", "--dangerously-skip-permissions"} {
		if !strings.Contains(got, want) {
			t.Fatalf("flag %q missing from args:\n%s", want, got)
		}
	}
	if strings.Contains(got, "--resume") {
		t.Fatal("without a resume session --resume must not be set")
	}
}

func TestClaudeCodeAdapterResume(t *testing.T) {
	bin, dir := fakeClaude(t, `
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"sess-123","result":"COVEY_STATUS: {\"status\":\"done\",\"result\":\"fortgesetzt\"}","total_cost_usd":0.1,"usage":{"input_tokens":10,"output_tokens":5}}
EOF`)
	adapter := &ClaudeCode{Binary: bin}
	res, err := adapter.Run(context.Background(), RunSpec{
		TaskID: "t1", Title: "Ticket 42", Body: "ursprünglicher text",
		ResumeSessionID: "sess-123",
		ResumeInput:     "Kunde: es war Chrome",
		HomeDir:         dir,
	}, func(string, json.RawMessage) {})
	if err != nil {
		t.Fatal(err)
	}
	if res.Status != "done" || res.Result != "fortgesetzt" {
		t.Fatalf("resume result wrong: %+v", res)
	}
	args, _ := os.ReadFile(filepath.Join(dir, "args.txt"))
	got := string(args)
	if !strings.Contains(got, "--resume") || !strings.Contains(got, "sess-123") {
		t.Fatalf("--resume <session_id> missing:\n%s", got)
	}
	if !strings.Contains(got, "Kunde: es war Chrome") {
		t.Fatalf("the resume input must be the new prompt:\n%s", got)
	}
	if strings.Contains(got, "ursprünglicher text") {
		t.Fatalf("on resume the old body must not be sent again:\n%s", got)
	}
	if strings.Contains(got, "--model") {
		t.Fatalf("without a model field --model must not be set:\n%s", got)
	}
}

func TestClaudeCodeAdapterBlocked(t *testing.T) {
	bin, dir := fakeClaude(t, `
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"sess-9","result":"COVEY_STATUS: {\"status\":\"blocked\",\"correlation_key\":\"zammad:ticket:7\",\"question\":\"Warte auf Kunde\"}","total_cost_usd":0.05,"usage":{"input_tokens":5,"output_tokens":2}}
EOF`)
	adapter := &ClaudeCode{Binary: bin}
	res, err := adapter.Run(context.Background(), RunSpec{TaskID: "t", Title: "x", HomeDir: dir},
		func(string, json.RawMessage) {})
	if err != nil {
		t.Fatal(err)
	}
	if res.Status != "blocked" || res.CorrelationKey != "zammad:ticket:7" || res.SessionID != "sess-9" {
		t.Fatalf("blocked mapping wrong: %+v", res)
	}
}

func TestClaudeCodeAdapterExitError(t *testing.T) {
	bin, dir := fakeClaude(t, "yes warning | head -c 5000 >&2; echo \"no session for $CLAUDE_CODE_OAUTH_TOKEN\" >&2; exit 7")
	adapter := &ClaudeCode{Binary: bin}
	res, err := adapter.Run(context.Background(), RunSpec{TaskID: "t", Title: "x", HomeDir: dir,
		Env: []string{"CLAUDE_CODE_OAUTH_TOKEN=made-up-token-value"}},
		func(string, json.RawMessage) {})
	if err != nil {
		t.Fatal(err)
	}
	if res.Status != "failed" || !strings.Contains(res.Error, "exit status 7") {
		t.Fatalf("exit ≠ 0 must yield failed: %+v", res)
	}
	// It says why (#994), and gives no credential away.
	if !strings.Contains(res.Error, "no session for") || strings.Contains(res.Error, "made-up-token-value") || len(res.Error) > 1200 {
		t.Errorf("the reason: %d characters, %q", len(res.Error), res.Error[max(0, len(res.Error)-120):])
	}
}

// TestClaudeCodeAdapterWorkDir secures the seam on which the sub-agent stands in
// the project checkout: cwd points into the project (only there does Claude Code
// find its CLAUDE.md, .claude/agents, skills), HOME stays the agent home (that
// is where ~/.claude, the wiki working copy and the caches live).
func TestClaudeCodeAdapterWorkDir(t *testing.T) {
	bin, home := fakeClaude(t, `
printf '%s\n' "$PWD" > "$HOME/cwd.txt"
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"s","result":"fertig","total_cost_usd":0.01,"usage":{"input_tokens":1,"output_tokens":1}}
EOF`)
	project := filepath.Join(home, "repos", "p1-main")
	if err := os.MkdirAll(project, 0o755); err != nil {
		t.Fatal(err)
	}
	adapter := &ClaudeCode{Binary: bin}
	if _, err := adapter.Run(context.Background(), RunSpec{
		TaskID: "t", Title: "Auftrag", HomeDir: home, WorkDir: project,
	}, func(string, json.RawMessage) {}); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(home, "cwd.txt"))
	if err != nil {
		t.Fatal(err)
	}
	// macOS: /var/… is a symlink to /private/var — suffix instead of equality.
	if cwd := strings.TrimSpace(string(got)); !strings.HasSuffix(cwd, filepath.Join("repos", "p1-main")) {
		t.Fatalf("cwd must lie inside the project checkout, was %q", cwd)
	}
}

// No runtime run inherits the daemon's COVEY_* variables — not even the outer
// one. Whatever a run needs, the caller passes explicitly (COVEY_ACTION_PORT,
// brokered key); nothing is inherited, otherwise the daemon token would be open
// to every subprocess.
func TestClaudeCodeAdapterDropsDaemonEnv(t *testing.T) {
	t.Setenv("COVEY_DAEMON_TOKEN", "daemon-jwt-geheim")
	t.Setenv("COVEY_AGENT_ID", "agent-1")
	bin, home := fakeClaude(t, `
printf 'token=%s agent=%s port=%s\n' "$COVEY_DAEMON_TOKEN" "$COVEY_AGENT_ID" "$COVEY_ACTION_PORT" > "$HOME/env.txt"
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"s","result":"fertig"}
EOF`)
	adapter := &ClaudeCode{Binary: bin}
	if _, err := adapter.Run(context.Background(), RunSpec{
		TaskID: "t", Title: "x", HomeDir: home, Env: []string{"COVEY_ACTION_PORT=4711"},
	}, func(string, json.RawMessage) {}); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(home, "env.txt"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(got)) != "token= agent= port=4711" {
		t.Fatalf("the daemon environment must not be inherited, the action port must arrive: %q", got)
	}
}

// Without a WorkDir everything stays as before: the outer run starts in the home.
func TestClaudeCodeAdapterWorkDirDefaultsToHome(t *testing.T) {
	bin, home := fakeClaude(t, `
printf '%s\n' "$PWD" > "$HOME/cwd.txt"
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"s","result":"fertig"}
EOF`)
	adapter := &ClaudeCode{Binary: bin}
	if _, err := adapter.Run(context.Background(), RunSpec{TaskID: "t", Title: "x", HomeDir: home},
		func(string, json.RawMessage) {}); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(filepath.Join(home, "cwd.txt"))
	if cwd := strings.TrimSpace(string(got)); !strings.HasSuffix(cwd, filepath.Base(home)) {
		t.Fatalf("without a WorkDir the run must start in the home, was %q", cwd)
	}
}

// A task that went blocked while runs still started in the home has its
// session there. Resuming it from its scratch directory would make Claude Code
// look in the wrong project directory and lose the thread (#271).
func TestClaudeCodeAdapterResumeStartsWhereTheSessionLies(t *testing.T) {
	bin, home := fakeClaude(t, `
printf '%s\n' "$PWD" > "$HOME/cwd.txt"
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"sess-old","result":"fertig"}
EOF`)
	scratch := filepath.Join(home, "scratch", "25456bd1-83f7-487f-a7d2-2aa2f1a8dcea")
	if err := os.MkdirAll(scratch, 0o755); err != nil {
		t.Fatal(err)
	}
	session := func(cwd, id string) {
		dir := filepath.Join(home, ".claude", "projects", claudeProjectKey(cwd))
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, id+".jsonl"), []byte("{}\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	run := func(id string) string {
		t.Helper()
		adapter := &ClaudeCode{Binary: bin}
		if _, err := adapter.Run(context.Background(), RunSpec{
			TaskID: "t", Title: "x", HomeDir: home, WorkDir: scratch,
			ResumeSessionID: id, ResumeInput: "weiter",
		}, func(string, json.RawMessage) {}); err != nil {
			t.Fatal(err)
		}
		got, _ := os.ReadFile(filepath.Join(home, "cwd.txt"))
		return strings.TrimSpace(string(got))
	}

	session(home, "sess-old")
	if cwd := run("sess-old"); strings.Contains(cwd, "scratch") {
		t.Fatalf("a session recorded in the home must be resumed from the home, ran in %q", cwd)
	}

	session(scratch, "sess-new")
	if cwd := run("sess-new"); !strings.HasSuffix(cwd, filepath.Base(scratch)) {
		t.Fatalf("a session recorded in the scratch directory must stay there, ran in %q", cwd)
	}

	// Found nowhere: WorkDir, as for any run. Falling back to the home on a
	// guess would bring the heap back.
	if cwd := run("sess-unknown"); !strings.HasSuffix(cwd, filepath.Base(scratch)) {
		t.Fatalf("an unknown session must start in WorkDir, ran in %q", cwd)
	}
}

func TestClaudeProjectKey(t *testing.T) {
	for in, want := range map[string]string{
		"/home/agent":                    "-home-agent",
		"/home/agent/scratch/a1-b2":      "-home-agent-scratch-a1-b2",
		"/Users/x/Documents/Fun.Projekt": "-Users-x-Documents-Fun-Projekt",
		"/home/agent/prüfung_1":          "-home-agent-pr-fung-1",
	} {
		if got := claudeProjectKey(in); got != want {
			t.Fatalf("claudeProjectKey(%q) = %q, want %q", in, got, want)
		}
	}
}

// The cached input side is the point of the billing: input_tokens counts only
// what did NOT come out of the prompt cache. With Claude Code that is a handful
// of tokens against millions of cache reads — a run booked without the two
// cache fields looks a thousand times cheaper than it is. The numbers are those
// of a real run of tester-1.
func TestClaudeCodeAdapterCountsCachedInputAndModel(t *testing.T) {
	bin, home := fakeClaude(t, `
cat <<'EOF'
{"type":"assistant","session_id":"s","message":{"model":"claude-opus-5","content":"arbeite"}}
{"type":"result","subtype":"success","session_id":"s","result":"fertig","total_cost_usd":2.39,"usage":{"input_tokens":56,"output_tokens":15804,"cache_read_input_tokens":2341568,"cache_creation_input_tokens":81936}}
EOF`)
	adapter := &ClaudeCode{Binary: bin}
	res, err := adapter.Run(context.Background(), RunSpec{TaskID: "t", Title: "x", HomeDir: home},
		func(string, json.RawMessage) {})
	if err != nil {
		t.Fatal(err)
	}
	if res.InputTokens != 56 || res.CacheReadTokens != 2341568 || res.CacheCreationTokens != 81936 {
		t.Fatalf("cached input side lost: %+v", res)
	}
	if got, want := res.TotalInputTokens(), int64(56+2341568+81936); got != want {
		t.Fatalf("TotalInputTokens = %d, want %d", got, want)
	}
	// The result event does not name the model — it has to be picked up from the
	// assistant events, otherwise every cost entry reads "unknown".
	if res.Model != "claude-opus-5" {
		t.Fatalf("model not recorded: %q", res.Model)
	}
}

// With an MCP config the action proxy is handed to the runtime as a tool server
// — and its tools have to stand in the SAME --allowedTools list. The flag is a
// whitelist and may appear only once; a second occurrence would overwrite the
// first, and the run would ask for permission on every action, which nobody
// answers in headless mode.
func TestClaudeCodeAdapterPassesMCPConfigInOneAllowlist(t *testing.T) {
	bin, dir := fakeClaude(t, `
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"s","result":"fertig"}
EOF`)
	adapter := &ClaudeCode{Binary: bin}
	if _, err := adapter.Run(context.Background(), RunSpec{
		TaskID: "t", Title: "x", HomeDir: dir,
		AllowedTools: []string{"Bash", "Read"},
		MCPConfig:    `{"mcpServers":{"covey":{"type":"http","url":"http://127.0.0.1:4711/mcp"}}}`,
	}, func(string, json.RawMessage) {}); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(dir, "args.txt"))
	if err != nil {
		t.Fatal(err)
	}
	s := string(got)
	if !strings.Contains(s, "--mcp-config") || !strings.Contains(s, "127.0.0.1:4711/mcp") {
		t.Fatalf("the MCP server is missing from the arguments:\n%s", s)
	}
	if n := strings.Count(s, "--allowedTools"); n != 1 {
		t.Fatalf("--allowedTools must appear exactly once, appeared %d times:\n%s", n, s)
	}
	if !strings.Contains(s, "Bash,Read,mcp__covey") {
		t.Fatalf("the proxy's tools belong in the allowlist alongside the others:\n%s", s)
	}
}

// --tools carries the loading scope and must stay clean of MCP names: the flag
// knows only built-in tools. The MCP tool reaches the run through
// --allowedTools — that is the whole division of labour between the two flags.
func TestClaudeCodeAdapterLimitsBuiltinToolsWithoutMCPNames(t *testing.T) {
	bin, dir := fakeClaude(t, `
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"s","result":"fertig"}
EOF`)
	adapter := &ClaudeCode{Binary: bin}
	if _, err := adapter.Run(context.Background(), RunSpec{
		TaskID: "t", Title: "x", HomeDir: dir,
		AllowedTools: []string{"Bash", "Read"},
		MCPConfig:    `{"mcpServers":{"covey":{"type":"http","url":"http://127.0.0.1:4711/mcp"}}}`,
	}, func(string, json.RawMessage) {}); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(filepath.Join(dir, "args.txt"))
	s := string(got)
	if !strings.Contains(s, "--tools") {
		t.Fatalf("--tools is missing; without it every built-in tool stays in the prompt:\n%s", s)
	}
	// The line after --tools is the list itself (one argument per line).
	lines := strings.Split(s, "\n")
	var list string
	for i, l := range lines {
		if l == "--tools" && i+1 < len(lines) {
			list = lines[i+1]
		}
	}
	if list != "Bash,Read" {
		t.Fatalf("--tools should carry exactly the built-in names, got %q:\n%s", list, s)
	}
}

// Without materialized skills the Skill tool stays out — it would only drag the
// built-in skills' descriptions into every turn (+2.454 tokens, measured).
func TestClaudeCodeAdapterSkillToolFollowsMaterializedSkills(t *testing.T) {
	for _, tc := range []struct {
		name   string
		skills bool
		want   string
	}{
		{"ohne Skills", false, "Bash,Read"},
		{"mit Skills", true, "Bash,Read,Skill"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			bin, dir := fakeClaude(t, `
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"s","result":"fertig"}
EOF`)
			adapter := &ClaudeCode{Binary: bin}
			if _, err := adapter.Run(context.Background(), RunSpec{
				TaskID: "t", Title: "x", HomeDir: dir,
				AllowedTools: []string{"Bash", "Read"},
				Skills:       tc.skills,
			}, func(string, json.RawMessage) {}); err != nil {
				t.Fatal(err)
			}
			got, _ := os.ReadFile(filepath.Join(dir, "args.txt"))
			if !strings.Contains(string(got), "\n"+tc.want+"\n") {
				t.Fatalf("expected tool list %q:\n%s", tc.want, got)
			}
		})
	}
}

// Without an MCP config nothing changes — the shell route as before.
func TestClaudeCodeAdapterWithoutMCPStaysAsBefore(t *testing.T) {
	bin, dir := fakeClaude(t, `
cat <<'EOF'
{"type":"result","subtype":"success","session_id":"s","result":"fertig"}
EOF`)
	adapter := &ClaudeCode{Binary: bin}
	if _, err := adapter.Run(context.Background(), RunSpec{
		TaskID: "t", Title: "x", HomeDir: dir, AllowedTools: []string{"Bash"},
	}, func(string, json.RawMessage) {}); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(filepath.Join(dir, "args.txt"))
	if strings.Contains(string(got), "--mcp-config") || strings.Contains(string(got), "mcp__covey") {
		t.Fatalf("without an MCP config no MCP flags:\n%s", got)
	}
}
