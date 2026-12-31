package orgconfig

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net/http"
	"os"
	"path"
	"slices"
	"strings"

	"github.com/google/uuid"
	"gopkg.in/yaml.v3"

	"covey/internal/egress"
	"covey/internal/guardrails"
	"covey/internal/skills"
)

// ErrNotEmpty: the target already holds a configuration.
var ErrNotEmpty = errors.New("the directory already holds a " + orgFile)

// Export writes an instance as a directory. What it writes, planned against
// the same instance, is no change. The answer names what it left out.
//
// Files are written and never deleted: an agent that is gone on the instance
// keeps its folder, and the version control shows the rest.
func Export(ctx context.Context, c *Client, dir string, overwrite bool) (notes []string, err error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, err
	}
	// Names come from the instance; the root keeps every path inside dir.
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	if _, err := root.Stat(orgFile); err == nil && !overwrite {
		return nil, ErrNotEmpty
	} else if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}

	l, err := readLive(ctx, c)
	if err != nil {
		return nil, err
	}
	w := &writer{root: root}
	w.yaml(orgFile, l.org())

	for _, name := range sortedKeys(l.library) {
		var full skills.Full
		if err := c.get(ctx, "/skills/"+l.library[name].ID.String(), &full); err != nil {
			return nil, err
		}
		w.skill("skills", full)
	}
	for _, slug := range l.workflows {
		var wf struct {
			Source string `json:"source"`
		}
		if err := c.get(ctx, "/workflows/"+slug, &wf); err != nil {
			return nil, err
		}
		w.file(path.Join("workflows", slug+".yaml"), []byte(wf.Source))
	}
	if l.secrets == nil {
		w.note("secret names left out: they require org_admin or security")
	}
	for _, slug := range sortedKeys(l.agents) {
		if !slugRe.MatchString(slug) {
			w.note("agent %s left out: its slug is no folder name", slug)
			continue
		}
		id := l.agents[slug].ID
		la, err := readAgent(ctx, c, id)
		if isStatus(err, http.StatusForbidden) || isStatus(err, http.StatusNotFound) {
			w.note("agent %s left out: this key may not read its configuration", slug)
			continue
		}
		if err != nil {
			return nil, err
		}
		spec := l.agentSpec(slug, la)
		var hook struct {
			Enabled bool `json:"enabled"`
		}
		if err := c.get(ctx, "/agents/"+id.String()+"/webhook", &hook); err != nil && !isStatus(err, http.StatusForbidden) {
			return nil, err
		} else if hook.Enabled {
			spec.Webhook = &hook.Enabled
		}
		dir := path.Join("agents", slug)
		w.yaml(path.Join(dir, agentFile), spec)
		for _, name := range sortedKeys(la.files) {
			if strings.TrimSpace(la.files[name]) == "" {
				continue
			}
			if strings.ContainsAny(name, `/\`) || !strings.HasSuffix(name, ".md") || strings.EqualFold(name, "README.md") {
				w.note("agent %s: file %s left out, its name is not one the directory carries", slug, name)
				continue
			}
			w.file(path.Join(dir, name), []byte(la.files[name]))
		}
		for _, name := range sortedKeys(la.skills) {
			w.skill(path.Join(dir, "skills"), la.skills[name])
		}
	}
	return w.notes, w.err
}

// writer remembers the first error, so that the export above reads as the list
// it is.
type writer struct {
	root  *os.Root
	notes []string
	err   error
}

func (w *writer) note(format string, args ...any) {
	w.notes = append(w.notes, fmt.Sprintf(format, args...))
}

func (w *writer) file(name string, data []byte) {
	if w.err != nil {
		return
	}
	if w.err = w.root.MkdirAll(path.Dir(name), 0o755); w.err == nil {
		w.err = w.root.WriteFile(name, data, 0o644)
	}
}

func (w *writer) yaml(name string, v any) {
	var b bytes.Buffer
	enc := yaml.NewEncoder(&b)
	enc.SetIndent(2)
	if err := errors.Join(enc.Encode(v), enc.Close()); err != nil && w.err == nil {
		w.err = err
	}
	w.file(name, b.Bytes())
}

func (w *writer) skill(dir string, s skills.Full) {
	for _, f := range s.Files {
		data, err := f.Bytes()
		if err != nil && w.err == nil {
			w.err = err
		}
		if f.Path == skills.EntryFile {
			data = []byte(skills.Render(s.Name, s.Description, s.Meta, f.Content))
		}
		w.file(path.Join(dir, s.Name, f.Path), data)
	}
}

func (l *live) org() Org {
	o := Org{Kind: Kind, Version: Version}
	if l.source.Managed {
		o.ManagedBy = &l.source.Repository
	}
	if l.description != "" {
		o.Description = &l.description
	}
	for _, name := range sortedKeys(l.targets) {
		if l.targets[name] {
			o.Targets = append(o.Targets, name)
		}
	}
	for _, name := range sortedKeys(l.departments) {
		d := l.departments[name]
		out := Department{Name: d.Name, Description: d.Description}
		if d.Color != "" {
			out.Color = &d.Color
		}
		for _, lead := range d.Leads {
			out.Leads = append(out.Leads, l.nameOf(lead.ID))
		}
		o.Departments = append(o.Departments, out)
	}
	o.Egress.Hosts = exportHosts(l.hosts)
	for _, name := range sortedKeys(l.templates) {
		t := l.templates[name]
		o.Egress.Templates = append(o.Egress.Templates, EgressTemplate{Name: t.Name, Description: t.Description, Hosts: exportHosts(t.Hosts)})
	}
	o.Guardrails = exportRails(l.globalRails())
	o.ServiceImages = exportHosts(l.images)
	return o
}

func exportHosts(in []egress.Host) []Host {
	out := make([]Host, 0, len(in))
	for _, h := range in {
		out = append(out, Host{Pattern: h.Pattern, Note: h.Note})
	}
	return out
}

func exportRails(in []guardrails.Rule) []Guardrail {
	var out []Guardrail
	seen := map[string]bool{}
	for _, r := range in {
		g := Guardrail{RuleType: r.RuleType, Pattern: r.Pattern}
		_ = json.Unmarshal(r.Params, &g.Params)
		if !r.Enabled {
			off := false
			g.Enabled = &off
		}
		if !seen[g.key()] {
			seen[g.key()] = true
			out = append(out, g)
		}
	}
	return out
}

// given returns a pointer to v, or nil for the zero value: an export mentions
// what is set and not what is default.
func given[T comparable](v T) *T {
	var zero T
	if v == zero {
		return nil
	}
	return &v
}

func (l *live) agentSpec(slug string, la liveAgent) AgentSpec {
	a := l.agents[slug]
	s := AgentSpec{
		DisplayName: a.DisplayName, JobTitle: given(a.JobTitle), Phone: given(a.Phone), Responsibilities: given(a.Responsibilities),
		Look:    given(Look(a.Look)),
		Runtime: given(a.Runtime), Model: given(a.Model), Effort: given(a.Effort),
		Independence: given(a.Independence),
		MaxTurns:     given(a.MaxTurns), BudgetUSD: given(a.BudgetUSD),
		WarmSandbox: given(a.WarmSandbox), SandboxImage: given(a.SandboxImage),
		RunnerTags: a.RunnerTags, Services: servicesOf(a),
		Guardrails: exportRails(l.agentRails(a.ID)),
	}
	if a.BudgetPeriod == guardrails.BudgetMonth {
		s.BudgetPeriod = &a.BudgetPeriod
	}
	if a.DepartmentID != nil {
		for name, d := range l.departments {
			if d.ID == *a.DepartmentID {
				s.Department = &name
			}
		}
	}
	if a.SupervisorID != nil {
		if name := l.nameOf(*a.SupervisorID); name != a.SupervisorID.String() {
			s.Supervisor = &name
		}
	}
	s.Seat = l.seatName(a.RuntimeID)
	for _, st := range la.stages {
		s.Stages = append(s.Stages, Stage{Name: st.Name, Color: st.Color})
	}
	for _, name := range sortedKeys(l.library) {
		if slices.Contains(l.library[name].AssignedTo, a.ID) {
			s.LibrarySkills = append(s.LibrarySkills, name)
		}
	}
	for _, name := range sortedKeys(l.secrets) {
		if slices.Contains(l.secrets[name], a.ID.String()) {
			s.Secrets = append(s.Secrets, name)
		}
	}
	return s
}

// seatName names the agent's seat when the name leads back to it.
func (l *live) seatName(id *uuid.UUID) *string {
	if id == nil {
		return nil
	}
	name, count := "", 0
	for _, s := range l.seats {
		if s.ID == *id {
			name = s.DisplayName
		}
	}
	for _, s := range l.seats {
		if s.DisplayName == name {
			count++
		}
	}
	if name == "" || count != 1 {
		return nil
	}
	return &name
}
