package orgconfig

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
)

const minimalOrg = "kind: covey.org-config\nversion: 1\n"

func tree(files map[string]string) fstest.MapFS {
	out := fstest.MapFS{}
	for name, content := range files {
		out[name] = &fstest.MapFile{Data: []byte(content)}
	}
	return out
}

func TestLoadReadsADirectory(t *testing.T) {
	c, err := loadFS(tree(map[string]string{
		"covey.yaml":                          minimalOrg + "guardrails: []\negress:\n  hosts: [{pattern: API.Example.org}]\n",
		"README.md":                           "about this repository",
		".github/workflows/ci.yaml":           "on: push",
		"agents/ada/agent.yaml":               "display_name: Ada\nmax_turns: 0\n",
		"agents/ada/SOUL.md":                  "# Ada\r\nline\r\n",
		"agents/ada/README.md":                "for people",
		"agents/ada/skills/lookup/SKILL.md":   "---\nname: lookup\ndescription: Look things up\n---\n\nBody\n",
		"agents/ada/skills/lookup/scripts/x":  "#!/bin/sh\n",
		"skills/greeting/SKILL.md":            "---\nname: greeting\ndescription: Say hello\n---\nHello\n",
		"skills/greeting/references/notes.md": "notes",
	}))
	if err != nil {
		t.Fatal(err)
	}
	// "guardrails: []" says there are none; leaving the key out says nothing.
	if c.Org.Guardrails == nil {
		t.Error("an empty list was read as a missing one")
	}
	if c.Org.Departments != nil {
		t.Error("a missing list was read as an empty one")
	}
	if got := c.Org.Egress.Hosts[0].Pattern; got != "api.example.org" {
		t.Errorf("host pattern %q is not in the instance's spelling", got)
	}
	a := c.Agents[0]
	if a.MaxTurns == nil || *a.MaxTurns != 0 || a.BudgetUSD != nil {
		t.Errorf("max_turns %v, budget_usd %v: zero and missing got mixed up", a.MaxTurns, a.BudgetUSD)
	}
	if len(a.Files) != 1 || a.Files["SOUL.md"] != "# Ada\nline\n" {
		t.Errorf("files: %q", a.Files)
	}
	if len(a.Skills) != 1 || a.Skills[0].Name != "lookup" || len(a.Skills[0].Files) != 2 {
		t.Errorf("agent skills: %+v", a.Skills)
	}
	if len(c.Skills) != 1 || c.Skills[0].Name != "greeting" {
		t.Errorf("library skills: %+v", c.Skills)
	}
}

func TestLoadRefusesWhatCannotWork(t *testing.T) {
	agent := func(yaml string) map[string]string {
		return map[string]string{"covey.yaml": minimalOrg, "agents/ada/agent.yaml": "display_name: Ada\n" + yaml}
	}
	with := func(files map[string]string, name, content string) map[string]string {
		files[name] = content
		return files
	}
	for name, tc := range map[string]struct {
		files map[string]string
		want  string
	}{
		"no covey.yaml":         {map[string]string{"agents/ada/agent.yaml": "display_name: Ada"}, "covey.yaml"},
		"other kind":            {map[string]string{"covey.yaml": "kind: something\nversion: 1\n"}, "expected kind"},
		"misspelt key":          {agent("budget_us: 5\n"), "budget_us"},
		"managed_by no address": {map[string]string{"covey.yaml": minimalOrg + "managed_by: javascript:alert(1)\n"}, "not the web address"},
		"managed_by credential": {map[string]string{"covey.yaml": minimalOrg + "managed_by: https://u:p@git.example.org/x\n"}, "carries a credential"},
		"no display name":       {map[string]string{"covey.yaml": minimalOrg, "agents/ada/agent.yaml": "job_title: X\n"}, "display_name is missing"},
		"no agent.yaml":         {map[string]string{"covey.yaml": minimalOrg, "agents/ada/SOUL.md": "x"}, "agents/ada/agent.yaml"},
		"folder is no slug":     {map[string]string{"covey.yaml": minimalOrg, "agents/Ada B/agent.yaml": "display_name: Ada"}, "slug"},
		"two documents":         {map[string]string{"covey.yaml": minimalOrg + "---\nkind: x\n"}, "one YAML document"},
		"unknown guard rail":    {agent("guardrails: [{rule_type: deny_everything, pattern: '*'}]\n"), "unknown rule_type"},
		"guard rail twice":      {agent("guardrails: [{rule_type: deny_system, pattern: a}, {rule_type: deny_system, pattern: a}]\n"), "twice"},
		"budget period":         {agent("budget_period: week\n"), "budget_period"},
		"own supervisor":        {agent("supervisor: ada\n"), "its own supervisor"},
		"host with a path":      {map[string]string{"covey.yaml": minimalOrg + "egress: {hosts: [{pattern: example.org/x}]}\n"}, "host only"},
		"broken heartbeat":      {with(agent(""), "agents/ada/HEARTBEAT.md", "- alle: nonsense   titel: x   aufgabe: y\n"), "HEARTBEAT.md"},
		"retired file":          {with(agent(""), "agents/ada/TOOLS.md", "x"), "ACCESS.md"},
		"skill in a wrong dir":  {with(agent(""), "skills/a/SKILL.md", "---\nname: b\ndescription: c\n---\nx"), "does not match directory"},
		"workflow does not run": {with(agent(""), "workflows/x.yaml", "workflow: X\nmode: steer\n"), "workflows/x.yaml"},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := loadFS(tree(tc.files))
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Errorf("got %v, expected something about %q", err, tc.want)
			}
		})
	}
}

// All problems in one run: a pull request should not need one CI round per
// mistake.
func TestLoadNamesEveryProblem(t *testing.T) {
	_, err := loadFS(tree(map[string]string{
		"covey.yaml":            minimalOrg + "targets: [a, a]\n",
		"agents/ada/agent.yaml": "display_name: ''\n",
		"agents/bob/agent.yaml": "display_name: Bob\nmax_turns: -1\n",
	}))
	for _, want := range []string{`target "a"`, "agents/ada", "agents/bob"} {
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%q is missing in: %v", want, err)
		}
	}
}

// A repository is foreign input. A link out of it would carry a file of the
// machine that runs the command into an agent's prompt.
func TestLoadDoesNotFollowALinkOutOfTheDirectory(t *testing.T) {
	base := t.TempDir()
	dir := filepath.Join(base, "repo")
	if err := os.MkdirAll(filepath.Join(dir, "agents", "ada"), 0o755); err != nil {
		t.Fatal(err)
	}
	for name, content := range map[string]string{
		filepath.Join(base, "private.txt"):          "a private key",
		filepath.Join(dir, "covey.yaml"):            minimalOrg,
		filepath.Join(dir, "agents/ada/agent.yaml"): "display_name: Ada\n",
	} {
		if err := os.WriteFile(name, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(filepath.Join(base, "private.txt"), filepath.Join(dir, "agents", "ada", "SOUL.md")); err != nil {
		t.Skipf("no symbolic links here: %v", err)
	}
	if _, err := Load(dir); err == nil || !strings.Contains(err.Error(), "SOUL.md") {
		t.Fatalf("the link was followed: %v", err)
	}
}

func TestSameFileComparesGrantsNotText(t *testing.T) {
	for name, tc := range map[string]struct {
		file, a, b string
		same       bool
	}{
		"rendered access":   {"ACCESS.md", "# note\n- system: b tools: alle\n- system: a scope: write,read\n", "- system: a   scope: read, write   tools: alle\n- system: b\n", true},
		"narrower tools":    {"ACCESS.md", "- system: a tools: x\n", "- system: a\n", false},
		"another scope":     {"ACCESS.md", "- system: a scope: read\n", "- system: a scope: read,write\n", false},
		"rendered egress":   {"EGRESS.md", "templates: keine\n- host: B.example.org\n- host: a.example.org\n", "- host: a.example.org\n- host: b.example.org\n", true},
		"another host":      {"EGRESS.md", "- host: a.example.org\n", "templates: keine\n", false},
		"line ends":         {"SOUL.md", "a\r\nb", "a\nb", true},
		"prose is verbatim": {"SOUL.md", "a", "a ", false},
	} {
		if got := sameFile(tc.file, tc.a, tc.b); got != tc.same {
			t.Errorf("%s: same = %v", name, got)
		}
	}
}

// Numbers and key order differ between YAML and what the API answers; the rule
// is the same one.
func TestGuardrailKeyIgnoresSpelling(t *testing.T) {
	g := Guardrail{RuleType: "budget_limit", Params: map[string]any{"b": 5, "a": 2.5}}
	if g.key() != railKey("budget_limit", "*", []byte(`{"a":2.5, "b":5.0}`)) {
		t.Error("the same rule has two keys")
	}
	if (Guardrail{RuleType: "deny_system", Pattern: "x"}).key() != railKey("deny_system", "x", nil) {
		t.Error("no params and empty params differ")
	}
}

// The example in the repository is what people copy first.
func TestTheExampleLoads(t *testing.T) {
	c, err := Load("../../examples/organisation")
	if err != nil {
		t.Fatal(err)
	}
	if len(c.Agents) != 3 || len(c.Skills) != 1 || len(c.Workflows) != 1 {
		t.Errorf("the example holds %d agents, %d skills and %d workflows", len(c.Agents), len(c.Skills), len(c.Workflows))
	}
}
