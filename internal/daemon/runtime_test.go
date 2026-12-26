package daemon

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
)

func TestParseStatusLine(t *testing.T) {
	out := `Ich habe das Ticket gelesen und eine Rückfrage gestellt.

COVEY_STATUS: {"status":"blocked","correlation_key":"zammad:ticket:42","question":"Warte auf Screenshot"}`
	st, ok := ParseStatusLine(out)
	if !ok || st.Status != "blocked" || st.CorrelationKey != "zammad:ticket:42" {
		t.Fatalf("blocked status not parsed: %+v ok=%v", st, ok)
	}
}

func TestParseStatusLineLastWins(t *testing.T) {
	out := `COVEY_STATUS: {"status":"blocked","correlation_key":"a"}
Weitere Arbeit …
COVEY_STATUS: {"status":"done","result":"fertig","memory":"gelernt"}`
	st, ok := ParseStatusLine(out)
	if !ok || st.Status != "done" || st.Memory != "gelernt" {
		t.Fatalf("the last status line must win: %+v", st)
	}
}

func TestParseStatusLineMissing(t *testing.T) {
	if _, ok := ParseStatusLine("just text without a marker"); ok {
		t.Fatal("without a marker nothing may be parsed")
	}
	if _, ok := ParseStatusLine("COVEY_STATUS: no json"); ok {
		t.Fatal("broken JSON must not be ok")
	}
}

func TestApplyStatusBlockedWithoutKeyFails(t *testing.T) {
	var res RunResult
	applyStatus(&res, `COVEY_STATUS: {"status":"blocked","question":"?"}`)
	if res.Status != "failed" {
		t.Fatalf("blocked without a correlation_key must never park (unwakeable): %+v", res)
	}
}

func TestApplyStatusDefaultDone(t *testing.T) {
	var res RunResult
	applyStatus(&res, "just a plain answer")
	if res.Status != "done" || res.Result != "just a plain answer" {
		t.Fatalf("without a marker: done with the whole text, got %+v", res)
	}
}

func TestMockRuntimeBlockAndResume(t *testing.T) {
	m := Mock{}
	events := 0
	spec := RunSpec{
		TaskID: "t1", Title: "Ticket 42",
		Body: "Bitte klären.\n[mock:block key=zammad:ticket:42 question=Warte auf Kunde]",
	}
	res, err := m.Run(context.Background(), spec, func(string, json.RawMessage) { events++ })
	if err != nil {
		t.Fatal(err)
	}
	if res.Status != "blocked" || res.CorrelationKey != "zammad:ticket:42" {
		t.Fatalf("mock must block: %+v", res)
	}
	if res.SessionID == "" {
		t.Fatal("session_id must be set (for --resume)")
	}
	if events == 0 {
		t.Fatal("mock must emit runtime events (recording)")
	}

	// Resumption: the same directive must not block again.
	spec.ResumeSessionID = res.SessionID
	spec.ResumeInput = "Kunde hat geantwortet: Chrome 126"
	res2, err := m.Run(context.Background(), spec, func(string, json.RawMessage) {})
	if err != nil {
		t.Fatal(err)
	}
	if res2.Status != "done" {
		t.Fatalf("resume must deliver done: %+v", res2)
	}
	if res2.SessionID != res.SessionID {
		t.Fatal("resume must keep the session")
	}
}

func TestMockRuntimeDirectives(t *testing.T) {
	m := Mock{}
	res, _ := m.Run(context.Background(), RunSpec{
		TaskID: "t2", Title: "X",
		Body: "[mock:result Alles erledigt]\n[mock:memory Kunde nutzt Chrome]",
	}, func(string, json.RawMessage) {})
	if res.Status != "done" || res.Result != "Alles erledigt" || res.Memory != "Kunde nutzt Chrome" {
		t.Fatalf("directives wrong: %+v", res)
	}

	res, _ = m.Run(context.Background(), RunSpec{TaskID: "t3", Title: "X",
		Body: "[mock:fail kaputt]"}, func(string, json.RawMessage) {})
	if res.Status != "failed" || res.Error != "kaputt" {
		t.Fatalf("fail directive wrong: %+v", res)
	}
}

// BuiltinTools separates the two flags: built-in names go into --tools, MCP
// names do not — the flag would drop them silently while the tool disappears
// from the run.
func TestBuiltinToolsDropsMCPNames(t *testing.T) {
	got := BuiltinTools([]string{"Bash", "mcp__covey", "Read"}, false)
	want := []string{"Bash", "Read"}
	if len(got) != len(want) {
		t.Fatalf("got %v, want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("got %v, want %v", got, want)
		}
	}
}

// With skills the Skill tool joins them — but only once, even if the scope
// already names it.
func TestBuiltinToolsAddsSkillOnlyOnce(t *testing.T) {
	if got := BuiltinTools([]string{"Bash"}, true); len(got) != 2 || got[1] != "Skill" {
		t.Fatalf("Skill should be appended: %v", got)
	}
	if got := BuiltinTools([]string{"Bash", "Skill"}, true); len(got) != 2 {
		t.Fatalf("Skill must not be doubled: %v", got)
	}
}

// A scope of nothing but MCP names yields nil so the caller leaves the flag
// off: an EMPTY --tools list means "no tools at all" to the runtime, which
// would silently strip the run of its shell.
func TestBuiltinToolsEmptyStaysNil(t *testing.T) {
	if got := BuiltinTools([]string{"mcp__covey"}, false); got != nil {
		t.Fatalf("expected nil, got %v", got)
	}
}

// A run that happened has to leave a figure, even when it has no price. The
// guard around the cost message used to ask for money OR input tokens, and an
// engine that reports neither — a gateway prices nothing by design, and educa's
// endpoint loses the input side while streaming (spec/23) — had its whole
// consumption dropped: the output tokens it DID report went down with a message
// that was never sent, and the seat showed "0 tokens" for work that plainly
// happened.
func TestARunWithoutAPriceStillCounts(t *testing.T) {
	for _, tc := range []struct {
		name string
		res  RunResult
		want bool
	}{
		{"nothing at all", RunResult{}, false},
		{"money only", RunResult{CostUSD: 0.42}, true},
		{"fresh input only", RunResult{InputTokens: 61}, true},
		{"cache read only", RunResult{CacheReadTokens: 2_341_568}, true},
		{"cache write only", RunResult{CacheCreationTokens: 58_843}, true},
		// The case this exists for: no price, no input, output measured.
		{"output only — the gateway case", RunResult{OutputTokens: 944}, true},
	} {
		if got := tc.res.Measured(); got != tc.want {
			t.Errorf("%s: Measured() = %v, want %v", tc.name, got, tc.want)
		}
	}
}

// TestApplyStatusKeepsTheReply is #650: the text above the status line is the
// run's reply to the person, and it travels beside the status line's fields.
func TestApplyStatusKeepsTheReply(t *testing.T) {
	var res RunResult
	applyStatus(&res, "Hier die Übersicht:\n\n| Thema | Anzahl |\n|---|---|\n| Login | 4 |\n\nCOVEY_STATUS: {\"status\":\"done\",\"result\":\"Übersicht geliefert\"}")
	if res.Status != "done" || res.Result != "Übersicht geliefert" {
		t.Fatalf("the status line's fields: %+v", res)
	}
	if !strings.HasPrefix(res.Reply, "Hier die Übersicht:") || !strings.HasSuffix(res.Reply, "| Login | 4 |") {
		t.Fatalf("the reply is the text above the status line, trimmed: %q", res.Reply)
	}

	res = RunResult{}
	applyStatus(&res, "COVEY_STATUS: {\"status\":\"blocked\",\"correlation_key\":\"k\",\"question\":\"Welche?\"}")
	if res.Reply != "" || res.Question != "Welche?" {
		t.Fatalf("nothing above the line, no reply: %+v", res)
	}
}

// TestStatusLineWithQuotationMarks (#964): a quotation mark a model forgot to
// escape must not turn a question into a finished run.
func TestStatusLineWithQuotationMarks(t *testing.T) {
	var res RunResult
	applyStatus(&res, "Not yet.\nCOVEY_STATUS: {\"status\":\"blocked\", \"correlation_key\":\"covey:browser\",\"question\":\"Bitte klick auf „Weiter\", dann auf \\\"OK\\\".\",\"suggestions\":[\"Ja\"]}")
	if res.Status != "blocked" || res.CorrelationKey != "covey:browser" || res.Question != `Bitte klick auf „Weiter", dann auf "OK".` ||
		res.Reply != "Not yet." || len(res.Suggestions) != 1 {
		t.Errorf("read as %+v", res)
	}
	res = RunResult{}
	applyStatus(&res, `COVEY_STATUS: {"status":"done","result":"Es steht „Secure Area" da."}`)
	if res.Status != "done" || res.Result != `Es steht „Secure Area" da.` {
		t.Errorf("read as %+v", res)
	}
	res = RunResult{}
	applyStatus(&res, "All sent.\nCOVEY_STATUS: {status: done")
	if res.Status != "done" || res.Result != "All sent." {
		t.Errorf("an unreadable line: %+v", res)
	}
}
