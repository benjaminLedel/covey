package orchestrator

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/benjaminLedel/covey-plugin-sdk/target"
	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/notify"
	"covey/internal/secrets"
)

// Automatic access provisioning (#791, spec/04).
//
// Hiring an agent used to mean two things done by two people: the agent was
// hired here, and somebody created its token in the target system by hand. An
// organisation that switches provisioning on lets covey do the second half: at
// hiring, for every system in the agent's ACCESS.md whose plugin can provision
// (target.Provisioner) and for which the organisation stored a provisioner
// token, covey creates the agent's own credential, stores it as the agent's
// <system>_token, and revokes it again when the agent is deleted.
//
// The rules that keep this safe:
//
//   - The provisioner token (<system>_provisioner_token, org-wide) never
//     leaves the control plane. It is read here, handed to the plugin, and
//     never assigned to an agent or brokered into a sandbox.
//   - covey revokes only what it created: the value carries
//     secrets.Lifetime.Provisioned, set by PutProvisioned alone. A token a
//     person stored is never touched, and an agent that already has its own
//     token is not provisioned at all.
//   - Provisioning that fails blocks the hiring with the system and the
//     reason; revoking that fails does not block the deletion, but a person
//     hears about it — the token would otherwise outlive the agent unseen.
//   - The value of a token appears nowhere: not in an answer, a log line, a
//     recording or a notification.

const (
	// provisionerSuffix: the org-wide secrets a provisioning plugin reads are
	// <system>_provisioner_token and <system>_provisioner_<param>.
	provisionerSuffix = "_provisioner_"
	// provisionLifetime is the lifetime asked for; the plugin caps it at what
	// the system allows, and the rotation loop renews it before it runs out.
	provisionLifetime = 365 * 24 * time.Hour
	// provisionTimeout bounds one system's provisioning or revocation.
	provisionTimeout = 30 * time.Second
)

// ProvisionError says that creating an agent's credential failed, for which
// system and why. It never carries a token. Precondition: the organisation's
// setup is incomplete (a missing URL), as opposed to the target system
// refusing.
type ProvisionError struct {
	System       string
	Label        string
	Reason       string
	Precondition bool
}

func (e *ProvisionError) Error() string {
	return fmt.Sprintf("access provisioning for %s failed: %s", e.Label, e.Reason)
}

// AccessProvisioningEnabled reads the organisation's switch. Without an org
// store nothing is provisioned.
func (o *Orchestrator) AccessProvisioningEnabled(ctx context.Context, orgID uuid.UUID) (bool, error) {
	if o.Org == nil {
		return false, nil
	}
	return o.Org.AccessProvisioning(ctx, orgID)
}

// provisioner is what one system needs for provisioning or revoking: the
// plugin, its admin credential and parameters.
type provisioner struct {
	system string
	label  string
	plugin target.Provisioner
	admin  target.Credential
	params map[string]string
}

// provisionerFor assembles the provisioner for a system. ok is false when the
// system cannot provision or the organisation stored no provisioner token —
// that is "not configured", not a failure. definition decides whether a
// switched-off plugin counts: revoking does, creating does not.
func (o *Orchestrator) provisionerFor(ctx context.Context, orgID uuid.UUID, system string, definition bool) (provisioner, bool, error) {
	var (
		sys target.System
		err error
	)
	if definition {
		sys, err = o.Targets.Definition(ctx, orgID, system)
	} else {
		sys, err = o.Targets.System(ctx, orgID, system)
	}
	if err != nil {
		return provisioner{}, false, nil
	}
	plugin, ok := target.Provisions(sys)
	if !ok {
		return provisioner{}, false, nil
	}
	token, err := o.Secrets.Get(ctx, orgID, system+provisionerSuffix+"token")
	if errors.Is(err, secrets.ErrNotFound) || (err == nil && token == "") {
		return provisioner{}, false, nil
	}
	if err != nil {
		return provisioner{}, false, err
	}
	p := provisioner{system: system, label: o.systemLabel(ctx, orgID, system), plugin: plugin, params: map[string]string{}}
	orgValue := func(key string) string {
		v, _ := o.Secrets.Get(ctx, orgID, key)
		return v
	}
	p.admin = target.Credential{Token: token, BaseURL: orgValue(system + "_url"), CA: orgValue(system + "_ca")}
	d, known := o.Targets.Describe(ctx, orgID, system)
	if p.admin.BaseURL == "" && !(known && d.BaseURLOptional) {
		return p, true, &ProvisionError{System: system, Label: p.label, Precondition: true,
			Reason: "the organisation secret " + system + "_url is missing"}
	}
	for _, name := range d.ProvisionParams {
		if v := orgValue(system + provisionerSuffix + name); v != "" {
			p.params[name] = v
		}
	}
	return p, true, nil
}

// ProvisionAccess creates the agent's own credentials for the systems in its
// ACCESS.md, if the organisation has switched provisioning on. It returns the
// systems it provisioned. A system for which the agent already has its own
// token is skipped — that is what makes a second call harmless.
//
// It stops at the first failure with a *ProvisionError; what was provisioned
// before stays (a retry skips it, a deletion revokes it).
func (o *Orchestrator) ProvisionAccess(ctx context.Context, agent agents.Agent) ([]string, error) {
	if o.Secrets == nil || o.Targets == nil || o.Registry == nil {
		return nil, nil
	}
	// A client that goes away mid-call must not leave a token created in the
	// target system and never stored; each call has its own timeout.
	ctx = context.WithoutCancel(ctx)
	on, err := o.AccessProvisioningEnabled(ctx, agent.OrgID)
	if err != nil || !on {
		return nil, err
	}
	accesses, err := o.Registry.Accesses(ctx, agent.ID)
	if err != nil {
		return nil, err
	}
	var done []string
	for _, acc := range accesses {
		key := acc.System + tokenSuffix
		if st, err := o.Secrets.Lookup(ctx, agent.OrgID, agent.ID, key); err == nil && st.AgentID != nil {
			continue // its own token — a person's, or ours from an earlier call
		}
		p, ok, err := o.provisionerFor(ctx, agent.OrgID, acc.System, false)
		if !ok {
			continue
		}
		if err != nil {
			return done, o.provisionFailed(ctx, agent, p, err)
		}
		spec := target.ProvisionSpec{
			Org: o.orgName(ctx, agent.OrgID), AgentSlug: agent.Slug, AgentName: agent.DisplayName,
			Scopes: acc.Scopes, Params: p.params, ExpiresAt: time.Now().Add(provisionLifetime),
		}
		cred, info, err := o.provision(ctx, agent, p, spec)
		if err != nil {
			return done, o.provisionFailed(ctx, agent, p, err)
		}
		lt := secrets.Lifetime{ExpiresAt: info.ExpiresAt, CredentialID: info.ID, Rotatable: info.Rotatable}
		if err := o.Secrets.PutProvisioned(ctx, agent.OrgID, agent.ID, key, cred.Token, lt); err != nil {
			// Not stored, so nobody would ever revoke it: take it back now.
			_ = o.revoke(ctx, agent, p, spec, info.ID) // logged there
			if errors.Is(err, secrets.ErrExists) {
				continue // a concurrent hire got there first
			}
			return done, o.provisionFailed(ctx, agent, p, fmt.Errorf("the new credential could not be stored: %w", err))
		}
		o.shareEndpoint(ctx, agent, acc.System)
		st := secrets.Stored{Ref: secrets.Ref{OrgID: agent.OrgID, AgentID: &agent.ID, Key: key}}
		payload := map[string]any{"system": acc.System, "provisioned": true, "credential_id": info.ID}
		if info.ExpiresAt != nil {
			payload["expires_at"] = info.ExpiresAt
		}
		o.recordCredential(ctx, st, payload)
		o.Log.Info("access provisioned", "agent", agent.Slug, "system", acc.System, "credential_id", info.ID, "expires_at", info.ExpiresAt)
		done = append(done, acc.System)
	}
	return done, nil
}

// provision calls the plugin under the outbound guard and a timeout.
func (o *Orchestrator) provision(ctx context.Context, agent agents.Agent, p provisioner, spec target.ProvisionSpec) (target.Credential, target.CredentialInfo, error) {
	ctx, cancel := context.WithTimeout(ctx, provisionTimeout)
	defer cancel()
	ctx, err := o.orgURLContext(ctx, agent.OrgID, p.admin.BaseURL)
	if err != nil {
		return target.Credential{}, target.CredentialInfo{}, err
	}
	cred, info, err := p.plugin.Provision(ctx, p.admin, spec)
	if err == nil && cred.Token == "" {
		err = errors.New("the plugin returned no credential")
	}
	return cred, info, err
}

// provisionFailed records the failure in the agent's recording and turns it
// into the error the hiring answers with.
func (o *Orchestrator) provisionFailed(ctx context.Context, agent agents.Agent, p provisioner, err error) error {
	var pe *ProvisionError
	if !errors.As(err, &pe) {
		pe = &ProvisionError{System: p.system, Label: p.label, Reason: firstLine(err.Error())}
	}
	o.Log.Warn("access provisioning failed", "agent", agent.Slug, "system", pe.System, "err", pe.Reason)
	st := secrets.Stored{Ref: secrets.Ref{OrgID: agent.OrgID, AgentID: &agent.ID, Key: pe.System + tokenSuffix}}
	o.recordCredential(ctx, st, map[string]any{"system": pe.System, "provisioned": false, "error": pe.Reason})
	return pe
}

// shareEndpoint makes sure the agent's new token has its endpoint: the
// organisation's <system>_url (and _ca) are assigned to the agent unless it
// already resolves its own. Best effort — a missing URL shows up in the
// credential check, and the provisioner already required it.
func (o *Orchestrator) shareEndpoint(ctx context.Context, agent agents.Agent, system string) {
	for _, key := range []string{system + "_url", system + "_ca"} {
		if _, err := o.Secrets.Resolve(ctx, agent.OrgID, agent.ID, key); err == nil {
			continue
		}
		if _, err := o.Secrets.Get(ctx, agent.OrgID, key); err != nil {
			continue
		}
		if err := o.Secrets.Assign(ctx, agent.OrgID, key, agent.ID); err != nil {
			o.Log.Warn("access provisioning: endpoint not assigned", "agent", agent.Slug, "key", key, "err", err)
		}
	}
}

// DeprovisionAccess revokes every credential covey provisioned for the agent,
// before the agent is deleted. Failures do not stop it: each is logged and
// reported to a person, because the token would otherwise outlive the agent
// unseen. A revoked credential's secret is removed, so that a deletion that
// fails afterwards leaves no dead token behind. Kill does not come here — a
// stopped agent keeps its access.
func (o *Orchestrator) DeprovisionAccess(ctx context.Context, agent agents.Agent) {
	if o.Secrets == nil || o.Targets == nil {
		return
	}
	ctx = context.WithoutCancel(ctx)
	stored, err := o.Secrets.List(ctx, agent.OrgID, tokenSuffix)
	if err != nil {
		o.Log.Warn("access deprovisioning: tokens not listed", "agent", agent.Slug, "err", err)
		o.warnDeprovision(ctx, agent, "", "its provisioned tokens could not be listed")
		return
	}
	for _, st := range stored {
		if st.AgentID == nil || *st.AgentID != agent.ID || !st.Provisioned {
			continue
		}
		system := strings.TrimSuffix(st.Key, tokenSuffix)
		if reason := o.deprovisionOne(ctx, agent, system, st); reason != "" {
			o.Log.Warn("access deprovisioning failed", "agent", agent.Slug, "system", system, "credential_id", st.CredentialID, "err", reason)
			o.warnDeprovision(ctx, agent, system, reason)
			continue
		}
		if err := o.Secrets.DeleteAgent(ctx, agent.OrgID, agent.ID, st.Key); err != nil {
			o.Log.Warn("access deprovisioning: secret not removed", "agent", agent.Slug, "key", st.Key, "err", err)
		}
		o.Log.Info("access deprovisioned", "agent", agent.Slug, "system", system, "credential_id", st.CredentialID)
	}
}

// deprovisionOne revokes one token; the reason when it could not.
func (o *Orchestrator) deprovisionOne(ctx context.Context, agent agents.Agent, system string, st secrets.Stored) string {
	if st.CredentialID == "" {
		return "the target system's id of the token is not known"
	}
	p, ok, err := o.provisionerFor(ctx, agent.OrgID, system, true)
	if !ok {
		return "the plugin cannot revoke, or the organisation secret " + system + provisionerSuffix + "token is gone"
	}
	if err != nil {
		var pe *ProvisionError
		if errors.As(err, &pe) {
			return pe.Reason
		}
		return firstLine(err.Error())
	}
	spec := target.ProvisionSpec{Org: o.orgName(ctx, agent.OrgID), AgentSlug: agent.Slug, AgentName: agent.DisplayName, Params: p.params}
	if err := o.revoke(ctx, agent, p, spec, st.CredentialID); err != nil {
		return firstLine(err.Error())
	}
	return ""
}

func (o *Orchestrator) revoke(ctx context.Context, agent agents.Agent, p provisioner, spec target.ProvisionSpec, id string) error {
	if id == "" {
		return errors.New("no credential id")
	}
	ctx, cancel := context.WithTimeout(ctx, provisionTimeout)
	defer cancel()
	ctx, err := o.orgURLContext(ctx, agent.OrgID, p.admin.BaseURL)
	if err != nil {
		return err
	}
	err = p.plugin.Deprovision(ctx, p.admin, spec, id)
	if err != nil {
		o.Log.Warn("access provisioning: revoke failed", "agent", agent.Slug, "system", p.system, "credential_id", id, "err", err)
	}
	return err
}

// warnDeprovision tells a person that a token covey created could not be
// revoked. Org-wide, without the agent: the agent is about to be gone.
func (o *Orchestrator) warnDeprovision(ctx context.Context, agent agents.Agent, system, reason string) {
	what := "the access covey created"
	if system != "" {
		what = "the " + o.systemLabel(ctx, agent.OrgID, system) + " token covey created"
	}
	o.emit(ctx, notify.Event{OrgID: agent.OrgID, Class: notify.ClassOps, Kind: notify.KindCredential, Link: "/secrets",
		Title: fmt.Sprintf("Could not revoke %s for %s (%s): %s — revoke it in the target system by hand",
			what, agent.DisplayName, agent.Slug, reason)})
}
