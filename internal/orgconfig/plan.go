package orgconfig

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"sort"
	"strings"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/egress"
	"covey/internal/guardrails"
	"covey/internal/skills"
)

// Op is what a step does to its object.
type Op string

const (
	Create Op = "+"
	Update Op = "~"
	Remove Op = "-"
)

// Step is one change, carried out by one or a few API calls.
type Step struct {
	Op     Op
	Object string
	Detail string
	run    func(context.Context) error
}

func (s Step) String() string {
	out := string(s.Op) + " " + s.Object
	if s.Detail != "" {
		out += ": " + s.Detail
	}
	return out
}

// Plan is the difference between a directory and an instance.
type Plan struct {
	Steps []Step
	// Kept names what the instance has beyond the directory and what therefore
	// stays. With Options.Prune it turns into steps.
	Kept []string
	// Warnings are what the directory asks for and an apply cannot deliver.
	Warnings []string
}

// Options of a plan.
type Options struct {
	// Prune removes what a section of the directory no longer names. Without
	// it nothing is ever taken away.
	Prune bool
	// Connected: the instance applies the directory itself and closes the
	// configuration in its own name. managed_by then says nothing.
	Connected bool
}

// planner collects the steps. The ids map holds everything that exists by the
// time a step runs: filled from the instance, extended by the steps that
// create.
type planner struct {
	c    *Client
	cfg  *Config
	live *live
	opt  Options
	plan *Plan
	errs problems
	ids  map[string]uuid.UUID
}

// MakePlan compares and changes nothing. References that lead nowhere are an
// error here, before the first change, not halfway through an apply.
func MakePlan(ctx context.Context, c *Client, cfg *Config, opt Options) (*Plan, error) {
	l, err := readLive(ctx, c)
	if err != nil {
		return nil, err
	}
	p := &planner{c: c, cfg: cfg, live: l, opt: opt, plan: &Plan{}, ids: map[string]uuid.UUID{}}
	for name, d := range l.departments {
		p.ids["department "+name] = d.ID
	}
	for slug, a := range l.agents {
		p.ids["agent "+slug] = a.ID
	}
	for name, s := range l.library {
		p.ids["skill "+name] = s.ID
	}

	// The order is the order of an apply. Guard rails come first, so that
	// nothing that follows runs without them; an agent comes after everything
	// it refers to; the org chart comes after all agents, because they refer
	// to each other.
	p.source()
	p.organisation()
	p.rails("guard rail", cfg.Org.Guardrails, l.globalRails(), nil)
	p.targets()
	p.egress()
	p.hosts("service image", cfg.Org.ServiceImages, l.images, func() string { return "/service-images" }, "/service-images/")
	p.departments()
	p.librarySkills(ctx)
	for i := range cfg.Agents {
		if err := p.agent(ctx, &cfg.Agents[i]); err != nil {
			return nil, err
		}
	}
	p.orgChart()
	if err := p.workflows(ctx); err != nil {
		return nil, err
	}
	p.unmentioned()
	if err := errors.Join(p.errs...); err != nil {
		return nil, err
	}
	return p.plan, nil
}

// Apply carries the plan out and says what it does. It stops at the first
// failure; what was done stays, and the next plan starts from there.
func (p *Plan) Apply(ctx context.Context, out io.Writer) error {
	for i, s := range p.Steps {
		if err := s.run(ctx); err != nil {
			return fmt.Errorf("%s: %w (%d of %d changes made; run it again to continue)", s.Object, err, i, len(p.Steps))
		}
		fmt.Fprintln(out, s)
	}
	return nil
}

func (p *planner) step(op Op, object, detail string, run func(context.Context) error) {
	p.plan.Steps = append(p.plan.Steps, Step{Op: op, Object: object, Detail: detail, run: run})
}

// extra handles something the instance has and the directory does not name.
func (p *planner) extra(object string, run func(context.Context) error) {
	if p.opt.Prune {
		p.step(Remove, object, "", run)
		return
	}
	p.plan.Kept = append(p.plan.Kept, object)
}

func (p *planner) warn(format string, args ...any) {
	p.plan.Warnings = append(p.plan.Warnings, fmt.Sprintf(format, args...))
}

// send is a step's run: one request whose path is known when planning.
func (p *planner) send(method, path string, body any) func(context.Context) error {
	return func(ctx context.Context) error { return p.c.call(ctx, method, path, body, nil) }
}

// create is a step's run that remembers the id of what it created.
func (p *planner) create(key, path string, body any) func(context.Context) error {
	return func(ctx context.Context) error {
		var made struct {
			ID uuid.UUID `json:"id"`
		}
		if err := p.c.call(ctx, http.MethodPost, path, body, &made); err != nil {
			return err
		}
		p.ids[key] = made.ID
		return nil
	}
}

// source closes the configuration before anything else changes, so that nobody
// edits in the interface what this apply is about to write.
func (p *planner) source() {
	const object = "configuration in the interface"
	cur, want := p.live.source, p.cfg.Org.ManagedBy
	if cur.Managed && !cur.Mine {
		p.warn("the configuration is closed to this key: another one applies %s, and an apply with this one is refused", cur.Repository)
		return
	}
	if p.opt.Connected {
		return
	}
	switch {
	case want == nil && cur.Managed:
		p.plan.Kept = append(p.plan.Kept, object+" closed: managed by "+cur.Repository)
	case want == nil:
	case *want == "":
		if cur.Managed {
			p.step(Update, object, "open to its roles again", p.send(http.MethodDelete, "/org/config-source", nil))
		}
	case *want != cur.Repository:
		p.step(Update, object, "closed, managed by "+*want,
			p.send(http.MethodPut, "/org/config-source", map[string]string{"repository": *want}))
	}
}

func (p *planner) organisation() {
	if d := p.cfg.Org.Description; d != nil && strings.TrimSpace(*d) != p.live.description {
		p.step(Update, "organisation", "description", p.send(http.MethodPatch, "/org/description", map[string]string{"description": *d}))
	}
}

func (l *live) globalRails() []guardrails.Rule {
	var out []guardrails.Rule
	for _, r := range l.rails {
		if r.ScopeLevel == "global" {
			out = append(out, r)
		}
	}
	return out
}

func (l *live) agentRails(id uuid.UUID) []guardrails.Rule {
	var out []guardrails.Rule
	for _, r := range l.rails {
		if r.ScopeLevel == "agent" && r.AgentID != nil && *r.AgentID == id {
			out = append(out, r)
		}
	}
	return out
}

// rails compares guard rails of one scope. agentID nil means organisation-wide.
func (p *planner) rails(object string, want []Guardrail, have []guardrails.Rule, agentID *uuid.UUID) {
	if want == nil {
		return
	}
	left := map[string]guardrails.Rule{}
	var extra []guardrails.Rule
	for _, r := range have {
		k := railKey(r.RuleType, r.Pattern, r.Params)
		if _, twice := left[k]; twice {
			extra = append(extra, r)
			continue
		}
		left[k] = r
	}
	for _, g := range want {
		name := object + " " + g.label()
		cur, ok := left[g.key()]
		delete(left, g.key())
		if !ok {
			body := map[string]any{"scope_level": "global", "rule_type": g.RuleType, "pattern": g.Pattern, "params": g.paramsJSON()}
			if agentID != nil {
				body["scope_level"], body["agent_id"] = "agent", agentID
			}
			detail := ""
			if !g.enabled() {
				detail = "switched off"
			}
			p.step(Create, name, detail, func(ctx context.Context) error {
				var made guardrails.Rule
				if err := p.c.call(ctx, http.MethodPost, "/guardrails", body, &made); err != nil || g.enabled() {
					return err
				}
				return p.c.call(ctx, http.MethodPatch, "/guardrails/"+made.ID.String(), map[string]bool{"enabled": false}, nil)
			})
			continue
		}
		if cur.Enabled != g.enabled() {
			detail := "switch on"
			if !g.enabled() {
				detail = "switch off"
			}
			p.step(Update, name, detail, p.send(http.MethodPatch, "/guardrails/"+cur.ID.String(), map[string]bool{"enabled": g.enabled()}))
		}
	}
	for _, k := range sortedKeys(left) {
		extra = append(extra, left[k])
	}
	for _, r := range extra {
		p.extra(object+" "+strings.TrimSpace(r.RuleType+" "+r.Pattern+" "+strings.TrimPrefix(canonicalJSON(r.Params), "{}")),
			p.send(http.MethodDelete, "/guardrails/"+r.ID.String(), nil))
	}
}

func (p *planner) targets() {
	want := p.cfg.Org.Targets
	if want == nil {
		return
	}
	toggle := func(name string, on bool) func(context.Context) error {
		return p.send(http.MethodPatch, "/targets/"+url.PathEscape(name), map[string]bool{"enabled": on})
	}
	for _, name := range want {
		on, installed := p.live.targets[name]
		if !installed {
			p.errs.add(orgFile, "the target system %q is not installed on this instance", name)
		} else if !on {
			p.step(Update, "target system "+name, "switch on", toggle(name, true))
		}
	}
	for _, name := range sortedKeys(p.live.targets) {
		if p.live.targets[name] && !slices.Contains(want, name) {
			p.extra("target system "+name, toggle(name, false))
		}
	}
}

func (p *planner) egress() {
	e := p.cfg.Org.Egress
	p.hosts("egress host", e.Hosts, p.live.hosts, func() string { return "/egress/defaults" }, "/egress/defaults/")
	for _, t := range e.Templates {
		object := "egress template " + t.Name
		cur, ok := p.live.templates[t.Name]
		key := "template " + t.Name
		if ok {
			p.ids[key] = cur.ID
			if t.Description != "" && t.Description != cur.Description {
				p.warn("%s: the description differs, and the API cannot change it", object)
			}
		} else {
			p.step(Create, object, "", p.create(key, "/egress/templates", map[string]string{"name": t.Name, "description": t.Description}))
		}
		p.hosts(object+", host", t.Hosts, cur.Hosts,
			func() string { return "/egress/templates/" + p.ids[key].String() + "/hosts" }, "/egress/template-hosts/")
	}
}

// hosts compares an allowlist, of hosts or of images. addPath is a function because a template that
// is created in the same run has its id only when the step runs.
func (p *planner) hosts(object string, want []Host, have []egress.Host, addPath func() string, removePath string) {
	if want == nil {
		return
	}
	left := map[string]egress.Host{}
	for _, h := range have {
		left[h.Pattern] = h
	}
	for _, h := range want {
		cur, ok := left[h.Pattern]
		delete(left, h.Pattern)
		if ok && cur.Note == h.Note {
			continue
		}
		op, detail := Create, ""
		if ok {
			op, detail = Update, "note"
		}
		p.step(op, object+" "+h.Pattern, detail, func(ctx context.Context) error {
			return p.c.call(ctx, http.MethodPost, addPath(), map[string]string{"pattern": h.Pattern, "note": h.Note}, nil)
		})
	}
	for _, k := range sortedKeys(left) {
		p.extra(object+" "+k, p.send(http.MethodDelete, removePath+left[k].ID.String(), nil))
	}
}

func (p *planner) departments() {
	for _, d := range p.cfg.Org.Departments {
		object := "department " + d.Name
		color := ""
		if d.Color != nil {
			color = *d.Color
		}
		cur, ok := p.live.departments[d.Name]
		if !ok {
			p.step(Create, object, "", p.create(object, "/departments",
				map[string]string{"name": d.Name, "description": d.Description, "color": color}))
			continue
		}
		if d.Description != "" && d.Description != cur.Description {
			p.warn("%s: the description differs, and the API cannot change it", object)
		}
		if d.Color != nil && !strings.EqualFold(color, cur.Color) {
			p.step(Update, object, "color", p.send(http.MethodPatch, "/departments/"+cur.ID.String()+"/color", map[string]string{"color": color}))
		}
	}
}

func (p *planner) librarySkills(ctx context.Context) {
	for _, s := range p.cfg.Skills {
		object := "skill " + s.Name
		cur, ok := p.live.library[s.Name]
		if !ok {
			p.step(Create, object, "", p.create(object, "/skills", skillBody(s)))
			continue
		}
		var full skills.Full
		path := "/skills/" + cur.ID.String()
		if err := p.c.get(ctx, path, &full); err != nil {
			p.errs.add(object, "%w", err)
			continue
		}
		if specKey(s) != fullKey(full) {
			detail := ""
			if n := len(cur.AssignedTo); n > 0 {
				detail = fmt.Sprintf("content, used by %d agents", n)
			}
			p.step(Update, object, detail, p.send(http.MethodPut, path, skillBody(s)))
		}
	}
}

// orgChart sets who belongs where. It runs after all agents exist.
func (p *planner) orgChart() {
	for i := range p.cfg.Agents {
		a := &p.cfg.Agents[i]
		cur := p.live.agents[a.Slug] // the zero value for a new agent
		if a.Department != nil {
			p.agentDepartment(a, cur.DepartmentID)
		}
		if a.Supervisor != nil {
			p.agentSupervisor(a, cur.SupervisorID)
		}
	}
	for _, d := range p.cfg.Org.Departments {
		if d.Leads != nil {
			p.leads(d)
		}
	}
}

func (p *planner) agentDepartment(a *Agent, have *uuid.UUID) {
	name := *a.Department
	object := "agent " + a.Slug
	key := "department " + name
	if name != "" && p.ids[key] == uuid.Nil && !slices.ContainsFunc(p.cfg.Org.Departments, func(d Department) bool { return d.Name == name }) {
		p.errs.add("agents/"+a.Slug, "department %q is neither in %s nor on the instance", name, orgFile)
		return
	}
	if p.isCurrent(key, name == "", have) {
		return
	}
	detail := "department " + name
	if name == "" {
		detail = "no department"
	}
	p.step(Update, object, detail, func(ctx context.Context) error {
		id := ""
		if name != "" {
			id = p.ids[key].String()
		}
		return p.c.call(ctx, http.MethodPatch, p.agentPath(a)+"/department", map[string]string{"department_id": id}, nil)
	})
}

func (p *planner) agentSupervisor(a *Agent, have *uuid.UUID) {
	name := *a.Supervisor
	object := "agent " + a.Slug
	key := ""
	if name != "" {
		var ok bool
		if key, _, ok = p.member("agents/"+a.Slug, "supervisor", name); !ok {
			return
		}
	}
	if p.isCurrent(key, name == "", have) {
		return
	}
	detail := "supervisor " + name
	if name == "" {
		detail = "no supervisor"
	}
	p.step(Update, object, detail, func(ctx context.Context) error {
		id := ""
		if name != "" {
			id = p.ids[key].String()
		}
		return p.c.call(ctx, http.MethodPatch, p.agentPath(a)+"/supervisor", map[string]string{"supervisor_id": id}, nil)
	})
}

// isCurrent compares a reference with what is set. An object that does not
// exist yet cannot be what is set.
func (p *planner) isCurrent(key string, wantNone bool, have *uuid.UUID) bool {
	if wantNone {
		return have == nil
	}
	id := p.ids[key]
	return id != uuid.Nil && have != nil && *have == id
}

// member resolves "slug" or "somebody@example.org". A person who has no seat
// here is a warning: people are not part of the directory, and a second
// instance has others.
func (p *planner) member(where, what, name string) (key, kind string, ok bool) {
	if strings.Contains(name, "@") {
		id, known := p.live.humans[strings.ToLower(name)]
		if !known {
			p.warn("%s: %s %s has no seat in this organisation, left as it is", where, what, name)
			return "", "", false
		}
		p.ids["human "+name] = id
		return "human " + name, "human", true
	}
	key = "agent " + name
	if p.ids[key] == uuid.Nil && !slices.ContainsFunc(p.cfg.Agents, func(a Agent) bool { return a.Slug == name }) {
		p.errs.add(where, "%s: there is no agent %q, neither in the directory nor on the instance", what, name)
		return "", "", false
	}
	return key, "agent", true
}

func (p *planner) leads(d Department) {
	object := "department " + d.Name
	left := map[uuid.UUID]bool{}
	for _, l := range p.live.departments[d.Name].Leads {
		left[l.ID] = true
	}
	for _, name := range d.Leads {
		key, kind, ok := p.member(object, "lead", name)
		if !ok {
			continue
		}
		if id := p.ids[key]; id != uuid.Nil && left[id] {
			delete(left, id)
			continue
		}
		p.step(Update, object, "lead "+name, func(ctx context.Context) error {
			return p.c.call(ctx, http.MethodPost, "/departments/"+p.ids[object].String()+"/leads",
				map[string]string{"kind": kind, "member_id": p.ids[key].String()}, nil)
		})
	}
	for _, id := range sortedIDs(left) {
		p.extra(object+", lead "+p.live.nameOf(id),
			p.send(http.MethodDelete, "/departments/"+p.ids[object].String()+"/leads/"+id.String(), nil))
	}
}

// nameOf is the spelling the directory uses for a person or an agent.
func (l *live) nameOf(id uuid.UUID) string {
	for email, h := range l.humans {
		if h == id {
			return email
		}
	}
	for slug, a := range l.agents {
		if a.ID == id {
			return slug
		}
	}
	return id.String()
}

func (p *planner) workflows(ctx context.Context) error {
	for _, slug := range sortedKeys(p.cfg.Workflows) {
		source := p.cfg.Workflows[slug]
		object, path := "workflow "+slug, "/workflows/"+slug
		op := Create
		if slices.Contains(p.live.workflows, slug) {
			var cur struct {
				Source string `json:"source"`
			}
			if err := p.c.get(ctx, path, &cur); err != nil {
				return err
			}
			if normalize(cur.Source) == source {
				continue
			}
			op = Update
		}
		p.step(op, object, "", func(ctx context.Context) error {
			// Saved and running are two things: a new version waits while
			// cases stand at a step it lacks, and the answer says so.
			var ans struct {
				Warning string `json:"warning"`
			}
			if err := p.c.call(ctx, http.MethodPut, path, map[string]string{"source": source}, &ans); err != nil {
				return err
			}
			if ans.Warning != "" {
				p.warn("%s: %s", object, ans.Warning)
			}
			return nil
		})
	}
	return nil
}

// unmentioned names whole objects the directory does not know. They are never
// removed, not even with Prune: a folder missing from a checkout must not take
// an agent with its home and memory along.
func (p *planner) unmentioned() {
	for _, slug := range sortedKeys(p.live.agents) {
		if !slices.ContainsFunc(p.cfg.Agents, func(a Agent) bool { return a.Slug == slug }) {
			p.plan.Kept = append(p.plan.Kept, "agent "+slug)
		}
	}
	if p.cfg.Org.Departments != nil {
		for _, name := range sortedKeys(p.live.departments) {
			if !slices.ContainsFunc(p.cfg.Org.Departments, func(d Department) bool { return d.Name == name }) {
				p.plan.Kept = append(p.plan.Kept, "department "+name)
			}
		}
	}
	if p.cfg.Org.Egress.Templates != nil {
		for _, name := range sortedKeys(p.live.templates) {
			if !slices.ContainsFunc(p.cfg.Org.Egress.Templates, func(t EgressTemplate) bool { return t.Name == name }) {
				p.plan.Kept = append(p.plan.Kept, "egress template "+name)
			}
		}
	}
	if p.cfg.Skills != nil {
		for _, name := range sortedKeys(p.live.library) {
			if !slices.ContainsFunc(p.cfg.Skills, func(s skills.Spec) bool { return s.Name == name }) {
				p.plan.Kept = append(p.plan.Kept, "skill "+name)
			}
		}
	}
	if len(p.cfg.Workflows) > 0 {
		for _, slug := range p.live.workflows {
			if _, ok := p.cfg.Workflows[slug]; !ok {
				p.plan.Kept = append(p.plan.Kept, "workflow "+slug)
			}
		}
	}
}

func (p *planner) agentPath(a *Agent) string { return "/agents/" + p.ids["agent "+a.Slug].String() }

// seatOf finds the seat an agent names. A missing one is a warning, like a
// missing secret: a seat carries credentials, so it cannot come from here.
func (p *planner) seatOf(a *Agent) (seat, bool) {
	var found []seat
	for _, s := range p.live.seats {
		if s.DisplayName == *a.Seat {
			found = append(found, s)
		}
	}
	where := "agents/" + a.Slug
	switch len(found) {
	case 0:
		p.warn("%s: there is no seat %q on this instance. Set it up there and run apply again", where, *a.Seat)
	case 1:
		return found[0], true
	default:
		p.errs.add(where, "%d seats are called %q", len(found), *a.Seat)
	}
	return seat{}, false
}

// engineOf is the engine a new agent gets.
func engineOf(a *Agent) string {
	if a.Runtime != nil && *a.Runtime != "" {
		return *a.Runtime
	}
	return agents.DefaultRuntime
}

func sortedKeys[V any](m map[string]V) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func sortedIDs(m map[uuid.UUID]bool) []uuid.UUID {
	out := make([]uuid.UUID, 0, len(m))
	for id := range m {
		out = append(out, id)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].String() < out[j].String() })
	return out
}
