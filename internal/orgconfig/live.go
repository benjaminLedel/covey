package orgconfig

import (
	"context"
	"encoding/json"
	"net/http"
	"slices"
	"sort"
	"strings"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/egress"
	"covey/internal/guardrails"
	"covey/internal/skills"
)

// live is what the instance says about the organisation, read once per plan.
type live struct {
	source struct {
		Managed    bool   `json:"managed"`
		Repository string `json:"repository"`
		Mine       bool   `json:"mine"`
	}
	description string
	humans      map[string]uuid.UUID // e-mail, lower case
	targets     map[string]bool      // name → enabled
	hosts       []egress.Host
	// images has the shape of an egress host: id, pattern, note.
	images      []egress.Host
	templates   map[string]egress.Template
	rails       []guardrails.Rule
	departments map[string]department
	seats       []seat
	library     map[string]skills.Skill
	workflows   []string
	agents      map[string]agents.Agent
	// secrets is nil when the key's role may not read their names.
	secrets map[string][]string // name → ids of the agents it is assigned to
}

type department struct {
	ID          uuid.UUID `json:"id"`
	Name        string    `json:"name"`
	Description string    `json:"description"`
	Color       string    `json:"color"`
	Leads       []struct {
		Kind string    `json:"kind"`
		ID   uuid.UUID `json:"id"`
	} `json:"leads"`
}

type seat struct {
	ID          uuid.UUID `json:"id"`
	Engine      string    `json:"engine"`
	DisplayName string    `json:"display_name"`
}

func readLive(ctx context.Context, c *Client) (*live, error) {
	l := &live{
		humans: map[string]uuid.UUID{}, targets: map[string]bool{}, templates: map[string]egress.Template{},
		departments: map[string]department{}, library: map[string]skills.Skill{}, agents: map[string]agents.Agent{},
	}
	var org struct {
		Description string `json:"description"`
	}
	var chart struct {
		Humans []struct {
			ID    uuid.UUID `json:"id"`
			Email string    `json:"email"`
		} `json:"humans"`
		Departments []department `json:"departments"`
	}
	var targets []struct {
		Name    string `json:"name"`
		Enabled bool   `json:"enabled"`
	}
	var base struct {
		Defaults []egress.Host `json:"defaults"`
	}
	var templates []egress.Template
	var library []skills.Skill
	var workflows []struct {
		Slug string `json:"slug"`
	}
	var list []agents.Agent
	var secrets []struct {
		Key      string   `json:"key"`
		AgentIDs []string `json:"agent_ids"`
	}
	for _, r := range []struct {
		path string
		out  any
		// optional: what an instance may not have, or a role may not read.
		optional []int
	}{
		{"/org", &org, nil},
		// Missing on an instance older than this binary.
		{"/org/config-source", &l.source, []int{http.StatusNotFound}},
		{"/org/chart", &chart, nil},
		{"/targets", &targets, nil},
		{"/egress", &base, nil},
		{"/egress/templates", &templates, nil},
		{"/guardrails", &l.rails, nil},
		{"/service-images", &l.images, []int{http.StatusServiceUnavailable, http.StatusForbidden}},
		{"/runtime-instances", &l.seats, nil},
		{"/skills", &library, []int{http.StatusServiceUnavailable}},
		{"/workflows", &workflows, []int{http.StatusServiceUnavailable}},
		{"/agents", &list, nil},
		{"/secrets", &secrets, []int{http.StatusForbidden}},
	} {
		err := c.get(ctx, r.path, r.out)
		if slices.ContainsFunc(r.optional, func(status int) bool { return isStatus(err, status) }) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if r.path == "/secrets" {
			l.secrets = map[string][]string{}
		}
	}

	l.description = org.Description
	for _, h := range chart.Humans {
		l.humans[strings.ToLower(h.Email)] = h.ID
	}
	for _, d := range chart.Departments {
		l.departments[d.Name] = d
	}
	for _, t := range targets {
		l.targets[t.Name] = t.Enabled
	}
	l.hosts = base.Defaults
	for _, t := range templates {
		l.templates[t.Name] = t
	}
	for _, s := range library {
		l.library[s.Name] = s
	}
	for _, w := range workflows {
		l.workflows = append(l.workflows, w.Slug)
	}
	for _, a := range list {
		l.agents[a.Slug] = a
	}
	for _, s := range secrets {
		l.secrets[s.Key] = s.AgentIDs
	}
	return l, nil
}

// liveAgent is the rest of an agent, read only for those a plan touches.
type liveAgent struct {
	files  map[string]string
	stages []stage
	skills map[string]skills.Full // the agent's own, not the linked ones
}

type stage struct {
	ID       uuid.UUID `json:"id"`
	Name     string    `json:"name"`
	Color    string    `json:"color"`
	Position int       `json:"position"`
}

func readAgent(ctx context.Context, c *Client, id uuid.UUID) (liveAgent, error) {
	la := liveAgent{skills: map[string]skills.Full{}}
	files, err := readFiles(ctx, c, id)
	if err != nil {
		return la, err
	}
	la.files = files
	if err := c.get(ctx, "/agents/"+id.String()+"/stages", &la.stages); err != nil {
		return la, err
	}
	var own []struct {
		skills.Full
		Origin string `json:"origin"`
	}
	if err := c.get(ctx, "/agents/"+id.String()+"/skills", &own); err != nil && !isStatus(err, http.StatusServiceUnavailable) {
		return la, err
	}
	for _, s := range own {
		if s.Origin == "agent" {
			la.skills[s.Name] = s.Full
		}
	}
	return la, nil
}

// readFiles returns the configuration as it RUNS: the server renders ACCESS.md
// and EGRESS.md from their stores.
func readFiles(ctx context.Context, c *Client, id uuid.UUID) (map[string]string, error) {
	var cfg struct {
		Files map[string]string `json:"files"`
	}
	if err := c.get(ctx, "/agents/"+id.String()+"/config", &cfg); err != nil {
		return nil, err
	}
	if cfg.Files == nil {
		cfg.Files = map[string]string{}
	}
	return cfg.Files, nil
}

// sameFile compares two versions of a configuration file. ACCESS.md and
// EGRESS.md are compared by what they grant: the server renders them anew, with
// its own comments and order, so their text never matches what somebody wrote.
func sameFile(name, a, b string) bool {
	switch name {
	case "ACCESS.md":
		return accessKey(a) == accessKey(b)
	case "EGRESS.md":
		return egressKey(a) == egressKey(b)
	}
	return normalize(a) == normalize(b)
}

func accessKey(content string) string {
	accs := agents.EffectiveAccess(normalize(content))
	for i := range accs {
		accs[i].Scopes, accs[i].Tools = sorted(accs[i].Scopes), sorted(accs[i].Tools)
	}
	sort.Slice(accs, func(i, j int) bool { return accs[i].System < accs[j].System })
	raw, _ := json.Marshal(accs)
	return string(raw)
}

func egressKey(content string) string {
	spec := egress.ParseFile(normalize(content))
	spec.Templates = sorted(spec.Templates)
	for i, h := range spec.Hosts {
		if p, err := egress.NormalizePattern(h.Pattern); err == nil {
			spec.Hosts[i].Pattern = p
		}
	}
	sort.Slice(spec.Hosts, func(i, j int) bool { return spec.Hosts[i].Pattern < spec.Hosts[j].Pattern })
	if len(spec.Hosts) == 0 {
		spec.Hosts = nil
	}
	raw, _ := json.Marshal(spec)
	return string(raw)
}

// sorted returns a copy without nil, so that "none" has one spelling.
func sorted(in []string) []string {
	out := append([]string{}, in...)
	sort.Strings(out)
	return out
}

// skillKey is a skill's content in one spelling.
func skillKey(name, description string, meta skills.Meta, files []skills.File) string {
	fs := append([]skills.File{}, files...)
	for i, f := range fs {
		if f.Binary() {
			continue
		}
		fs[i].Content = normalize(f.Content)
		if f.Path == skills.EntryFile {
			// Writing SKILL.md puts a blank line behind the frontmatter and a
			// line end behind the body; neither is a change.
			fs[i].Content = strings.Trim(fs[i].Content, "\n")
		}
	}
	sort.Slice(fs, func(i, j int) bool { return fs[i].Path < fs[j].Path })
	if len(meta.Metadata) == 0 {
		meta.Metadata = nil
	}
	raw, _ := json.Marshal([]any{name, description, meta, fs})
	return string(raw)
}

func specKey(s skills.Spec) string { return skillKey(s.Name, s.Description, s.Meta, s.Files) }
func fullKey(s skills.Full) string { return skillKey(s.Name, s.Description, s.Meta, s.Files) }

// skillBody is what the skill endpoints take.
func skillBody(s skills.Spec) map[string]any {
	return map[string]any{
		"name": s.Name, "description": s.Description, "license": s.License,
		"compatibility": s.Compatibility, "allowed_tools": s.AllowedTools,
		"metadata": s.Metadata, "files": s.Files,
	}
}

func jsonKey(v any) string {
	raw, _ := json.Marshal(v)
	return string(raw)
}
