package orchestrator

import (
	"context"

	"github.com/google/uuid"

	"covey/internal/agents"
)

// AccessReadiness is one line of a draft's ACCESS.md as the person deciding
// the application needs it (#792): the system, the scopes asked for, and
// whether the colleague could use it on its first day. Of the credentials
// only the names of the missing ones — never a value.
type AccessReadiness struct {
	System string   `json:"system"`
	Label  string   `json:"label,omitempty"`
	Scopes []string `json:"scopes,omitempty"`
	// Enabled: the organisation has switched the system on. The platform's
	// own system (covey) is always on.
	Enabled bool `json:"enabled"`
	// Credentials is credentialState's word: "not needed", "in place" or
	// "missing"; "not enabled" for a system the organisation has not
	// switched on (or does not know); "provisioned on hire" when the agent's
	// own token is missing but automatic access provisioning (#791) will
	// create it the moment the draft is hired.
	Credentials string   `json:"credentials"`
	Missing     []string `json:"missing_secrets,omitempty"`
}

// Ready says whether the access works as it stands.
func (a AccessReadiness) Ready() bool {
	return a.Credentials == "not needed" || a.Credentials == "in place" || a.Credentials == provisionedOnHire
}

// provisionedOnHire is the readiness word for a token covey creates when the
// draft is hired.
const provisionedOnHire = "provisioned on hire"

// ApplicationReadiness reports, for every access a draft asks for, whether
// it would work today. It is hiringTargets' answer narrowed to the draft's
// own ACCESS.md, with one difference: a secret the draft already holds as
// its own counts, since the draft is the colleague that will use it.
func (o *Orchestrator) ApplicationReadiness(ctx context.Context, agent agents.Agent, accesses []agents.SystemAccess) ([]AccessReadiness, error) {
	stored := map[string]bool{}
	if o.Secrets != nil {
		all, err := o.Secrets.List(ctx, agent.OrgID, "")
		if err != nil {
			return nil, err
		}
		for _, st := range all {
			if st.AgentID == nil || *st.AgentID == agent.ID {
				stored[st.Key] = true
			}
		}
	}
	type plugin struct {
		label, kind string
		enabled     bool
	}
	plugins := map[string]plugin{}
	if o.Targets != nil {
		list, err := o.Targets.List(ctx, agent.OrgID)
		if err != nil {
			return nil, err
		}
		for _, p := range list {
			plugins[p.Name] = plugin{label: p.Label, kind: p.Kind, enabled: p.Enabled}
		}
	}
	provisioning, err := o.AccessProvisioningEnabled(ctx, agent.OrgID)
	if err != nil {
		return nil, err
	}
	out := make([]AccessReadiness, 0, len(accesses))
	for _, a := range accesses {
		r := AccessReadiness{System: a.System, Scopes: a.Scopes}
		if a.System == agents.PlatformSystem {
			r.Label, r.Enabled, r.Credentials = "covey", true, "not needed"
			out = append(out, r)
			continue
		}
		p, known := plugins[a.System]
		r.Label, r.Enabled = p.label, known && p.enabled
		if !r.Enabled {
			r.Credentials = "not enabled"
			out = append(out, r)
			continue
		}
		d, described := o.Targets.Describe(ctx, agent.OrgID, a.System)
		r.Credentials, r.Missing = credentialState(a.System, p.kind, d, described, stored)
		if a.System == "github" && r.Credentials == "missing" && o.GitHubApp != nil && o.githubAppInstalled(ctx, agent.OrgID) {
			// A GitHub App mints the token; nothing has to be stored.
			r.Credentials, r.Missing = "in place", nil
		}
		if r.Credentials == "missing" && provisioning {
			r.Credentials, r.Missing = o.provisionedOnHire(ctx, agent.OrgID, a.System, r.Missing)
		}
		out = append(out, r)
	}
	return out, nil
}

// DraftedBy names where a draft came from when the platform recorded it: the
// agent that drafted it and the task it did so in (hiring.go writes the
// lifecycle event). ok is false for a draft made by a person or an import.
func (o *Orchestrator) DraftedBy(ctx context.Context, draftID uuid.UUID) (agentID uuid.UUID, taskID *uuid.UUID, ok bool) {
	if o.Pool == nil {
		return uuid.Nil, nil, false
	}
	err := o.Pool.QueryRow(ctx, `SELECT agent_id, task_id FROM recording_events
		WHERE kind='lifecycle' AND payload->>'status'='agent_drafted' AND payload->>'drafted_agent'=$1
		ORDER BY id LIMIT 1`, draftID.String()).Scan(&agentID, &taskID)
	return agentID, taskID, err == nil
}

// provisionedOnHire narrows a missing access to what provisioning cannot
// supply. Hiring creates the agent's own <system>_token from the
// organisation's provisioner token, so that name is not missing; anything
// else (the system's URL, say) still is. A provisioner that is not set up, or
// whose setup is broken, leaves the access missing as it was.
func (o *Orchestrator) provisionedOnHire(ctx context.Context, orgID uuid.UUID, system string, missing []string) (string, []string) {
	_, ok, err := o.provisionerFor(ctx, orgID, system, false)
	if !ok || err != nil {
		return "missing", missing
	}
	var rest []string
	for _, m := range missing {
		if m != system+tokenSuffix {
			rest = append(rest, m)
		}
	}
	if len(rest) > 0 {
		return "missing", rest
	}
	return provisionedOnHire, nil
}
