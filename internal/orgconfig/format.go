// Package orgconfig builds an organisation from a directory: agents as code
// (#915). A directory holds one covey.yaml, a folder per agent, the library
// skills and the workflows; Load reads it, Plan compares it with a running
// instance, Apply carries the difference out and Export writes the directory
// from an instance.
//
// The package is an API client and nothing else. It has no database access, so
// every change passes the same roles, checks and audit log as a change in the
// interface.
//
// One rule runs through all of it: what the directory does not mention is not
// touched. That is why nearly every field is a pointer or a slice that may be
// nil — "not mentioned" and "empty" are two different statements.
package orgconfig

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"regexp"
	"sort"
	"strings"

	"github.com/google/uuid"
	"gopkg.in/yaml.v3"

	"covey/internal/agents"
	"covey/internal/configsource"
	"covey/internal/egress"
	"covey/internal/guardrails"
	"covey/internal/sandbox"
	"covey/internal/skills"
	"covey/internal/workflow"
)

const (
	// Kind and Version stand at the top of covey.yaml.
	Kind    = "covey.org-config"
	Version = 1

	orgFile   = "covey.yaml"
	agentFile = "agent.yaml"

	// maxFileBytes bounds one configuration file. The API takes 4 MiB for all
	// files of an agent together; a single Markdown file near that is a mistake.
	maxFileBytes = 1 << 20
)

// Config is a directory, read and checked.
type Config struct {
	Org       Org
	Agents    []Agent
	Skills    []skills.Spec
	Workflows map[string]string // slug → source
}

// Org is covey.yaml.
type Org struct {
	Kind    string `yaml:"kind"`
	Version int    `yaml:"version"`
	// ManagedBy is the web address of the repository this directory lives in.
	// An apply then closes the instance's configuration to everybody except
	// the key it runs with; an empty value opens it again.
	ManagedBy   *string      `yaml:"managed_by,omitempty"`
	Description *string      `yaml:"description,omitempty"`
	Targets     []string     `yaml:"targets,omitempty"`
	Departments []Department `yaml:"departments,omitempty"`
	Egress      Egress       `yaml:"egress,omitempty"`
	Guardrails  []Guardrail  `yaml:"guardrails,omitempty"`
	// ServiceImages are the images that may run beside a sandbox (spec/16).
	ServiceImages []Host `yaml:"service_images,omitempty"`
}

type Department struct {
	Name        string  `yaml:"name"`
	Description string  `yaml:"description,omitempty"`
	Color       *string `yaml:"color,omitempty"`
	// Leads are agent slugs or, with an @, the e-mail addresses of people.
	Leads []string `yaml:"leads,omitempty"`
}

type Egress struct {
	Hosts     []Host           `yaml:"hosts,omitempty"`
	Templates []EgressTemplate `yaml:"templates,omitempty"`
}

// Host is one line of an allowlist: a pattern and why it is there.
type Host struct {
	Pattern string `yaml:"pattern"`
	Note    string `yaml:"note,omitempty"`
}

type EgressTemplate struct {
	Name        string `yaml:"name"`
	Description string `yaml:"description,omitempty"`
	Hosts       []Host `yaml:"hosts"`
}

type Guardrail struct {
	RuleType string         `yaml:"rule_type"`
	Pattern  string         `yaml:"pattern,omitempty"`
	Params   map[string]any `yaml:"params,omitempty"`
	// Enabled: left out means on. A guard rail that is off has to say so.
	Enabled *bool `yaml:"enabled,omitempty"`
}

func (g Guardrail) enabled() bool { return g.Enabled == nil || *g.Enabled }

func (g Guardrail) paramsJSON() json.RawMessage {
	if len(g.Params) == 0 {
		return json.RawMessage(`{}`)
	}
	raw, _ := json.Marshal(g.Params)
	return raw
}

// key identifies a rule. Rules carry no name, so what a rule says is what it is.
func (g Guardrail) key() string { return railKey(g.RuleType, g.Pattern, g.paramsJSON()) }

func (g Guardrail) label() string {
	s := strings.TrimSpace(g.RuleType + " " + g.Pattern)
	if len(g.Params) > 0 {
		s += " " + string(g.paramsJSON())
	}
	return s
}

func railKey(ruleType, pattern string, params json.RawMessage) string {
	if ruleType == guardrails.RuleBudgetLimit && pattern == "" {
		pattern = "*" // what the API makes of it
	}
	return ruleType + "\x00" + strings.TrimSpace(pattern) + "\x00" + canonicalJSON(params)
}

// canonicalJSON puts keys and numbers into one spelling, so that a value read
// from YAML compares with the same value read from the API.
func canonicalJSON(raw json.RawMessage) string {
	var v any
	if json.Unmarshal(raw, &v) != nil || v == nil {
		return "{}"
	}
	out, _ := json.Marshal(v)
	return string(out)
}

// Look is agents.Look with the names a file uses.
type Look struct {
	Plumage string `yaml:"plumage,omitempty"`
	Build   string `yaml:"build,omitempty"`
	Facing  string `yaml:"facing,omitempty"`
}

// AgentSpec is agent.yaml. The names are those of the agent bundle.
type AgentSpec struct {
	DisplayName string  `yaml:"display_name"`
	JobTitle    *string `yaml:"job_title,omitempty"`
	Phone       *string `yaml:"phone,omitempty"`
	// Responsibilities is what the profile says the agent answers for.
	Responsibilities *string `yaml:"responsibilities,omitempty"`
	// Look is the agent's bird; a part left out comes from the slug.
	Look       *Look   `yaml:"look,omitempty"`
	Department *string `yaml:"department,omitempty"`
	// Supervisor is an agent slug or, with an @, a person's e-mail address.
	Supervisor *string `yaml:"supervisor,omitempty"`

	Runtime *string `yaml:"runtime,omitempty"`
	// Seat is the display name of the runtime instance the agent works on.
	Seat         *string   `yaml:"seat,omitempty"`
	Model        *string   `yaml:"model,omitempty"`
	Effort       *string   `yaml:"effort,omitempty"`
	Independence *string   `yaml:"independence,omitempty"`
	MaxTurns     *int      `yaml:"max_turns,omitempty"`
	BudgetUSD    *float64  `yaml:"budget_usd,omitempty"`
	BudgetPeriod *string   `yaml:"budget_period,omitempty"`
	WarmSandbox  *bool     `yaml:"warm_sandbox,omitempty"`
	SandboxImage *string   `yaml:"sandbox_image,omitempty"`
	RunnerTags   []string  `yaml:"runner_tags,omitempty"`
	Services     []Service `yaml:"services,omitempty"`
	Webhook      *bool     `yaml:"webhook,omitempty"`

	Stages     []Stage     `yaml:"stages,omitempty"`
	Guardrails []Guardrail `yaml:"guardrails,omitempty"`
	// Secrets are names of organisation secrets. Never values.
	Secrets       []string `yaml:"secrets,omitempty"`
	LibrarySkills []string `yaml:"library_skills,omitempty"`
}

type Service struct {
	Name  string            `yaml:"name" json:"name"`
	Image string            `yaml:"image" json:"image"`
	Env   map[string]string `yaml:"env,omitempty" json:"env,omitempty"`
}

type Stage struct {
	Name  string `yaml:"name" json:"name"`
	Color string `yaml:"color,omitempty" json:"color,omitempty"`
}

// Agent is one folder below agents/.
type Agent struct {
	Slug string
	AgentSpec
	Files map[string]string // SOUL.md, ACCESS.md …
	// Skills is nil when the folder has no skills/ directory.
	Skills []skills.Spec
}

// slugRe is the registry's rule for a slug.
var slugRe = regexp.MustCompile(`^[a-z0-9]+(?:-[a-z0-9]+)*$`)

// problems collects everything that is wrong, so that one run names it all.
type problems []error

func (p *problems) add(where, format string, args ...any) {
	*p = append(*p, fmt.Errorf("%s: %w", where, fmt.Errorf(format, args...)))
}

// Load reads and checks a directory. It needs no instance: whatever can be
// wrong with the files alone is reported here, all of it at once.
//
// The directory is opened as an os.Root. A repository is somebody's input, and
// a symbolic link in it must not carry a file of the machine that runs the
// command into an agent's configuration.
func Load(dir string) (*Config, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	return loadFS(root.FS())
}

func loadFS(fsys fs.FS) (*Config, error) {
	var ps problems
	c := &Config{Workflows: map[string]string{}}

	raw, err := readFile(fsys, orgFile)
	if err != nil {
		return nil, fmt.Errorf("%s: %w — it marks the directory as an organisation's configuration", orgFile, err)
	}
	if err := decodeStrict(raw, &c.Org); err != nil {
		return nil, fmt.Errorf("%s: %w", orgFile, err)
	}
	if c.Org.Kind != Kind || c.Org.Version != Version {
		return nil, fmt.Errorf("%s: expected kind: %s and version: %d", orgFile, Kind, Version)
	}
	c.Org.check(&ps)

	dirs, err := subdirs(fsys, "agents")
	if err != nil {
		return nil, err
	}
	for _, slug := range dirs {
		c.Agents = append(c.Agents, loadAgent(fsys, slug, &ps))
	}
	c.Skills = loadSkills(fsys, "skills", &ps)
	loadWorkflows(fsys, c.Workflows, &ps)

	return c, errors.Join(ps...)
}

func (o *Org) check(ps *problems) {
	if o.ManagedBy != nil && *o.ManagedBy != "" {
		repository, err := configsource.Validate(*o.ManagedBy)
		if err != nil {
			ps.add(orgFile, "managed_by: %w", err)
		}
		o.ManagedBy = &repository
	}
	unique(ps, orgFile, "target", o.Targets)
	var names []string
	for _, d := range o.Departments {
		names = append(names, d.Name)
		unique(ps, orgFile, "lead of "+d.Name, d.Leads)
	}
	unique(ps, orgFile, "department", names)
	checkHosts(ps, orgFile, o.Egress.Hosts)
	names = nil
	for _, t := range o.Egress.Templates {
		names = append(names, t.Name)
		checkHosts(ps, orgFile+": egress template "+t.Name, t.Hosts)
	}
	unique(ps, orgFile, "egress template", names)
	checkRails(ps, orgFile, o.Guardrails, false)
	names = nil
	for i, img := range o.ServiceImages {
		pattern, err := sandbox.ValidateImagePattern(img.Pattern)
		if err != nil {
			ps.add(orgFile, "service image: %w", err)
			continue
		}
		o.ServiceImages[i] = Host{Pattern: pattern, Note: strings.TrimSpace(img.Note)}
		names = append(names, pattern)
	}
	unique(ps, orgFile, "service image", names)
}

// checkHosts also puts every pattern into the spelling the instance stores.
func checkHosts(ps *problems, where string, hosts []Host) {
	var seen []string
	for i := range hosts {
		p, err := egress.NormalizePattern(hosts[i].Pattern)
		if err != nil {
			ps.add(where, "host %q: %w", hosts[i].Pattern, err)
			continue
		}
		hosts[i].Pattern, hosts[i].Note = p, strings.TrimSpace(hosts[i].Note)
		seen = append(seen, p)
	}
	unique(ps, where, "host", seen)
}

func checkRails(ps *problems, where string, rails []Guardrail, ofAgent bool) {
	seen := map[string]bool{}
	for _, g := range rails {
		probe := guardrails.Rule{ScopeLevel: "global", RuleType: g.RuleType, Pattern: g.Pattern, Params: g.paramsJSON()}
		if ofAgent {
			id := uuid.New()
			probe.ScopeLevel, probe.AgentID = "agent", &id
		}
		if err := guardrails.Validate(probe); err != nil {
			ps.add(where, "guard rail %s: %w", g.label(), err)
		}
		if seen[g.key()] {
			ps.add(where, "guard rail %s stands there twice", g.label())
		}
		seen[g.key()] = true
	}
}

func unique(ps *problems, where, what string, names []string) {
	seen := map[string]bool{}
	for _, n := range names {
		switch {
		case strings.TrimSpace(n) == "":
			ps.add(where, "%s without a name", what)
		case seen[n]:
			ps.add(where, "%s %q stands there twice", what, n)
		}
		seen[n] = true
	}
}

func loadAgent(fsys fs.FS, slug string, ps *problems) Agent {
	dir := path.Join("agents", slug)
	where := path.Join(dir, agentFile)
	a := Agent{Slug: slug, Files: map[string]string{}}
	if !slugRe.MatchString(slug) {
		ps.add(dir, "a folder name is the agent's slug: lower-case letters, digits and single dashes")
	}
	raw, err := readFile(fsys, where)
	if err != nil {
		ps.add(where, "%w", err)
		return a
	}
	if err := decodeStrict(raw, &a.AgentSpec); err != nil {
		ps.add(where, "%w", err)
		return a
	}

	entries, err := fs.ReadDir(fsys, dir)
	if err != nil {
		ps.add(dir, "%w", err)
		return a
	}
	for _, e := range entries {
		name := e.Name()
		// A README explains the folder to people; every other Markdown file
		// becomes part of the agent.
		if e.IsDir() || !strings.HasSuffix(name, ".md") || strings.EqualFold(name, "README.md") {
			continue
		}
		raw, err := readFile(fsys, path.Join(dir, name))
		if err != nil {
			ps.add(path.Join(dir, name), "%w", err)
			continue
		}
		a.Files[name] = normalize(string(raw))
	}
	a.Skills = loadSkills(fsys, path.Join(dir, "skills"), ps)
	a.check(dir, ps)
	return a
}

func (a *Agent) check(dir string, ps *problems) {
	where := path.Join(dir, agentFile)
	if strings.TrimSpace(a.DisplayName) == "" {
		ps.add(where, "display_name is missing")
	}
	if a.MaxTurns != nil && *a.MaxTurns < 0 {
		ps.add(where, "max_turns must not be negative")
	}
	if a.BudgetUSD != nil && *a.BudgetUSD < 0 {
		ps.add(where, "budget_usd must not be negative")
	}
	if a.Look != nil {
		if err := agents.Look(*a.Look).Check(); err != nil {
			ps.add(path.Join(dir, "agent.yaml"), "%w", err)
		}
	}
	if a.BudgetPeriod != nil {
		p, ok := guardrails.NormalizeBudgetPeriod(strings.TrimSpace(*a.BudgetPeriod))
		if !ok {
			ps.add(where, "budget_period must be %q or %q", guardrails.BudgetLifetime, guardrails.BudgetMonth)
		}
		a.BudgetPeriod = &p
	}
	if a.Supervisor != nil && *a.Supervisor == a.Slug {
		ps.add(where, "an agent cannot be its own supervisor")
	}
	if _, err := sandbox.ValidateServices(a.sandboxServices()); err != nil {
		ps.add(where, "%w", err)
	}
	unique(ps, where, "secret", a.Secrets)
	unique(ps, where, "library skill", a.LibrarySkills)
	var names []string
	for _, st := range a.Stages {
		names = append(names, st.Name)
	}
	unique(ps, where, "board column", names)
	checkRails(ps, where, a.Guardrails, true)

	if _, ok := a.Files["TOOLS.md"]; ok {
		ps.add(path.Join(dir, "TOOLS.md"), "has been merged into ACCESS.md (tools: attribute per system)")
	}
	if _, err := agents.ParseHeartbeat(a.Files["HEARTBEAT.md"]); err != nil {
		ps.add(path.Join(dir, "HEARTBEAT.md"), "%w", err)
	}
	if _, err := agents.ParseKPIs(a.Files["KPIS.md"]); err != nil {
		ps.add(path.Join(dir, "KPIS.md"), "%w", err)
	}
	for _, h := range egress.ParseFile(a.Files["EGRESS.md"]).Hosts {
		if _, err := egress.NormalizePattern(h.Pattern); err != nil {
			ps.add(path.Join(dir, "EGRESS.md"), "host %q: %w", h.Pattern, err)
		}
	}
}

func (a *Agent) sandboxServices() []sandbox.Service {
	out := make([]sandbox.Service, 0, len(a.Services))
	for _, s := range a.Services {
		out = append(out, sandbox.Service{Name: s.Name, Image: s.Image, Env: s.Env})
	}
	return out
}

// loadSkills reads the skills below dir. nil means there is no such directory.
func loadSkills(fsys fs.FS, dir string, ps *problems) []skills.Spec {
	if entries, err := fs.ReadDir(fsys, dir); errors.Is(err, fs.ErrNotExist) || (err == nil && len(entries) == 0) {
		return nil
	} else if err != nil {
		ps.add(dir, "%w", err)
		return nil
	}
	sub, err := fs.Sub(fsys, dir)
	if err != nil {
		ps.add(dir, "%w", err)
		return nil
	}
	found, err := skills.FromFS(sub)
	if err != nil {
		ps.add(dir, "%w", err)
		return nil
	}
	out := make([]skills.Spec, 0, len(found))
	for _, c := range found {
		for _, p := range c.Problems {
			ps.add(path.Join(dir, c.Dir), "%s", p)
		}
		for i, f := range c.Spec.Files {
			if !f.Binary() {
				c.Spec.Files[i].Content = normalize(f.Content)
			}
		}
		out = append(out, c.Spec)
	}
	var names []string
	for _, s := range out {
		names = append(names, s.Name)
	}
	unique(ps, dir, "skill", names)
	return out
}

func loadWorkflows(fsys fs.FS, into map[string]string, ps *problems) {
	entries, err := fs.ReadDir(fsys, "workflows")
	if errors.Is(err, fs.ErrNotExist) {
		return
	}
	if err != nil {
		ps.add("workflows", "%w", err)
		return
	}
	for _, e := range entries {
		slug, ok := strings.CutSuffix(e.Name(), ".yaml")
		if e.IsDir() || !ok {
			continue
		}
		where := path.Join("workflows", e.Name())
		raw, err := readFile(fsys, where)
		if err != nil {
			ps.add(where, "%w", err)
			continue
		}
		if !slugRe.MatchString(slug) {
			ps.add(where, "a file name is the workflow's slug: lower-case letters, digits and single dashes")
		}
		def, err := workflow.Parse(raw)
		if err != nil {
			ps.add(where, "%w", err)
			continue
		}
		for _, p := range workflow.Check(def) {
			ps.add(where, "%s %s", p.Step, p.Text)
		}
		into[slug] = normalize(string(raw))
	}
}

// subdirs lists the folders of dir, sorted; a missing dir has none.
func subdirs(fsys fs.FS, dir string) ([]string, error) {
	entries, err := fs.ReadDir(fsys, dir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var out []string
	for _, e := range entries {
		if e.IsDir() && !strings.HasPrefix(e.Name(), ".") {
			out = append(out, e.Name())
		}
	}
	sort.Strings(out)
	return out, nil
}

func readFile(fsys fs.FS, name string) ([]byte, error) {
	f, err := fsys.Open(name)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	raw, err := io.ReadAll(io.LimitReader(f, maxFileBytes+1))
	if err != nil {
		return nil, err
	}
	if len(raw) > maxFileBytes {
		return nil, fmt.Errorf("larger than %d bytes", maxFileBytes)
	}
	return raw, nil
}

// decodeStrict refuses keys the format does not know: a misspelt budget_usd
// would otherwise be an agent without a budget that nobody hears about.
func decodeStrict(raw []byte, v any) error {
	dec := yaml.NewDecoder(bytes.NewReader(raw))
	dec.KnownFields(true)
	if err := dec.Decode(v); err != nil {
		if errors.Is(err, io.EOF) {
			return errors.New("the file is empty")
		}
		return err
	}
	if err := dec.Decode(new(any)); !errors.Is(err, io.EOF) {
		return errors.New("one YAML document per file")
	}
	return nil
}

// normalize gives text one line ending: a checkout on Windows must not differ
// from the instance in every line of every file.
func normalize(s string) string { return strings.ReplaceAll(s, "\r\n", "\n") }
