package guardrails

import (
	"encoding/json"
	"testing"

	"github.com/google/uuid"
)

func rule(scope string, agentID *uuid.UUID, ruleType, pattern string) Rule {
	return Rule{ID: uuid.New(), ScopeLevel: scope, AgentID: agentID,
		RuleType: ruleType, Pattern: pattern, Enabled: true}
}

func TestEvaluateFailClosedPrecedence(t *testing.T) {
	agent := uuid.New()
	rules := []Rule{
		rule("global", nil, RuleRequireApproval, "zammad:reply_external"),
		rule("global", nil, RuleDenyAction, "zammad:reply_external"),
	}
	// Deny wins over RequireApproval, no matter the order.
	if v := Evaluate(rules, agent, "zammad:reply_external"); v.Decision != Deny {
		t.Fatalf("deny must win, got %s", v.Decision)
	}
}

func TestEvaluateWildcard(t *testing.T) {
	agent := uuid.New()
	rules := []Rule{rule("global", nil, RuleDenySystem, "hr:*")}
	if v := Evaluate(rules, agent, "hr:personalakte"); v.Decision != Deny {
		t.Fatalf("wildcard deny does not apply, got %s", v.Decision)
	}
	if v := Evaluate(rules, agent, "zammad"); v.Decision != Allow {
		t.Fatalf("unaffected system must be allowed, got %s", v.Decision)
	}
}

func TestEvaluateAgentScoping(t *testing.T) {
	a, b := uuid.New(), uuid.New()
	rules := []Rule{rule("agent", &a, RuleDenyAction, "zammad:escalate")}
	if v := Evaluate(rules, a, "zammad:escalate"); v.Decision != Deny {
		t.Fatalf("agent-scoped rule must apply to a, got %s", v.Decision)
	}
	if v := Evaluate(rules, b, "zammad:escalate"); v.Decision != Allow {
		t.Fatalf("agent-scoped rule must not hit b, got %s", v.Decision)
	}
}

func TestEvaluateDisabledRule(t *testing.T) {
	r := rule("global", nil, RuleDenyAction, "*")
	r.Enabled = false
	if v := Evaluate([]Rule{r}, uuid.New(), "anything"); v.Decision != Allow {
		t.Fatalf("disabled rule must not apply, got %s", v.Decision)
	}
}

func TestEvaluateRequireApproval(t *testing.T) {
	rules := []Rule{rule("global", nil, RuleRequireApproval, "zammad:reply_external")}
	v := Evaluate(rules, uuid.New(), "zammad:reply_external")
	if v.Decision != RequireApproval {
		t.Fatalf("got %s", v.Decision)
	}
	if v.Rule == nil {
		t.Fatal("triggering rule must come along (recording/alerts)")
	}
}

func TestValidate(t *testing.T) {
	agent := uuid.New()
	valid := func(r Rule) Rule {
		if len(r.Params) == 0 {
			r.Params = json.RawMessage(`{}`)
		}
		return r
	}
	cases := []struct {
		name    string
		rule    Rule
		wantErr bool
	}{
		{"deny global ok", valid(rule("global", nil, RuleDenyAction, "zammad:*")), false},
		{"approval agent ok", valid(rule("agent", &agent, RuleRequireApproval, "zammad:reply_external")), false},
		{"pattern missing", valid(rule("global", nil, RuleDenyAction, "  ")), true},
		{"unknown type", valid(rule("global", nil, "yolo", "*")), true},
		{"unknown scope", valid(rule("planet", nil, RuleDenyAction, "*")), true},
		{"agent scope without agent_id", valid(rule("agent", nil, RuleDenyAction, "*")), true},
		{"global with agent_id", valid(rule("global", &agent, RuleDenyAction, "*")), true},
		{"budget without usd", valid(rule("global", nil, RuleBudgetLimit, "*")), true},
	}
	for _, c := range cases {
		if err := Validate(c.rule); (err != nil) != c.wantErr {
			t.Errorf("%s: err=%v, wantErr=%v", c.name, err, c.wantErr)
		}
	}
	budget := rule("global", nil, RuleBudgetLimit, "*")
	budget.Params, _ = json.Marshal(map[string]float64{"usd": 5})
	if err := Validate(budget); err != nil {
		t.Errorf("budget with usd>0 must be valid: %v", err)
	}
}

func TestBudgetLimitTightestWins(t *testing.T) {
	agent := uuid.New()
	mk := func(scope string, aid *uuid.UUID, usd float64) Rule {
		r := rule(scope, aid, RuleBudgetLimit, "*")
		r.Params, _ = json.Marshal(map[string]float64{"usd": usd})
		return r
	}
	rules := []Rule{mk("global", nil, 10), mk("agent", &agent, 2.5)}
	if got := BudgetLimit(rules, agent); got != 2.5 {
		t.Fatalf("tightest cap must win, got %v", got)
	}
	if got := BudgetLimit(rules, uuid.New()); got != 10 {
		t.Fatalf("unrelated agent only gets the global cap, got %v", got)
	}
	if got := BudgetLimit(nil, agent); got != 0 {
		t.Fatalf("no rule means no cap, got %v", got)
	}
}

func TestStyleGateRules(t *testing.T) {
	agent := uuid.New()
	other := uuid.New()
	rules := []Rule{
		{ScopeLevel: "global", RuleType: RuleStyleGate, Pattern: "gitlab:comment*", Enabled: true, Params: json.RawMessage(`{"mode":"deny","min_words":40}`)},
		{ScopeLevel: "agent", AgentID: &other, RuleType: RuleStyleGate, Pattern: "*", Enabled: true},
		{ScopeLevel: "global", RuleType: RuleStyleGate, Pattern: "mail:*", Enabled: false},
		{ScopeLevel: "global", RuleType: RuleRequireApproval, Pattern: "*", Enabled: true},
	}
	got := StyleGates(rules, agent, "gitlab:comment_mr")
	if len(got) != 1 || got[0].Pattern != "gitlab:comment*" {
		t.Fatalf("StyleGates: %+v", got)
	}
	p, err := ParseStyleGate(got[0])
	if err != nil || p.Mode != StyleModeDeny || p.MinWords != 40 || p.MaxDenials != 2 {
		t.Fatalf("params: %+v %v", p, err)
	}
	if v := Evaluate(rules, agent, "gitlab:comment_mr"); v.Decision != RequireApproval {
		t.Fatalf("a style gate must not change Evaluate: %v", v.Decision)
	}
	if got := StyleGates(rules, agent, "mail:send"); len(got) != 0 {
		t.Fatalf("disabled rule applied: %+v", got)
	}
	if err := Validate(Rule{ScopeLevel: "global", RuleType: RuleStyleGate, Pattern: "*", Params: json.RawMessage(`{"mode":"loud"}`)}); err == nil {
		t.Fatal("unknown mode accepted")
	}
	if err := Validate(Rule{ScopeLevel: "global", RuleType: RuleStyleGate, Pattern: "*"}); err != nil {
		t.Fatalf("defaults rejected: %v", err)
	}
}

// TestRuleOnActionCoversItsForeignRefinement is #701.
func TestRuleOnActionCoversItsForeignRefinement(t *testing.T) {
	agent := uuid.New()
	plain := []Rule{{Enabled: true, RuleType: RuleDenyAction, Pattern: "covey:set_agent_config"}}
	if v := Evaluate(plain, agent, "covey:set_agent_config:foreign"); v.Decision != Deny {
		t.Errorf("a deny on the plain action has to cover :foreign, got %v", v.Decision)
	}
	if v := Evaluate(plain, agent, "covey:set_agent_config"); v.Decision != Deny {
		t.Errorf("the plain action itself: %v", v.Decision)
	}
	foreignOnly := []Rule{{Enabled: true, RuleType: RuleRequireApproval, Pattern: "covey:create_task:foreign"}}
	if v := Evaluate(foreignOnly, agent, "covey:create_task"); v.Decision != Allow {
		t.Errorf("a rule on the refinement alone must not cover the plain action, got %v", v.Decision)
	}
	other := []Rule{{Enabled: true, RuleType: RuleDenyAction, Pattern: "covey:create"}}
	if v := Evaluate(other, agent, "covey:create_task:foreign"); v.Decision != Allow {
		t.Errorf("only the exact base name is covered, got %v", v.Decision)
	}
}

func TestPatternWildcards(t *testing.T) {
	for _, c := range []struct {
		pattern, subject string
		want             bool
	}{
		{"*:delete*", "sharepoint:delete", true},
		{"*:delete*", "kubernetes:delete_pod", true},
		{"*:delete*", "gitlab:comment", false},
		{"*:delete*", "delete", false},
		{"*:delete", "crm:delete_all", false},
		{"*:delete", "covey:delete:foreign", true},
		{"mail:*draft", "mail:save_draft", true},
		{"mail:*draft", "mail:draft_send", false},
		{"a*b*b", "ab", false},
		{"a*b*b", "abxb", true},
		{"ab*ba", "aba", false},
		{"*", "zammad", true},
		{"zammad:*", "zammad:reply", true},
		{"zammad:*", "zammad", false},
		{"hr*", "hr-suite", true},
		{"zammad:reply", "zammad:reply_external", false},
	} {
		if got := matches(c.pattern, c.subject); got != c.want {
			t.Errorf("matches(%q, %q) = %v", c.pattern, c.subject, got)
		}
	}
}

// What a new organisation is promised holds for real actions (#981).
func TestDefaults(t *testing.T) {
	rules := Defaults(uuid.New())
	for i := range rules {
		rules[i].Enabled = true
		if err := Validate(rules[i]); err != nil {
			t.Error(rules[i].Pattern, err)
		}
	}
	for subject, want := range map[string]Decision{
		"sharepoint:delete": Deny, "kubernetes:delete_pod": Deny, "hr": Deny,
		"zammad:reply_external": RequireApproval, "zammad:reply_internal": Allow,
	} {
		if got := Evaluate(rules, uuid.New(), subject).Decision; got != want {
			t.Errorf("%s: %v, want %v", subject, got, want)
		}
	}
}

// A WebAssembly plugin reports one subject for the customer reply and the
// internal note. The rule a new organisation starts with has to hold anyway.
func TestSubjectsOfAReply(t *testing.T) {
	rules := Defaults(uuid.New())
	for i := range rules {
		rules[i].Enabled = true
	}
	for _, c := range []struct {
		subject, params string
		want            Decision
		under           string
	}{
		{"zammad:reply", `{"ticket_id":1,"body":"x","internal":false}`, RequireApproval, "zammad:reply_external"},
		{"zammad:reply", `{"ticket_id":1,"body":"x","Internal":false}`, RequireApproval, "zammad:reply_external"},
		{"zammad:reply", `{"internal":true,"INTERNAL":false}`, RequireApproval, "zammad:reply_external"},
		{"zammad:reply", `{"internal":"false"}`, RequireApproval, "zammad:reply_external"},
		{"zammad:reply", `{"internal":null}`, RequireApproval, "zammad:reply_external"},
		{"zammad:reply", `{"ticket_id":1,"body":"x","internal":true}`, Allow, "zammad:reply"},
		{"zammad:reply", `{"ticket_id":1,"body":"x"}`, Allow, "zammad:reply"},
		{"zammad:set_state", `{"state":"closed"}`, Allow, "zammad:set_state"},
		{"zammad:reply_external", `{"internal":false}`, RequireApproval, "zammad:reply_external"},
		{"zammad:reply_internal", `{"internal":true}`, Allow, "zammad:reply_internal"},
	} {
		v, under := EvaluateAny(rules, uuid.New(), Subjects(c.subject, json.RawMessage(c.params)))
		if v.Decision != c.want || under != c.under {
			t.Errorf("%s %s = %v under %s, want %v under %s", c.subject, c.params, v.Decision, under, c.want, c.under)
		}
	}
}

// A rule written on the name the plugin reports keeps covering the reply to a
// customer, and a deny on either name wins over an approval on the other.
func TestEvaluateAnyTakesTheStrictest(t *testing.T) {
	external := Subjects("zammad:reply", json.RawMessage(`{"internal":false}`))
	plain := []Rule{rule("global", nil, RuleRequireApproval, "zammad:reply")}
	if v, under := EvaluateAny(plain, uuid.New(), external); v.Decision != RequireApproval || under != "zammad:reply" {
		t.Errorf("rule on the plain name: %v under %s", v.Decision, under)
	}
	for _, denied := range []string{"zammad:reply", "zammad:reply_external"} {
		rules := []Rule{
			rule("global", nil, RuleRequireApproval, "zammad:*"),
			rule("global", nil, RuleDenyAction, denied),
		}
		if v, _ := EvaluateAny(rules, uuid.New(), external); v.Decision != Deny {
			t.Errorf("deny on %s: %v", denied, v.Decision)
		}
	}
}
