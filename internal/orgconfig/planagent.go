package orgconfig

import (
	"context"
	"fmt"
	"net/http"
	"net/url"
	"slices"
	"strings"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/egress"
	"covey/internal/guardrails"
	"covey/internal/skills"
)

// agent plans one agent. Its place in the org chart follows later (orgChart).
func (p *planner) agent(ctx context.Context, a *Agent) error {
	where := "agents/" + a.Slug
	for _, name := range egress.ParseFile(a.Files["EGRESS.md"]).Templates {
		_, onInstance := p.live.templates[name]
		if !onInstance && !slices.ContainsFunc(p.cfg.Org.Egress.Templates, func(t EgressTemplate) bool { return t.Name == name }) {
			p.errs.add(where+"/EGRESS.md", "egress template %q is neither in %s nor on the instance", name, orgFile)
		}
	}
	for _, name := range a.LibrarySkills {
		_, onInstance := p.live.library[name]
		if !onInstance && !slices.ContainsFunc(p.cfg.Skills, func(s skills.Spec) bool { return s.Name == name }) {
			p.errs.add(where, "library skill %q is neither in skills/ nor on the instance", name)
		}
	}

	cur, exists := p.live.agents[a.Slug]
	if !exists {
		p.newAgent(a)
		return nil
	}
	la, err := readAgent(ctx, p.c, cur.ID)
	if err != nil {
		return fmt.Errorf("agent %s: %w", a.Slug, err)
	}
	// The agent's own guard rails before its files: what limits it is in place
	// before it is told to do more.
	p.rails("agent "+a.Slug+", guard rail", a.Guardrails, p.live.agentRails(cur.ID), &cur.ID)
	if err := p.masterData(ctx, a, cur); err != nil {
		return err
	}
	p.stages(a, la.stages)
	p.agentSkills(a, la.skills)
	p.linkedSkills(a, cur.ID)
	p.secrets(a, cur.ID)
	p.files(a, la.files)
	return nil
}

// newAgent creates the agent through the bundle import: one request that is
// checked as a whole before anything exists, and that ends in a draft.
func (p *planner) newAgent(a *Agent) {
	object := "agent " + a.Slug
	master := map[string]any{"slug": a.Slug, "display_name": a.DisplayName, "runtime": engineOf(a)}
	set := func(key string, v any, given bool) {
		if given {
			master[key] = v
		}
	}
	set("job_title", a.JobTitle, a.JobTitle != nil)
	set("max_turns", a.MaxTurns, a.MaxTurns != nil)
	set("independence", a.Independence, a.Independence != nil)
	set("budget_usd", a.BudgetUSD, a.BudgetUSD != nil)
	set("budget_period", a.BudgetPeriod, a.BudgetPeriod != nil)
	set("warm_sandbox", a.WarmSandbox, a.WarmSandbox != nil)
	set("webhook_enabled", a.Webhook, a.Webhook != nil)
	// With a seat the model is checked against what the seat serves, so it is
	// set after the seat instead of here.
	set("model", a.Model, a.Model != nil && a.Seat == nil)
	set("effort", a.Effort, a.Effort != nil && a.Seat == nil)

	rails := make([]map[string]any, 0, len(a.Guardrails))
	for _, g := range a.Guardrails {
		pattern := g.Pattern
		if pattern == "" {
			pattern = "*"
		}
		rails = append(rails, map[string]any{"rule_type": g.RuleType, "pattern": pattern, "params": g.paramsJSON(), "enabled": g.enabled()})
	}
	own := make([]map[string]any, 0, len(a.Skills))
	for _, s := range a.Skills {
		text, binary := map[string]string{}, map[string]string{}
		for _, f := range s.Files {
			if f.Binary() {
				binary[f.Path] = f.Content
			} else {
				text[f.Path] = f.Content
			}
		}
		b := skillBody(s)
		b["origin"], b["files"], b["binary_files"] = "agent", text, binary
		own = append(own, b)
	}
	bundle := map[string]any{
		"kind": "covey.agent-config", "version": 1,
		"agent": master, "files": a.Files, "stages": a.Stages, "guardrails": rails, "skills": own,
	}
	// The services are not in the bundle: the import checks them against the
	// organisation's allowlist only after it has created the agent, and a
	// refusal would leave one without its files and guard rails.
	p.step(Create, object, "arrives as a draft", func(ctx context.Context) error {
		var made struct {
			Agent    agents.Agent `json:"agent"`
			Warnings []string     `json:"warnings"`
		}
		if err := p.c.call(ctx, http.MethodPost, "/agents/import", bundle, &made); err != nil {
			return err
		}
		p.ids[object] = made.Agent.ID
		for _, w := range made.Warnings {
			p.warn("%s: %s", object, w)
		}
		return nil
	})

	if a.Seat != nil {
		if s, ok := p.seatOf(a); ok {
			p.setSeat(a, s, engineOf(a))
		}
		if a.Model != nil && *a.Model != "" {
			p.set(a, "model", http.MethodPatch, "/model", map[string]any{"model": a.Model})
		}
		if a.Effort != nil && *a.Effort != "" {
			p.set(a, "effort", http.MethodPatch, "/effort", map[string]any{"effort": a.Effort})
		}
	}
	if a.SandboxImage != nil && *a.SandboxImage != "" {
		p.set(a, "sandbox_image", http.MethodPatch, "/sandbox-image", map[string]any{"sandbox_image": a.SandboxImage})
	}
	if len(a.RunnerTags) > 0 {
		p.set(a, "runner_tags", http.MethodPatch, "/runner-tags", map[string]any{"runner_tags": a.RunnerTags})
	}
	if len(a.Services) > 0 {
		p.set(a, "services", http.MethodPatch, "/services", map[string]any{"services": a.Services})
	}
	if a.Phone != nil && *a.Phone != "" {
		p.set(a, "phone", http.MethodPatch, "/profile", map[string]any{"phone": a.Phone})
	}
	if a.Responsibilities != nil && *a.Responsibilities != "" {
		p.set(a, "responsibilities", http.MethodPatch, "/profile", map[string]any{"responsibilities": a.Responsibilities})
	}
	if a.Look != nil && *a.Look != (Look{}) {
		p.setLook(a)
	}
	p.linkedSkills(a, uuid.Nil)
	p.secrets(a, uuid.Nil)
}

func (p *planner) setLook(a *Agent) {
	p.set(a, "look", http.MethodPatch, "/profile", map[string]any{"look": agents.Look(*a.Look)})
}

// set plans one field. The path is put together when the step runs, because a
// new agent has no id before that.
func (p *planner) set(a *Agent, detail, method, sub string, body any) {
	p.step(Update, "agent "+a.Slug, detail, func(ctx context.Context) error {
		return p.c.call(ctx, method, p.agentPath(a)+sub, body, nil)
	})
}

func (p *planner) setSeat(a *Agent, s seat, engine string) {
	if s.Engine != engine {
		p.errs.add("agents/"+a.Slug, "the seat %q belongs to the engine %s, the agent runs on %s", s.DisplayName, s.Engine, engine)
		return
	}
	p.set(a, "seat "+s.DisplayName, http.MethodPost, "/runtime-instance", map[string]any{"runtime_id": s.ID})
}

func differs[T comparable](want *T, have T) bool { return want != nil && *want != have }

// masterData compares the fields of agent.yaml with an existing agent.
func (p *planner) masterData(ctx context.Context, a *Agent, cur agents.Agent) error {
	if a.DisplayName != cur.DisplayName {
		p.set(a, "display_name", http.MethodPatch, "/name", map[string]any{"display_name": a.DisplayName})
	}
	if differs(a.Phone, cur.Phone) {
		p.set(a, "phone", http.MethodPatch, "/profile", map[string]any{"phone": a.Phone})
	}
	if differs(a.Responsibilities, cur.Responsibilities) {
		p.set(a, "responsibilities", http.MethodPatch, "/profile", map[string]any{"responsibilities": a.Responsibilities})
	}
	if differs(a.Look, Look(cur.Look)) {
		p.setLook(a)
	}
	if differs(a.JobTitle, cur.JobTitle) {
		p.set(a, "job_title", http.MethodPatch, "/profile", map[string]any{"job_title": a.JobTitle})
	}

	// A change of engine or seat makes the server drop a model and an effort
	// the new one does not know. They are therefore set again behind it, even
	// when they looked right before.
	reset := false
	engine := cur.Runtime
	if differs(a.Runtime, cur.Runtime) {
		engine, reset = *a.Runtime, true
		p.set(a, "runtime "+engine, http.MethodPatch, "/runtime", map[string]any{"runtime": engine})
	}
	if a.Seat != nil {
		if s, ok := p.seatOf(a); ok && (reset || cur.RuntimeID == nil || *cur.RuntimeID != s.ID) {
			p.setSeat(a, s, engine)
			reset = true
		}
	}
	if differs(a.Model, cur.Model) || (reset && a.Model != nil && *a.Model != "") {
		p.set(a, "model", http.MethodPatch, "/model", map[string]any{"model": a.Model})
	}
	if differs(a.Effort, cur.Effort) || (reset && a.Effort != nil && *a.Effort != "") {
		p.set(a, "effort", http.MethodPatch, "/effort", map[string]any{"effort": a.Effort})
	}
	if differs(a.Independence, cur.Independence) {
		p.set(a, "independence", http.MethodPatch, "/independence", map[string]any{"independence": a.Independence})
	}
	if differs(a.MaxTurns, cur.MaxTurns) {
		p.set(a, "max_turns", http.MethodPatch, "/max-turns", map[string]any{"max_turns": a.MaxTurns})
	}
	period, _ := guardrails.NormalizeBudgetPeriod(cur.BudgetPeriod)
	if differs(a.BudgetUSD, cur.BudgetUSD) || differs(a.BudgetPeriod, period) {
		body := map[string]any{"budget_usd": cur.BudgetUSD}
		if a.BudgetUSD != nil {
			body["budget_usd"] = a.BudgetUSD
		}
		if a.BudgetPeriod != nil {
			body["budget_period"] = a.BudgetPeriod
		}
		p.set(a, "budget", http.MethodPost, "/budget", body)
	}
	if differs(a.WarmSandbox, cur.WarmSandbox) {
		p.set(a, "warm_sandbox", http.MethodPatch, "/warm-sandbox", map[string]any{"warm": a.WarmSandbox})
	}
	if differs(a.SandboxImage, cur.SandboxImage) {
		p.set(a, "sandbox_image", http.MethodPatch, "/sandbox-image", map[string]any{"sandbox_image": a.SandboxImage})
	}
	if a.RunnerTags != nil && !slices.Equal(sorted(a.RunnerTags), sorted(cur.RunnerTags)) {
		p.set(a, "runner_tags", http.MethodPatch, "/runner-tags", map[string]any{"runner_tags": a.RunnerTags})
	}
	if a.Services != nil && jsonKey(a.Services) != jsonKey(servicesOf(cur)) {
		p.set(a, "services", http.MethodPatch, "/services", map[string]any{"services": a.Services})
	}
	return p.webhook(ctx, a, cur.ID)
}

// webhook switches the trigger on or off. On is only sent when it is off:
// the same request on a running webhook would replace its token.
func (p *planner) webhook(ctx context.Context, a *Agent, id uuid.UUID) error {
	if a.Webhook == nil {
		return nil
	}
	var cur struct {
		Enabled bool `json:"enabled"`
	}
	if err := p.c.get(ctx, "/agents/"+id.String()+"/webhook", &cur); err != nil {
		return err
	}
	switch {
	case *a.Webhook && !cur.Enabled:
		p.set(a, "webhook on", http.MethodPost, "/webhook", nil)
	case !*a.Webhook && cur.Enabled:
		p.set(a, "webhook off", http.MethodDelete, "/webhook", nil)
	}
	return nil
}

func servicesOf(a agents.Agent) []Service {
	out := make([]Service, 0, len(a.Services))
	for _, s := range a.Services {
		out = append(out, Service{Name: s.Name, Image: s.Image, Env: s.Env})
	}
	return out
}

// stages adds board columns and puts them in order. A column is never
// removed: the tasks in it would fall off the board.
func (p *planner) stages(a *Agent, have []stage) {
	if a.Stages == nil {
		return
	}
	object := "agent " + a.Slug
	byName := map[string]stage{}
	var order []string
	for _, st := range have {
		byName[st.Name] = st
		order = append(order, st.Name)
	}
	var want []string
	for _, st := range a.Stages {
		want = append(want, st.Name)
		cur, ok := byName[st.Name]
		switch {
		case !ok:
			order = append(order, st.Name)
			p.set(a, "board column "+st.Name, http.MethodPost, "/stages", st)
		case st.Color != "" && st.Color != cur.Color:
			p.step(Update, object, "color of board column "+st.Name, p.send(http.MethodPatch, "/stages/"+cur.ID.String(),
				map[string]any{"name": st.Name, "color": st.Color, "position": cur.Position}))
		}
	}
	for _, name := range order {
		if !slices.Contains(want, name) {
			p.plan.Kept = append(p.plan.Kept, object+", board column "+name)
		}
	}
	shared := slices.DeleteFunc(slices.Clone(order), func(n string) bool { return !slices.Contains(want, n) })
	if slices.Equal(shared, want) {
		return
	}
	p.step(Update, object, "order of the board columns", func(ctx context.Context) error {
		var now []stage
		if err := p.c.get(ctx, p.agentPath(a)+"/stages", &now); err != nil {
			return err
		}
		slices.SortStableFunc(now, func(x, y stage) int { return rank(want, x.Name) - rank(want, y.Name) })
		ids := make([]uuid.UUID, 0, len(now))
		for _, st := range now {
			ids = append(ids, st.ID)
		}
		return p.c.call(ctx, http.MethodPost, p.agentPath(a)+"/stages/reorder", map[string]any{"order": ids}, nil)
	})
}

// rank is a name's place in the list; what is not in it comes last.
func rank(list []string, name string) int {
	if i := slices.Index(list, name); i >= 0 {
		return i
	}
	return len(list)
}

func (p *planner) agentSkills(a *Agent, have map[string]skills.Full) {
	if a.Skills == nil {
		return
	}
	object := "agent " + a.Slug + ", skill "
	var names []string
	for _, s := range a.Skills {
		names = append(names, s.Name)
		cur, ok := have[s.Name]
		switch {
		case !ok:
			p.step(Create, object+s.Name, "", p.send(http.MethodPost, p.agentPath(a)+"/skills", skillBody(s)))
		case specKey(s) != fullKey(cur):
			p.step(Update, object+s.Name, "", p.send(http.MethodPut, "/skills/"+cur.ID.String(), skillBody(s)))
		}
	}
	for _, name := range sortedKeys(have) {
		if !slices.Contains(names, name) {
			p.extra(object+name, p.send(http.MethodDelete, "/skills/"+have[name].ID.String(), nil))
		}
	}
}

// linkedSkills links skills of the library. id is uuid.Nil for a new agent.
func (p *planner) linkedSkills(a *Agent, id uuid.UUID) {
	if a.LibrarySkills == nil {
		return
	}
	object := "agent " + a.Slug
	for _, name := range a.LibrarySkills {
		if id != uuid.Nil && slices.Contains(p.live.library[name].AssignedTo, id) {
			continue
		}
		p.step(Update, object, "library skill "+name, func(ctx context.Context) error {
			return p.c.call(ctx, http.MethodPut, "/skills/"+p.ids["skill "+name].String()+"/agents/"+p.ids[object].String(), nil, nil)
		})
	}
	for _, name := range sortedKeys(p.live.library) {
		s := p.live.library[name]
		if id != uuid.Nil && slices.Contains(s.AssignedTo, id) && !slices.Contains(a.LibrarySkills, name) {
			p.extra(object+", library skill "+name, p.send(http.MethodDelete, "/skills/"+s.ID.String()+"/agents/"+id.String(), nil))
		}
	}
}

// secrets assigns organisation secrets by name. A missing one is a warning:
// its value never comes from the directory, somebody has to enter it.
func (p *planner) secrets(a *Agent, id uuid.UUID) {
	if a.Secrets == nil {
		return
	}
	object := "agent " + a.Slug
	if p.live.secrets == nil {
		p.warn("%s: assigning secrets requires org_admin or security, left as it is", object)
		return
	}
	for _, name := range a.Secrets {
		assigned, ok := p.live.secrets[name]
		if !ok {
			p.warn("%s: the secret %s is missing on this instance. Create it there and run apply again", object, name)
			continue
		}
		if id != uuid.Nil && slices.Contains(assigned, id.String()) {
			continue
		}
		p.step(Update, object, "secret "+name, func(ctx context.Context) error {
			return p.c.call(ctx, http.MethodPut, "/secrets/"+url.PathEscape(name)+"/agents/"+p.ids[object].String(), nil, nil)
		})
	}
	for _, name := range sortedKeys(p.live.secrets) {
		if id != uuid.Nil && slices.Contains(p.live.secrets[name], id.String()) && !slices.Contains(a.Secrets, name) {
			p.extra(object+", secret "+name, p.send(http.MethodDelete, "/secrets/"+url.PathEscape(name)+"/agents/"+id.String(), nil))
		}
	}
}

// files writes the configuration files as one new version. The request always
// carries every file: the server stores what it is sent, and a missing
// ACCESS.md would take all accesses away.
func (p *planner) files(a *Agent, have map[string]string) {
	object := "agent " + a.Slug
	var changed, gone []string
	for _, name := range sortedKeys(a.Files) {
		if cur, ok := have[name]; !ok || !sameFile(name, cur, a.Files[name]) {
			changed = append(changed, name)
		}
	}
	for _, name := range sortedKeys(have) {
		if _, ok := a.Files[name]; ok || strings.TrimSpace(have[name]) == "" {
			continue
		}
		// These two are the view onto accesses and egress. Without a file the
		// directory says nothing about them.
		if name == "ACCESS.md" || name == "EGRESS.md" {
			continue
		}
		if p.opt.Prune {
			gone = append(gone, name)
		} else {
			p.plan.Kept = append(p.plan.Kept, object+", file "+name)
		}
	}
	if len(changed)+len(gone) == 0 {
		return
	}
	detail := strings.Join(changed, ", ")
	if len(gone) > 0 {
		if detail != "" {
			detail += "; "
		}
		detail += "removes " + strings.Join(gone, ", ")
	}
	p.step(Update, object, detail, func(ctx context.Context) error {
		// Read again: another change may lie between plan and apply.
		next, err := readFiles(ctx, p.c, p.ids[object])
		if err != nil {
			return err
		}
		for name, content := range a.Files {
			next[name] = content
		}
		for _, name := range gone {
			delete(next, name)
		}
		return p.c.call(ctx, http.MethodPut, p.agentPath(a)+"/config", map[string]any{"files": next}, nil)
	})
}
