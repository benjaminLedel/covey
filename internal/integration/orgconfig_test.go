package integration

import (
	"context"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"covey/internal/orgconfig"
)

// Agents as code (#915): a directory builds an organisation, a second run
// finds nothing to do, and an export of the result leads back to it.

var orgRepo = map[string]string{
	"covey.yaml": `kind: covey.org-config
version: 1
description: We build bridges.
targets: [zammad]
departments:
  - name: Support
    color: "#336699"
    leads: [lead, admin@test.local]
  - name: Research
egress:
  hosts:
    - pattern: api.example.org
      note: company API
  templates:
    - name: docs
      hosts: [{pattern: docs.example.org}]
guardrails:
  - rule_type: require_approval
    pattern: zammad:reply_external
  - rule_type: deny_system
    pattern: jira
    enabled: false
service_images:
  - pattern: postgres:*
    note: test databases
`,
	"skills/greeting/SKILL.md":             "---\nname: greeting\ndescription: How we say hello\nmetadata:\n  author: ada\n---\n\nHello.\n",
	"skills/greeting/logo.bin":             "\x00\x01\x02",
	"agents/lead/agent.yaml":               "display_name: Lead\n",
	"agents/lead/SOUL.md":                  "# Lead\n",
	"agents/helper/README.md":              "Not a part of the agent.\n",
	"agents/helper/SOUL.md":                "# Helper\n\nYou answer questions.\n",
	"agents/helper/ACCESS.md":              "- system: zammad   scope: read,comment\n",
	"agents/helper/EGRESS.md":              "templates: docs\n- host: www.example.org   notiz: website\n",
	"agents/helper/HEARTBEAT.md":           "- alle: 1h   titel: Look   aufgabe: Look for new tickets\n",
	"agents/helper/skills/triage/SKILL.md": "---\nname: triage\ndescription: Sort tickets\n---\nSort.\n",
	"agents/helper/agent.yaml": `display_name: Helper
job_title: First level
phone: "42"
responsibilities: Tickets of the first level
look: { plumage: blue }
department: Support
supervisor: lead
independence: decide
max_turns: 40
budget_usd: 25
budget_period: month
warm_sandbox: true
webhook: true
runner_tags: [linux]
services:
  - name: db
    image: postgres:16
    env: {POSTGRES_PASSWORD: test}
stages:
  - name: New
  - name: Doing
  - name: Done
guardrails:
  - rule_type: budget_limit
    params: {usd: 5, period: month}
secrets: [zammad_token, not_there]
library_skills: [greeting]
`,
}

func writeRepo(t *testing.T, files map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	for name, content := range files {
		p := filepath.Join(dir, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

func orgClient(t *testing.T, s *stack, c *apiClient) *orgconfig.Client {
	t.Helper()
	token, _ := createKey(t, c, "config", 0)
	cl, err := orgconfig.NewClient(s.http.URL, token)
	if err != nil {
		t.Fatal(err)
	}
	return cl
}

func planOf(t *testing.T, c *orgconfig.Client, dir string, opt orgconfig.Options) *orgconfig.Plan {
	t.Helper()
	cfg, err := orgconfig.Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	p, err := orgconfig.MakePlan(context.Background(), c, cfg, opt)
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func applyPlan(t *testing.T, p *orgconfig.Plan) {
	t.Helper()
	if err := p.Apply(context.Background(), io.Discard); err != nil {
		t.Fatal(err)
	}
}

func wantNoSteps(t *testing.T, when string, p *orgconfig.Plan) {
	t.Helper()
	for _, s := range p.Steps {
		t.Errorf("%s there is still a change: %s", when, s)
	}
}

func TestOrgConfigBuildsAnOrganisation(t *testing.T) {
	s := newStack(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPut, "/api/v1/secrets/zammad_token", map[string]string{"value": "a-test-value"}, http.StatusOK)
	c := orgClient(t, s, admin)
	dir := writeRepo(t, orgRepo)

	first := planOf(t, c, dir, orgconfig.Options{})
	if agents := admin.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK); len(agents) != 0 {
		t.Fatalf("a plan created %d agents", len(agents))
	}
	if !slices.ContainsFunc(first.Warnings, func(w string) bool { return strings.Contains(w, "not_there") }) {
		t.Errorf("the missing secret is not named: %v", first.Warnings)
	}
	applyPlan(t, first)
	wantNoSteps(t, "after the first apply", planOf(t, c, dir, orgconfig.Options{}))

	list := admin.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)
	bySlug := map[string]map[string]any{}
	for _, a := range list {
		bySlug[a["slug"].(string)] = a
	}
	helper := bySlug["helper"]
	if helper == nil || bySlug["lead"] == nil {
		t.Fatalf("the agents are missing: %v", list)
	}
	if helper["hired_at"] != nil {
		t.Error("the agent was hired; that is a person's decision")
	}
	if helper["supervisor_id"] != bySlug["lead"]["id"] || helper["job_title"] != "First level" ||
		helper["budget_period"] != "month" || helper["warm_sandbox"] != true || helper["independence"] != "decide" {
		t.Errorf("master data did not arrive: %v", helper)
	}
	id := helper["id"].(string)
	stages := admin.expectList(http.MethodGet, "/api/v1/agents/"+id+"/stages", nil, http.StatusOK)
	if len(stages) != 3 || stages[0]["name"] != "New" {
		t.Errorf("the board is not the one described: %v", stages)
	}
	files := admin.expect(http.MethodGet, "/api/v1/agents/"+id+"/config", nil, http.StatusOK)["files"].(map[string]any)
	if _, ok := files["README.md"]; ok {
		t.Error("the README became a part of the agent")
	}
	for _, r := range admin.expectList(http.MethodGet, "/api/v1/guardrails", nil, http.StatusOK) {
		if r["pattern"] == "jira" && r["enabled"] != false {
			t.Error("a guard rail that is off arrived switched on")
		}
	}

	// The webhook's address must survive further applies: a new token would
	// silently cut off whoever calls it.
	hook := admin.expect(http.MethodGet, "/api/v1/agents/"+id+"/webhook", nil, http.StatusOK)
	if hook["enabled"] != true {
		t.Error("the webhook is off")
	}

	// A changed file changes that file and leaves the accesses alone, also
	// when the directory does not carry ACCESS.md.
	repo := map[string]string{}
	for k, v := range orgRepo {
		repo[k] = v
	}
	delete(repo, "agents/helper/ACCESS.md")
	repo["agents/helper/SOUL.md"] = "# Helper\n\nYou answer questions briefly.\n"
	repo["agents/helper/agent.yaml"] = strings.Replace(repo["agents/helper/agent.yaml"], "max_turns: 40", "max_turns: 60", 1)
	dir2 := writeRepo(t, repo)
	second := planOf(t, c, dir2, orgconfig.Options{})
	if len(second.Steps) != 2 {
		t.Errorf("expected two changes, got %v", second.Steps)
	}
	applyPlan(t, second)
	wantNoSteps(t, "after the second apply", planOf(t, c, dir2, orgconfig.Options{}))
	files = admin.expect(http.MethodGet, "/api/v1/agents/"+id+"/config", nil, http.StatusOK)["files"].(map[string]any)
	if !strings.Contains(files["ACCESS.md"].(string), "system: zammad") {
		t.Error("a change of SOUL.md took the agent's access away")
	}
	if after := admin.expect(http.MethodGet, "/api/v1/agents/"+id+"/webhook", nil, http.StatusOK); after["token"] != hook["token"] {
		t.Error("the webhook got a new token")
	}
}

// What the directory no longer names is reported and stays; -prune removes
// it, and never a whole agent.
func TestOrgConfigRemovesOnlyWhenAsked(t *testing.T) {
	s := newStack(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	c := orgClient(t, s, admin)
	applyPlan(t, planOf(t, c, writeRepo(t, orgRepo), orgconfig.Options{}))

	smaller := writeRepo(t, map[string]string{
		"covey.yaml":               "kind: covey.org-config\nversion: 1\nguardrails: []\n",
		"agents/helper/agent.yaml": "display_name: Helper\nguardrails: []\nlibrary_skills: []\n",
	})
	kept := planOf(t, c, smaller, orgconfig.Options{})
	wantNoSteps(t, "without prune", kept)
	for _, want := range []string{"require_approval", "greeting", "SOUL.md", "agent lead"} {
		if !slices.ContainsFunc(kept.Kept, func(k string) bool { return strings.Contains(k, want) }) {
			t.Errorf("%q stays and is not named: %v", want, kept.Kept)
		}
	}

	pruned := planOf(t, c, smaller, orgconfig.Options{Prune: true})
	applyPlan(t, pruned)
	wantNoSteps(t, "after prune", planOf(t, c, smaller, orgconfig.Options{Prune: true}))
	if left := admin.expectList(http.MethodGet, "/api/v1/guardrails", nil, http.StatusOK); len(left) != 0 {
		t.Errorf("guard rails are left: %v", left)
	}
	// Sections the directory does not mention: untouched, prune or not.
	if n := len(admin.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)); n != 2 {
		t.Errorf("%d agents are left of two", n)
	}
	if n := len(admin.expectList(http.MethodGet, "/api/v1/departments", nil, http.StatusOK)); n != 2 {
		t.Errorf("%d departments are left of two", n)
	}
}

// The export is the way in for an organisation that already exists, so it has
// to say the same as the instance, and it has to build a second one.
func TestOrgConfigExportLeadsBack(t *testing.T) {
	s := newStack(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPut, "/api/v1/secrets/zammad_token", map[string]string{"value": "a-test-value"}, http.StatusOK)
	c := orgClient(t, s, admin)
	applyPlan(t, planOf(t, c, writeRepo(t, orgRepo), orgconfig.Options{}))

	out := filepath.Join(t.TempDir(), "export")
	if notes, err := orgconfig.Export(context.Background(), c, out, false); err != nil || len(notes) > 0 {
		t.Fatalf("export: %v, left out: %v", err, notes)
	}
	p := planOf(t, c, out, orgconfig.Options{Prune: true})
	wantNoSteps(t, "for the export of the same instance", p)
	if len(p.Kept) > 0 {
		t.Errorf("the export lacks %v", p.Kept)
	}
	err := filepath.WalkDir(out, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		raw, err := os.ReadFile(path)
		if strings.Contains(string(raw), "a-test-value") {
			t.Errorf("%s carries a secret's value", path)
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := orgconfig.Export(context.Background(), c, out, false); err == nil {
		t.Error("a second export overwrote the directory without being asked to")
	}

	other := newStack(t)
	c2 := orgClient(t, other, login(t, other, "admin@test.local", "admin-passwort"))
	p = planOf(t, c2, out, orgconfig.Options{})
	// What carries a credential does not travel: it is named, and the rest is
	// built all the same.
	for _, want := range []string{"zammad_token", "seat"} {
		if !slices.ContainsFunc(p.Warnings, func(w string) bool { return strings.Contains(w, want) }) {
			t.Errorf("the missing %s is not named: %v", want, p.Warnings)
		}
	}
	applyPlan(t, p)
	wantNoSteps(t, "on the second instance", planOf(t, c2, out, orgconfig.Options{}))
}

// The key carries the rights of its seat, and no more.
func TestOrgConfigHasTheRightsOfTheKey(t *testing.T) {
	s := newStack(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPost, "/api/v1/users", map[string]string{
		"email": "owner@test.local", "display_name": "Owner", "role": "agent_owner", "password": "owner-passwort",
	}, http.StatusCreated)
	c := orgClient(t, s, login(t, s, "owner@test.local", "owner-passwort"))

	p := planOf(t, c, writeRepo(t, orgRepo), orgconfig.Options{})
	if err := p.Apply(context.Background(), io.Discard); err == nil || !strings.Contains(err.Error(), "403") {
		t.Fatalf("an agent_owner set guard rails: %v", err)
	}
	if left := admin.expectList(http.MethodGet, "/api/v1/guardrails", nil, http.StatusOK); len(left) != 0 {
		t.Errorf("guard rails were created: %v", left)
	}
}

// References that lead nowhere are found before the first change.
func TestOrgConfigChecksReferencesFirst(t *testing.T) {
	s := newStack(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	c := orgClient(t, s, admin)
	cfg, err := orgconfig.Load(writeRepo(t, map[string]string{
		"covey.yaml":            "kind: covey.org-config\nversion: 1\ntargets: [no-such-system]\n",
		"agents/ada/agent.yaml": "display_name: Ada\ndepartment: Nowhere\nsupervisor: nobody\nlibrary_skills: [nothing]\n",
		"agents/ada/EGRESS.md":  "templates: no-template\n",
	}))
	if err != nil {
		t.Fatal(err)
	}
	_, err = orgconfig.MakePlan(context.Background(), c, cfg, orgconfig.Options{})
	for _, want := range []string{"no-such-system", "Nowhere", "nobody", "nothing", "no-template"} {
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%q is not named: %v", want, err)
		}
	}
}

// The example is what a company starts from: it has to build on a fresh
// instance without an error or a warning about something missing.
func TestOrgConfigBuildsTheExample(t *testing.T) {
	s := newStack(t)
	c := orgClient(t, s, login(t, s, "admin@test.local", "admin-passwort"))
	const dir = "../../examples/organisation"
	first := planOf(t, c, dir, orgconfig.Options{Prune: true})
	if len(first.Warnings) > 0 {
		t.Errorf("the example asks for what a fresh instance lacks: %v", first.Warnings)
	}
	applyPlan(t, first)
	wantNoSteps(t, "after applying the example", planOf(t, c, dir, orgconfig.Options{Prune: true}))
}
